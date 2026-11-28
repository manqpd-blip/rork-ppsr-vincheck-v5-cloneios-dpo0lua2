//
//  PastedCardLineTests.swift
//  PPSRVINCheckV2Tests
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

// MARK: - Reading a pasted list

/// The paste screen's promise is that nothing is dropped in silence: every line
/// comes back either as a card or as a named failure the user can act on.
struct PastedCardLineTests {
    /// 15 January 2027, so an expiry warning is a fact rather than a moving target.
    private let reference = Date(timeIntervalSince1970: 1_800_000_000)

    /// Every line is accounted for, and each failure names its own reason — a total
    /// cannot be acted on, because the fix differs every time.
    @Test func everyLineComesBackAsACardOrANamedFailure() {
        let report = CardLineParser.read("""
        4111111111111111|12|28|123

        not a card at all
        5555555555554444,06,27,456
        """, referenceDate: reference)

        // Blank lines are ignored; non-card lines are excluded without errors.
        #expect(report.parsedCardCount == 2)
        #expect(report.readableCount == 2)
        #expect(report.excludedNonCardCount == 1)
        #expect(report.unreadableCount == 0)
        #expect(report.parsedDescription == "2 cards parsed")

        #expect(CardLineParser.read("411111111111|12|28|123").excludedNonCardCount == 1)
        #expect(CardLineParser.read("4111111111111111|13|28|123").excludedNonCardCount == 1)
        #expect(CardLineParser.read("4111111111111111|12|28|1").excludedNonCardCount == 1)
        #expect(CardLineParser.read("4111111111111111").excludedNonCardCount == 1)
    }

    /// One line is split several ways and each split fails differently. Reporting the
    /// attempt that got furthest is what makes the message true: a leading name would
    /// otherwise be blamed for there being no card number.
    @Test func theMostTellingFailureIsTheOneReported() {
        let report = CardLineParser.read("Jane Smith, 4111111111111111, 12, 28, 12")
        #expect(report.excludedNonCardCount == 1)
        #expect(report.isClean)
    }

    /// A combined expiry in one column is how a spreadsheet usually holds it and used
    /// to be dropped without a word; the shapes that already worked still do.
    @Test func theShapesAPasteActuallyArrivesInAreRead() {
        #expect(CardLineParser.card(in: "4111111111111111|12/28|123")
            == ParsedCardLine(number: "4111111111111111", month: "12", year: "28", cvv: "123"))
        #expect(CardLineParser.card(in: "4111111111111111,1228,123")?.formattedExpiry == "12/28")
        #expect(CardLineParser.card(in: "4111111111111111 12/28 123")?.formattedExpiry == "12/28")
        #expect(CardLineParser.card(in: "4111111111111111,12,28,123,John,Extra")?.cvv == "123")
        #expect(CardLineParser.card(in: "4111111111111111;12;2027;456")?.year == "27")
        #expect(CardLineParser.card(in: "4111111111111111|2028|12|123")?.formattedExpiry == "12/28")
    }

    /// A repeat must not be added twice or counted as new. A non-Luhn number is
    /// automatically excluded as non-card data, while a past expiry remains advisory.
    @Test func repeatsAreSkippedNonLuhnLinesAreExcludedAndWarningsAreAdvisory() {
        let report = CardLineParser.read("""
        4111111111111111|12|28|123
        4111111111111111|12|28|123
        5555555555554444|06|27|456
        4111111111111112|12|28|123
        4444333322221111|12|26|123
        """, existingNumbers: ["5555555555554444"], referenceDate: reference)

        #expect(report.importableCount == 2)
        #expect(report.skippedCount == 2)
        #expect(report.excludedNonCardCount == 1)
        #expect(report.unreadableCount == 0)
        #expect(report.lines[1].warnings.contains(.repeatedInPaste))
        #expect(report.lines[2].warnings.contains(.alreadySaved))
        #expect(report.lines[3].warnings.contains(.alreadyExpired))
        #expect(report.isClean)

        // Direct single-line and clipboard checks also ignore non-Luhn numbers.
        #expect(CardLineParser.card(in: "4111111111111112|12|28|123") == nil)
        #expect(CardLineParser.looksLikeCardData("4111111111111112|12|28|123") == false)
    }

    /// The clipboard is taken in without being asked for, so it has to refuse anything
    /// that plainly is not card data — while still absorbing a real list that fails to
    /// parse, because those lines need reporting.
    @Test func onlyCardDataIsAbsorbedFromTheClipboard() {
        #expect(CardLineParser.looksLikeCardData("4111111111111111|12|28|123"))
        #expect(CardLineParser.looksLikeCardData("card 4111111111111111 but no expiry"))
        #expect(CardLineParser.looksLikeCardData("https://www.ppsr.gov.au/check") == false)
        #expect(CardLineParser.looksLikeCardData("Call me on 0412 345 678") == false)
    }

    /// Failures are handed back exactly as written and can be lifted out without
    /// disturbing the lines that read cleanly.
    @Test func failedLinesCanBeCopiedOutOrRemoved() {
        let text = """
        4111111111111111|12|28|123
        rubbish
        5555555555554444|06|27|456
        """
        let report = CardLineParser.read(text, referenceDate: reference)
        #expect(report.excludedNonCardCount == 1)
        #expect(report.isClean)

        let cleaned = CardLineParser.removing(
            lines: [2],
            from: text
        )
        #expect(cleaned == "4111111111111111|12|28|123\n5555555555554444|06|27|456")
        #expect(CardLineParser.read(cleaned, referenceDate: reference).isClean)
    }

    /// An expiry written year first is the most common way a good card line goes
    /// wrong. Only one reading of each of these is possible, so refusing them would
    /// be pedantry rather than safety.
    @Test func backwardsExpiriesAreTurnedAround() {
        #expect(CardLineParser.card(in: "4111111111111111|27/12|123")?.formattedExpiry == "12/27")
        #expect(CardLineParser.card(in: "4111111111111111|26|10|123")?.formattedExpiry == "10/26")
        #expect(CardLineParser.card(in: "4111111111111111|2026/09|123")?.formattedExpiry == "09/26")
        #expect(CardLineParser.card(in: "4111111111111111|2029|3|123")?.formattedExpiry == "03/29")
        #expect(CardLineParser.card(in: "4111111111111111|30|01|123")?.formattedExpiry == "01/30")

        // Both values could be a month, so the conventional order is kept rather
        // than guessed at.
        #expect(CardLineParser.card(in: "4111111111111111|09|12|123")?.formattedExpiry == "09/12")

        // The turn-around is reported, never applied behind the user's back.
        let report = CardLineParser.read("4111111111111111|27/12|123", referenceDate: reference)
        #expect(report.lines.first?.warnings.contains(.expiryReordered("12/27")) == true)
        #expect(report.importableCount == 1)
    }

    /// A paste comes from wherever the user had the data: the number in groups of
    /// four, labels in front of the values, and the code as often before the expiry
    /// as after it. None of those can be read by splitting on a separator.
    @Test func aPasteIsReadWhateverOrderAndSpacingItArrivesIn() {
        let spaced = CardLineParser.card(in: "4111 1111 1111 1111 exp: 12/28 cvv: 123")
        #expect(spaced?.number == "4111111111111111")
        #expect(spaced?.formattedExpiry == "12/28")
        #expect(spaced?.cvv == "123")

        // The code before the expiry, with nothing to say which is which but length.
        #expect(CardLineParser.card(in: "4111111111111111 123 12/28")?.cvv == "123")
        #expect(CardLineParser.card(in: "4111111111111111 123 12 28")?.formattedExpiry == "12/28")

        // Labels first, number last, and the number still found among the groups.
        let labelled = CardLineParser.card(in: "cvv 456 expiry 06/27 5555 5555 5555 4444")
        #expect(labelled?.number == "5555555555554444")
        #expect(labelled?.cvv == "456")

        // Amex groups 4-6-5 and carries a four-digit code.
        let amex = CardLineParser.card(in: "3782 822463 10005 | 1228 | 1234")
        #expect(amex?.number == "378282246310005")
        #expect(amex?.cvv == "1234")
    }

    /// A spreadsheet row that cannot become a card is held back with its own reason,
    /// exactly as a pasted line is, so one vocabulary covers both screens.
    @Test func spreadsheetRowsThatCannotBeReadAreListedWithTheirReason() {
        func cell(_ text: String) -> SpreadsheetCell {
            SpreadsheetCell(text: text, numericValue: nil, isDateFormatted: false)
        }
        let rows: [[SpreadsheetCell]] = [
            [cell("Card Number"), cell("Expiry"), cell("CVV")],
            [cell("4111111111111111"), cell("12/28"), cell("123")],
            [cell("Jane Smith"), cell("no card here"), cell("")],
            [cell("41111111111"), cell("12/28"), cell("123")],
        ]
        let preview = SpreadsheetImportPipeline.buildPreview(
            rows: rows,
            sourceName: "list.csv",
            sheetName: "Sheet1",
            existingNumbers: []
        )

        #expect(preview.cards.count == 1)
        #expect(preview.parsedCardCount == 1)
        #expect(preview.excludedNonCardCount == 2)
        #expect(preview.unreadableRows.isEmpty)
    }

    @Test func orderLinesAndPipeExportsExcludeOrderHeadersAndCountParsedCards() {
        let visa = "4" + String(repeating: "1", count: 15)
        let master = String(repeating: "5", count: 12) + String(repeating: "4", count: 4)
        let mixedPaste = [
            "order: 9205019",
            "Order ID: 10029384",
            "External Order: 98765432",
            "\(visa)|12|28|123",
            "Order: 1001 | \(master) | 06/27 | 456",
            "--- end of order ---"
        ].joined(separator: "\n")

        let report = CardLineParser.read(mixedPaste, referenceDate: reference)
        #expect(report.isClean)
        #expect(report.unreadable.isEmpty)
        #expect(report.parsedCardCount == 2)
        #expect(report.importableCount == 2)
        #expect(report.excludedNonCardCount == 4)
        #expect(report.parsedDescription == "2 cards parsed")
        #expect(report.importable.map(\.cvv) == ["123", "456"])

        let pipeExport = "Order: 9001 | \(visa) | 12/28 | 123 | Order: 9002 | \(master) | 06/27 | 789"
        let pipeReport = CardLineParser.read(pipeExport, referenceDate: reference)
        #expect(pipeReport.isClean)
        #expect(pipeReport.parsedCardCount == 2)
        #expect(pipeReport.importable.map(\.number) == [visa, master])
        #expect(pipeReport.importable.map(\.cvv) == ["123", "789"])
    }

    /// The saved card and the reported line come from one reader, so what the screen
    /// promises and what gets stored can never drift apart.
    @MainActor
    @Test func theCardModelReadsThroughTheSameParser() {
        let card = TestCard.parseLine("4111111111111111|12|28|123")
        #expect(card?.number == "4111111111111111")
        #expect(card?.formattedExpiry == "12/28")
        #expect(TestCard.parseLine("not a card") == nil)
        #expect(TestCard.parseLine("4111111111111112|12|28|123") == nil)
        #expect(TestCard.smartParse("4111111111111111|12|28|123\n4111111111111112|12|28|123\nnope").count == 1)
    }

    /// OCR screen reading still repairs a single confused digit when unique, while
    /// strictly rejecting unresolved non-Luhn numbers.
    @Test func screenReaderRepairsSingleConfusedDigitAndRejectsUnresolvedNonLuhn() {
        let repaired = CardScreenReader.cards(in: ["4111 1111 1111 1117 12/28 123"])
        #expect(repaired.count == 1)
        #expect(repaired.first?.number == "4111111111111111")
        #expect(repaired.first?.didRepairNumber == true)

        // Digit '2' has no unique single-glyph confusion partner to '1', so unresolved non-Luhn is excluded.
        let nonLuhn = CardScreenReader.cards(in: ["4111 1111 1111 1112 12/28 123"])
        #expect(nonLuhn.isEmpty)
    }
}
