import Testing
import Foundation
@testable import PPSRVINCheckV2

/// Reading pastes that are labelled blocks rather than one card per line.
///
/// The sample at the top of this file is the real thing, verbatim, emoji and
/// blank `Dob:` included. It is used rather than a tidied version on purpose:
/// every awkward part of it — the emoji before the first label, the comma and
/// full stop inside the bank name, the field left empty, the mixed casing on
/// `ZIP Code` — is a place a parser quietly goes wrong, and a cleaned-up sample
/// would test none of them.
struct CardRecordParserTests {
    private let sample = """
    💳 Order Number: 9205019
    BIN: 420274
    CCNUM: 4202745019660933
    CVV: 025
    EXP DATE: 05/27
    CHECK RESULTS: ❓unknown
    BANK: ING BANK (AUSTRALIA), LTD.
    BRAND: VISA
    COUNTRY: AUSTRALIA
    ADDRESS: 8 Bianca Close
    CITY: Charlestown
    STATE: NSW
    Dob: 
    FULL NAME: Nicole Arms
    PHONE: 61413179087
    EMAIL: nicole.arms01@gmail.com
    ZIP Code: 2290
    """

    /// Expiries in the sample are in the past by the time anyone reads this, so
    /// everything is measured against a fixed day rather than today.
    private var reference: Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 1
        components.day = 1
        return ExcelDate.calendar.date(from: components) ?? Date()
    }

    // MARK: - The shape is recognised at all

    @Test func aLabelledBlockIsRecognisedAsRecords() {
        #expect(CardRecordParser.looksLikeRecords(sample))
    }

    /// The guard has to be tight in the other direction too.
    ///
    /// If a plain `number|mm|yy|cvv` paste were ever read as blocks it would come
    /// back as one unreadable record instead of twenty good cards, which is a far
    /// worse failure than not supporting blocks at all.
    @Test func ordinaryCardLinesAreNotMistakenForRecords() {
        let lines = """
        4111111111111111|12|28|123
        5431111111111111;06;2027;456
        4202745019660933 05/27 025
        """
        #expect(!CardRecordParser.looksLikeRecords(lines))

        let report = CardLineParser.read(lines, referenceDate: reference)
        #expect(report.shape == .lines)
        #expect(report.importableCount == 3)
    }

    /// A colon-separated card line must not be read as a field named by digits.
    @Test func aColonSeparatedCardLineIsStillACardLine() {
        let line = "4111111111111111:12:28:123"
        #expect(!CardRecordParser.looksLikeRecords(line))
        #expect(CardLineParser.card(in: line) != nil)
    }

    // MARK: - One block

    @Test func theSampleReadsAsExactlyOneCard() {
        let report = CardLineParser.read(sample, referenceDate: reference)
        #expect(report.shape == .records)
        #expect(report.lines.count == 1)
        #expect(report.importableCount == 1)
        #expect(report.isClean)
    }

    @Test func theCardItselfIsReadCorrectly() throws {
        let report = CardLineParser.read(sample, referenceDate: reference)
        let card = try #require(report.importable.first)
        #expect(card.number == "4202745019660933")
        #expect(card.month == "05")
        #expect(card.year == "27")
        // Leading zero preserved. A code stored as a number somewhere upstream
        // arrives as "25" and is then wrong on every form it is typed into.
        #expect(card.cvv == "025")
        #expect(card.brand == .visa)
        #expect(!card.didReorderExpiry)
    }

    @Test func theReferenceDetailsComeAcrossWithIt() throws {
        let report = CardLineParser.read(sample, referenceDate: reference)
        let billing = try #require(report.importable.first?.billing)
        #expect(billing.cardholderName == "Nicole Arms")
        #expect(billing.addressLine1 == "8 Bianca Close")
        #expect(billing.city == "Charlestown")
        #expect(billing.postcode == "2290")
        #expect(billing.country == "AUSTRALIA")
        #expect(billing.phone == "61413179087")
        #expect(billing.email == "nicole.arms01@gmail.com")
        #expect(billing.bank == "ING BANK (AUSTRALIA), LTD.")
    }

    /// The state is derived from the postcode, never copied from the block.
    ///
    /// Same rule the spreadsheet importer follows. Here the written value happens
    /// to agree, which is exactly why the test asserts the derivation rather than
    /// the result: a block claiming `STATE: QLD` under postcode 2290 must still
    /// come out NSW.
    @Test func theStateIsDerivedFromThePostcode() throws {
        let wrongState = sample.replacingOccurrences(of: "STATE: NSW", with: "STATE: QLD")
        let report = CardLineParser.read(wrongState, referenceDate: reference)
        let billing = try #require(report.importable.first?.billing)
        #expect(billing.state == "NSW")
    }

    /// Nothing a person deliberately pasted is thrown away.
    @Test func fieldsWithNoHomeOfTheirOwnLandInTheNotes() throws {
        let report = CardLineParser.read(sample, referenceDate: reference)
        let billing = try #require(report.importable.first?.billing)
        #expect(billing.notes.contains("9205019"))
        #expect(billing.notes.contains("unknown"))
    }

    /// An empty field is an empty field, not a value of one space.
    @Test func aBlankFieldDoesNotBecomeAValue() throws {
        let report = CardLineParser.read(sample, referenceDate: reference)
        let billing = try #require(report.importable.first?.billing)
        #expect(!billing.notes.contains("Date of birth"))
    }

    // MARK: - Several blocks

    /// Two blocks with a blank line between them.
    @Test func blankSeparatedBlocksReadAsTwoCards() {
        let second = sample
            .replacingOccurrences(of: "4202745019660933", with: "4111111111111111")
            .replacingOccurrences(of: "Nicole Arms", with: "Sam Reed")
        let report = CardLineParser.read("\(sample)\n\n\(second)", referenceDate: reference)
        #expect(report.lines.count == 2)
        #expect(report.importableCount == 2)
    }

    /// Two blocks running straight into each other with no gap at all.
    ///
    /// This is the case blank-line splitting cannot handle and the reason records
    /// are cut on a repeated identity field instead: a card has exactly one
    /// number, so the second `CCNUM:` is the second card by definition.
    @Test func blocksWithNoBlankLineBetweenThemStillSeparate() {
        let second = sample
            .replacingOccurrences(of: "4202745019660933", with: "4111111111111111")
            .replacingOccurrences(of: "Nicole Arms", with: "Sam Reed")
        let report = CardLineParser.read("\(sample)\n\(second)", referenceDate: reference)
        #expect(report.lines.count == 2)
        #expect(report.importableCount == 2)

        let numbers = report.importable.map(\.number)
        #expect(numbers.contains("4202745019660933"))
        #expect(numbers.contains("4111111111111111"))
    }

    /// The same card twice is read twice and added once.
    @Test func aRepeatedCardIsFlaggedRatherThanAddedTwice() {
        let report = CardLineParser.read("\(sample)\n\(sample)", referenceDate: reference)
        #expect(report.lines.count == 2)
        #expect(report.importableCount == 1)
        #expect(report.skippedCount == 1)
    }

    @Test func aCardAlreadySavedIsSkipped() {
        let report = CardLineParser.read(
            sample,
            existingNumbers: ["4202745019660933"],
            referenceDate: reference
        )
        #expect(report.readableCount == 1)
        #expect(report.importableCount == 0)
    }

    // MARK: - Blocks that cannot be read

    @Test func aBlockWithNoNumberSaysSo() {
        let broken = sample.replacingOccurrences(of: "CCNUM: 4202745019660933", with: "CCNUM: ")
        let report = CardLineParser.read(broken, referenceDate: reference)
        #expect(report.unreadableCount == 0)
        #expect(report.excludedNonCardCount == 1)
    }

    @Test func aBlockWithATwoDigitCodeSaysWhatIsWrongWithIt() {
        let broken = sample.replacingOccurrences(of: "CVV: 025", with: "CVV: 25")
        let report = CardLineParser.read(broken, referenceDate: reference)
        #expect(report.unreadableCount == 0)
        #expect(report.excludedNonCardCount == 1)
    }

    @Test func aBlockWithNoExpirySaysSo() {
        let broken = sample.replacingOccurrences(of: "EXP DATE: 05/27", with: "EXP DATE: ")
        let report = CardLineParser.read(broken, referenceDate: reference)
        #expect(report.unreadableCount == 0)
        #expect(report.excludedNonCardCount == 1)
    }

    /// A bad block is removed whole, not by line number.
    ///
    /// The report calls this "block 1"; removing line 1 of a seventeen-line block
    /// would leave sixteen orphaned lines behind and read as a second failure.
    @Test func removingABadBlockTakesTheWholeBlock() {
        let good = sample.replacingOccurrences(of: "4202745019660933", with: "4111111111111111")
        let broken = sample.replacingOccurrences(of: "CVV: 025", with: "CVV: 25")
        let combined = "\(broken)\n\n\(good)"

        let report = CardLineParser.read(combined, referenceDate: reference)
        #expect(report.unreadableCount == 0)
        #expect(report.parsedCardCount == 1)
        #expect(report.excludedNonCardCount == 1)

        let tidied = CardLineParser.removing(entries: [1], from: combined, shape: report.shape)
        #expect(!tidied.contains("CVV: 25"))
        #expect(tidied.contains("4111111111111111"))

        let second = CardLineParser.read(tidied, referenceDate: reference)
        #expect(second.lines.count == 1)
        #expect(second.isClean)
    }

    // MARK: - Wording

    /// The screen counts blocks, not the lines they are made of.
    @Test func theReportNamesWhatItIsCounting() {
        let records = CardLineParser.read(sample, referenceDate: reference)
        #expect(records.entryDescription == "1 card parsed")

        let lines = CardLineParser.read("4111111111111111|12|28|123", referenceDate: reference)
        #expect(lines.entryDescription == "1 card parsed")

        let orderPrefixed = "Order: 99182736\nStatus: Completed\n\n\(sample)"
        let orderReport = CardLineParser.read(orderPrefixed, referenceDate: reference)
        #expect(orderReport.isClean)
        #expect(orderReport.parsedCardCount == 1)
        let rows = DelimitedTextReader.rowsFromText(orderPrefixed)
        let preview = SpreadsheetImportPipeline.buildPreview(
            rows: rows,
            sourceName: "orders.txt",
            sheetName: "Sheet1",
            existingNumbers: []
        )
        #expect(preview.parsedCardCount == 1)
        #expect(preview.unreadableRows.isEmpty)
    }

    /// Counting a clipboard must agree with reading it.
    @Test func theQuickCountAgreesWithTheFullRead() {
        let counted = CardLineParser.entryCount(sample)
        let read = CardLineParser.read(sample, referenceDate: reference)
        #expect(counted.shape == read.shape)
        #expect(counted.count == read.lines.count)
    }

    // MARK: - Other spellings of the same thing

    /// Labels vary by source; the ones seen in the wild all have to land.
    @Test func commonLabelSpellingsAreAllUnderstood() throws {
        let alternate = """
        Card Number: 4111 1111 1111 1111
        Expiry: 12/28
        CVC: 456
        Cardholder: Jane Doe
        Postcode: 3000
        Country: Australia
        """
        let report = CardLineParser.read(alternate, referenceDate: reference)
        #expect(report.shape == .records)
        let card = try #require(report.importable.first)
        #expect(card.number == "4111111111111111")
        #expect(card.month == "12")
        #expect(card.year == "28")
        #expect(card.cvv == "456")
        #expect(card.billing?.cardholderName == "Jane Doe")
        // 3000 is Melbourne, so the derivation is doing real work here.
        #expect(card.billing?.state == "VIC")
    }

    /// A month and year in separate fields is still an expiry.
    @Test func aSplitExpiryIsPutBackTogether() throws {
        let split = """
        CCNUM: 4111111111111111
        EXP MONTH: 3
        EXP YEAR: 2029
        CVV: 999
        """
        let report = CardLineParser.read(split, referenceDate: reference)
        let card = try #require(report.importable.first)
        #expect(card.month == "03")
        #expect(card.year == "29")
    }

    @Test func nonLuhnRecordBlocksSeparateCleanlyAndAreExcluded() {
        let nonLuhnMiddle = sample
            .replacingOccurrences(of: "4202745019660933", with: "4202745019660934")
            .replacingOccurrences(of: "Nicole Arms", with: "Invalid Checksum")
        let trailingValid = sample
            .replacingOccurrences(of: "4202745019660933", with: "4111111111111111")
            .replacingOccurrences(of: "Nicole Arms", with: "Sam Reed")

        let combined = "\(sample)\n\(nonLuhnMiddle)\n\(trailingValid)"
        let report = CardLineParser.read(combined, referenceDate: reference)
        #expect(report.shape == .records)
        #expect(report.isClean)
        #expect(report.unreadableCount == 0)
        #expect(report.excludedNonCardCount == 1)
        #expect(report.importableCount == 2)
        #expect(report.importable.map(\.number) == ["4202745019660933", "4111111111111111"])
    }
}
