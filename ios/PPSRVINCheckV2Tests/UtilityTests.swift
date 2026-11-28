//
//  Split from PPSRVINCheckV2Tests.swift so the test macros in each
//  suite expand and compile in parallel rather than one file at a time.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

// MARK: - Checksum repair

/// The repair path decides whether a real search gets spent on a broken number,
/// so its edges are pinned down here.
struct LuhnRepairTests {
    @Test func validNumberPassesChecksum() {
        #expect(Luhn.isValid("4111111111111111"))
        #expect(Luhn.isValid("5500005555555559"))
        #expect(!Luhn.isValid("4111111111111112"))
    }

    @Test func checkDigitIsUniquelyDetermined() {
        // Removing the final digit and recomputing must return the original.
        #expect(Luhn.checkDigit(for: "411111111111111") == 1)
        #expect(Luhn.checkDigit(for: "550000555555555") == 9)
    }

    @Test func repairsExcelZeroedCheckDigit() throws {
        // Excel keeps 15 significant digits and zeroes the 16th.
        let damaged = "4111111111111110"
        guard case let .repaired(number, from) = Luhn.repairExcelTruncation(damaged) else {
            Issue.record("Expected the damaged number to be repaired")
            return
        }
        #expect(number == "4111111111111111")
        #expect(from == damaged)
        #expect(Luhn.isValid(number))
    }

    /// The most dangerous false positive: a valid card that really ends in zero
    /// must never be "corrected" into an invalid one.
    @Test func doesNotTouchValidNumberEndingInZero() {
        let validEndingInZero = "4111111111111160"
        #expect(Luhn.isValid(validEndingInZero))
        #expect(Luhn.repairExcelTruncation(validEndingInZero) == .notNeeded)
    }

    @Test func reportsUnrecoverableWhenMoreThanOneDigitLost() {
        // A 19-digit card loses four digits to Excel's 15-digit ceiling.
        let damaged = "4111111111111110000"
        guard case let .unrecoverable(lost) = Luhn.repairExcelTruncation(damaged) else {
            Issue.record("Expected an unrecoverable result")
            return
        }
        #expect(lost == 4)
    }

    @Test func flagsPlainTyposRatherThanRepairingThem() {
        // A 16-digit number that fails and does not end in zero was mistyped.
        guard case .checksumFailed = Luhn.repairExcelTruncation("4111111111111112") else {
            Issue.record("Expected a checksum failure rather than a repair")
            return
        }
    }

    @Test func amexLengthSurvivesExcelIntact() {
        // 15 digits fit inside Excel's precision, so nothing is lost.
        #expect(Luhn.isValid("378282246310005"))
        #expect(Luhn.repairExcelTruncation("378282246310005") == .notNeeded)
    }
}

// MARK: - Scientific notation

struct NumericTextTests {
    @Test func expandsScientificNotationWithoutRounding() {
        #expect(NumericText.expandScientificNotation("4.11111111111111E+15") == "4111111111111110")
        #expect(NumericText.expandScientificNotation("5.5E+15") == "5500000000000000")
    }

    @Test func digitsSurviveSeparatorsAndFloatNoise() {
        #expect(NumericText.digitsPreservingLength(from: "4111 1111 1111 1111") == "4111111111111111")
        #expect(NumericText.digitsPreservingLength(from: "4111-1111-1111-1111") == "4111111111111111")
        // Excel stores whole numbers as floats, leaving a trailing ".0".
        #expect(NumericText.digitsPreservingLength(from: "4111111111111111.0") == "4111111111111111")
    }

    @Test func expandedNotationKeepsFullCardLength() {
        let expanded = NumericText.digitsPreservingLength(from: "4.11111111111111E+15")
        #expect(expanded.count == 16)
    }
}

// MARK: - Excel's 1900 leap-year bug

struct ExcelDateTests {
    private func parts(_ serial: Double) -> (year: Int, month: Int, day: Int)? {
        ExcelDate.components(fromSerial: serial)
    }

    @Test func handlesTheNonExistentLeapDay() throws {
        // Serial 59 is 28 February 1900 and 61 is 1 March 1900. Serial 60 is the
        // phantom day Excel believes in, and the epoch differs either side of it.
        let before = try #require(parts(59))
        #expect(before.year == 1900)
        #expect(before.month == 2)
        #expect(before.day == 28)

        let after = try #require(parts(61))
        #expect(after.year == 1900)
        #expect(after.month == 3)
        #expect(after.day == 1)
    }

    @Test func convertsModernSerialsCorrectly() throws {
        // Serial 25569 is the Unix epoch.
        let epoch = try #require(parts(25569))
        #expect(epoch.year == 1970)
        #expect(epoch.month == 1)
        #expect(epoch.day == 1)
    }

    @Test func detectsDateNumberFormats() {
        #expect(ExcelDate.isDateFormat(id: 14, customCode: nil))
        #expect(!ExcelDate.isDateFormat(id: 0, customCode: nil))
        #expect(ExcelDate.isDateFormat(id: 165, customCode: "mm/yy"))
        #expect(!ExcelDate.isDateFormat(id: 165, customCode: "#,##0.00"))
        // A "d" inside literal text is not a date token.
        #expect(!ExcelDate.codeDescribesDate("\"paid\"0.00"))
    }
}

// MARK: - Expiry recovery

struct ExpiryParserTests {
    private func cell(_ text: String) -> SpreadsheetCell {
        SpreadsheetCell(text: text, numericValue: nil, isDateFormatted: false)
    }

    @Test func parsesTextualForms() throws {
        #expect(ExpiryParser.parse(cell("12/26"))?.month == "12")
        #expect(ExpiryParser.parse(cell("12/26"))?.year == "26")
        #expect(ExpiryParser.parse(cell("12/2026"))?.year == "26")
        #expect(ExpiryParser.parse(cell("1226"))?.month == "12")
        #expect(ExpiryParser.parse(cell("1226"))?.year == "26")
        #expect(ExpiryParser.parse(cell("06-27"))?.month == "06")
    }

    @Test func recoversExpiryFromDateMangledByExcel() throws {
        // Typing 12/26 into a General cell makes Excel store 26 December of the
        // current year, putting the expiry year into the day component.
        let reference = try #require(
            ExcelDate.calendar.date(from: DateComponents(year: 2026, month: 6, day: 1))
        )
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 26
        let date = try #require(ExcelDate.calendar.date(from: components))
        let serial = date.timeIntervalSince1970 / 86_400 + 25569

        let dateCell = SpreadsheetCell(text: "", numericValue: serial, isDateFormatted: true)
        let result = try #require(ExpiryParser.parse(dateCell, referenceDate: reference))
        #expect(result.month == "12")
        #expect(result.year == "26")
        #expect(result.note != nil)
    }

    @Test func treatsFirstOfMonthAsFourDigitYear() throws {
        // 12/2026 becomes 1 December 2026, where the year component is genuine.
        let reference = try #require(
            ExcelDate.calendar.date(from: DateComponents(year: 2026, month: 6, day: 1))
        )
        var components = DateComponents()
        components.year = 2028
        components.month = 12
        components.day = 1
        let date = try #require(ExcelDate.calendar.date(from: components))
        let serial = date.timeIntervalSince1970 / 86_400 + 25569

        let dateCell = SpreadsheetCell(text: "", numericValue: serial, isDateFormatted: true)
        let result = try #require(ExpiryParser.parse(dateCell, referenceDate: reference))
        #expect(result.month == "12")
        #expect(result.year == "28")
    }

    @Test func combinesSeparateColumns() throws {
        let result = try #require(ExpiryParser.parse(monthText: "3", yearText: "2027"))
        #expect(result.month == "03")
        #expect(result.year == "27")
    }
}

// MARK: - Quoted CSV fields

struct DelimitedTextReaderTests {
    @Test func keepsCommasInsideQuotedFields() {
        let text = "num,addr\n4111111111111111,\"12 Main St, Apt 4\""
        let rows = DelimitedTextReader.read(text: text, delimiter: ",")
        #expect(rows.count == 2)
        #expect(rows[1].count == 2)
        #expect(rows[1][1].text == "12 Main St, Apt 4")
    }

    @Test func handlesEscapedQuotesAndEmbeddedNewlines() {
        let text = "a,b\n\"say \"\"hi\"\"\",\"line1\nline2\""
        let rows = DelimitedTextReader.read(text: text, delimiter: ",")
        #expect(rows[1][0].text == "say \"hi\"")
        #expect(rows[1][1].text.contains("line1"))
        #expect(rows[1][1].text.contains("line2"))
    }

    @Test func detectsDelimiterByColumnConsistency() {
        // Commas inside the address must not win over the real tab delimiter.
        let tabbed = "num\taddr\n4111111111111111\t12 Main St, Apt 4, Sydney"
        #expect(DelimitedTextReader.detectDelimiter(in: tabbed) == "\t")

        let comma = "num,exp,cvv\n4111111111111111,12/26,123"
        #expect(DelimitedTextReader.detectDelimiter(in: comma) == ",")
    }

    @Test func handlesCarriageReturnLineEndings() {
        let text = "a,b\r\n1,2\r\n3,4"
        let rows = DelimitedTextReader.read(text: text, delimiter: ",")
        #expect(rows.count == 3)
        #expect(rows[2][1].text == "4")
    }
}

// MARK: - Base shortening

struct BaseLabelTests {
    /// The two real examples from the export, with their exact expected results.
    @Test func shortensRealExamples() {
        #expect(BaseLabel.shorten("2026_07_25_US_TR_CA(wan***8)") == "07_25_US_TR_CA(wan)")
        #expect(BaseLabel.shorten("2026_07_26_DE_CA_CH(Ace*****)") == "07_26_DE_CA_CH(Ace)")
    }

    @Test func handlesMissingBracketAndSingleDigits() {
        #expect(BaseLabel.shorten("2026_07_25_US_TR_CA") == "07_25_US_TR_CA")
        #expect(BaseLabel.shorten("2026_7_5_US_TR_CA") == "07_05_US_TR_CA")
    }

    @Test func keepsOriginalWhenNothingUsefulRemains() {
        // A value with no recognisable structure must not be reduced to nothing.
        #expect(!BaseLabel.shorten("randomlabel").isEmpty)
    }

    @Test func fallsBackWhenShapeIsUnfamiliar() {
        // No leading year, so the general path handles it.
        let result = BaseLabel.shorten("CHASE_FULLZ_2026-07-25")
        #expect(result.contains("07_25"))
        #expect(!result.isEmpty)
    }
}

// MARK: - State derivation

struct PostcodeStateTests {
    @Test func derivesAustralianStatesAtRangeEdges() {
        #expect(PostcodeState.resolve(postcode: "2000", country: "AU").state == "NSW")
        #expect(PostcodeState.resolve(postcode: "3000", country: "AU").state == "VIC")
        #expect(PostcodeState.resolve(postcode: "4000", country: "AU").state == "QLD")
        #expect(PostcodeState.resolve(postcode: "5000", country: "AU").state == "SA")
        #expect(PostcodeState.resolve(postcode: "7000", country: "AU").state == "TAS")
        // Boundary between NSW and ACT.
        #expect(PostcodeState.resolve(postcode: "2599", country: "AU").state == "NSW")
        #expect(PostcodeState.resolve(postcode: "2600", country: "AU").state == "ACT")
        #expect(PostcodeState.resolve(postcode: "2619", country: "AU").state == "NSW")
    }

    @Test func derivesUSStatesFromZip() {
        #expect(PostcodeState.resolve(postcode: "90210", country: "US").state == "CA")
        #expect(PostcodeState.resolve(postcode: "10001", country: "US").state == "NY")
        #expect(PostcodeState.resolve(postcode: "75001", country: "US").state == "TX")
    }

    /// The one genuinely ambiguous abbreviation, resolved by postcode length.
    @Test func resolvesWashingtonVersusWesternAustralia() {
        let westernAustralia = PostcodeState.resolve(postcode: "6000", country: "")
        #expect(westernAustralia.state == "WA")
        #expect(westernAustralia.region == .australia)

        let washington = PostcodeState.resolve(postcode: "98101", country: "")
        #expect(washington.state == "WA")
        #expect(washington.region == .unitedStates)
    }

    @Test func leavesStateBlankWhenPostcodeIsUnusable() {
        #expect(PostcodeState.resolve(postcode: "", country: "GB").state.isEmpty)
        #expect(PostcodeState.resolve(postcode: "SW1A 1AA", country: "GB").state.isEmpty)
    }

    @Test func recognisesUSStateValues() {
        #expect(PostcodeState.looksLikeUSState("California"))
        #expect(PostcodeState.looksLikeUSState("TX"))
        #expect(PostcodeState.looksLikeUSState("Washington"))
        // WA is shared with Western Australia, so it is not proof of a US address.
        #expect(!PostcodeState.looksLikeUSState("WA"))
        #expect(!PostcodeState.looksLikeUSState("Sydney"))
    }
}

// MARK: - Chinese character removal

struct TextSanitizerTests {
    @Test func stripsChineseFromPartlyChineseValue() {
        #expect(TextSanitizer.clean("John 王") == "John")
        #expect(TextSanitizer.clean("Sydney 悉尼 NSW") == "Sydney NSW")
    }

    @Test func leavesFieldEmptyWhenEntirelyChinese() {
        #expect(TextSanitizer.clean("创建时间").isEmpty)
        #expect(TextSanitizer.clean("北京").isEmpty)
    }

    @Test func tidiesPunctuationLeftBehind() {
        // Removing the middle component must not leave a doubled comma.
        let result = TextSanitizer.clean("Sydney, 中国, NSW")
        #expect(!result.contains(",,"))
        #expect(!result.hasSuffix(","))
        #expect(result.contains("Sydney"))
        #expect(result.contains("NSW"))
    }

    @Test func foldsFullWidthLatinRatherThanDiscardingIt() {
        #expect(TextSanitizer.clean("ＪＯＨＮ") == "JOHN")
    }

    @Test func normalisesNonBreakingSpaces() {
        #expect(TextSanitizer.clean("12\u{00A0}Main\u{00A0}St") == "12 Main St")
    }

    @Test func detectsRemovableScript() {
        #expect(TextSanitizer.containsRemovableScript("创建时间"))
        #expect(!TextSanitizer.containsRemovableScript("John Smith"))
    }
}

// MARK: - Header and column detection
