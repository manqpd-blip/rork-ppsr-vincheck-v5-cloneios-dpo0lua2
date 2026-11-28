import Testing
import Foundation
@testable import PPSRVINCheckV2

/// The gate that stands between a five-thousand-row export and a long read.
///
/// Worth testing hard rather than eyeballing, because every number it shows is a
/// number the user makes a decision on. A count that is optimistic by fifty means
/// "import all 4,312 new" quietly includes cards that were checked last month.
struct ImportSizeGateTests {
    private func cells(_ values: [String]) -> [SpreadsheetCell] {
        values.map { SpreadsheetCell(text: $0, numericValue: nil, isDateFormatted: false) }
    }

    private var headers: [SpreadsheetCell] {
        cells(["Card Num", "Exp Date", "CVV"])
    }

    /// `count` rows of distinct, valid card numbers.
    private func rows(count: Int, startingAt start: Int = 0) -> [[SpreadsheetCell]] {
        (0..<count).map { index in
            cells([Self.number(at: start + index), "12/29", "123"])
        }
    }

    /// A distinct Luhn-valid sixteen-digit number for row `index`.
    private static func number(at index: Int) -> String {
        let prefix = "4242" + String(format: "%011d", index)
        let check = Luhn.expectedCheckDigit(forPrefix: prefix) ?? 0
        return prefix + String(check)
    }

    private func scan(
        _ rows: [[SpreadsheetCell]],
        existing: Set<String> = [],
        failed: Set<String> = [],
        end: ImportFileEnd = .bottom
    ) -> ImportSizeScan {
        SpreadsheetImportPipeline.scanSize(
            rows: [headers] + rows,
            existingNumbers: existing,
            failedNumbers: failed,
            keepingEnd: end
        )
    }

    /// `count` rows carrying a date column, dated one day apart.
    private func datedRows(count: Int, newestFirst: Bool) -> [[SpreadsheetCell]] {
        (0..<count).map { index in
            let dayOffset = newestFirst ? count - index : index
            let day = 1 + dayOffset % 28
            let month = 1 + (dayOffset / 28) % 12
            let year = 2024 + dayOffset / 336
            let stamp = "\(year)-\(pad(month))-\(pad(day))"
            return cells([Self.number(at: index), "12/29", "123", stamp])
        }
    }

    private func pad(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    // MARK: - When it appears

    /// Small files must not be interrupted. The gate is for the ones that hurt.
    @Test func aSmallFileIsNeverGated() {
        let result = scan(rows(count: 40))
        #expect(result.cardRows == 40)
        #expect(!result.needsGate)
    }

    @Test func exactlyTheThresholdIsStillNotGated() {
        let result = scan(rows(count: ImportSizeScan.gateThreshold))
        #expect(result.cardRows == ImportSizeScan.gateThreshold)
        #expect(!result.needsGate, "The gate is for files over the threshold, not at it")
    }

    @Test func oneOverTheThresholdAsks() {
        let result = scan(rows(count: ImportSizeScan.gateThreshold + 1))
        #expect(result.needsGate)
    }

    // MARK: - Counting

    /// The counting pass has to agree with the real reader about what a card is.
    @Test func everyReadableRowIsCounted() {
        var sheet = rows(count: 10)
        sheet.append(cells(["not a card", "", ""]))
        sheet.append(cells(["", "", ""]))

        let result = scan(sheet)
        #expect(result.cardRows == 10)
        #expect(result.populatedRows == 11, "The blank row is not populated; the junk row is")
    }

    @Test func cardsAlreadySavedAreCountedAndExcluded() {
        let saved: Set<String> = [Self.number(at: 0), Self.number(at: 1), Self.number(at: 2)]
        let result = scan(rows(count: 20), existing: saved)

        #expect(result.cardRows == 20)
        #expect(result.alreadySaved == 3)
        #expect(result.newCards == 17)
        #expect(result.excludedCards == 3)
    }

    @Test func cardsThatAlreadyFailedAreCountedAndExcluded() {
        let dead: Set<String> = [Self.number(at: 5), Self.number(at: 6)]
        let result = scan(rows(count: 20), failed: dead)

        #expect(result.alreadyFailed == 2)
        #expect(result.newCards == 18)
    }

    /// A number saved *and* dead must not be subtracted twice.
    @Test func aCardThatIsBothSavedAndDeadIsExcludedOnce() {
        let both: Set<String> = [Self.number(at: 3)]
        let result = scan(rows(count: 10), existing: both, failed: both)

        #expect(result.alreadySaved == 1)
        #expect(result.alreadyFailed == 1)
        #expect(result.newCards == 9, "One row excluded, not two")
    }

    /// A file that repeats a row keeps the later copy, since the gate is about
    /// "the latest N" and the earlier one is the stale export.
    @Test func aRepeatedNumberKeepsItsLastAppearance() {
        var sheet = rows(count: 5)
        sheet.append(cells([Self.number(at: 1), "12/29", "123"]))

        let result = scan(sheet)
        #expect(result.cardRows == 6)
        #expect(result.repeatedInFile == 1)
        #expect(result.newCards == 5)
        #expect(result.eligibleRows.contains(5), "The last copy is the one kept")
        #expect(!result.eligibleRows.contains(1), "The earlier copy is dropped")
    }

    // MARK: - Choices

    /// Options that would do the same thing as "all" must not be offered.
    @Test func onlyTheSizesThatMeanSomethingAreOffered() {
        let small = scan(rows(count: 600))
        #expect(small.choices(excludingKnown: true) == [.all, .latest(500)])

        let large = scan(rows(count: 2_000))
        #expect(large.choices(excludingKnown: true) == [.all, .latest(500), .latest(1000), .latest(1500)])
    }

    /// Unticking the exclusion widens what is available, and the options follow.
    @Test func theOfferedSizesFollowTheExclusionCheckbox() {
        let saved = Set((0..<400).map { Self.number(at: $0) })
        let result = scan(rows(count: 900), existing: saved)

        #expect(result.newCards == 500)
        #expect(result.choices(excludingKnown: true) == [.all], "500 new leaves nothing for a 500 option")
        #expect(result.choices(excludingKnown: false) == [.all, .latest(500)])
    }

    @Test func aChoiceKeepsWhatItSaysItKeeps() {
        #expect(ImportSizeChoice.all.keeps(from: 4_312) == 4_312)
        #expect(ImportSizeChoice.latest(500).keeps(from: 4_312) == 500)
        #expect(ImportSizeChoice.latest(1500).keeps(from: 900) == 900, "Never claims more than exists")
    }

    // MARK: - Which rows survive

    /// "Latest 500" means the last 500 in the file, not the first.
    @Test func latestTakesTheEndOfTheFile() {
        let result = scan(rows(count: 800))
        guard let kept = result.rows(for: .latest(500), excludingKnown: true) else {
            Issue.record("A limit should produce a row set")
            return
        }
        #expect(kept.count == 500)
        #expect(kept.contains(799))
        #expect(!kept.contains(299))
        #expect(result.windowStart(for: .latest(500), excludingKnown: true) == 300)
    }

    /// The bug this whole control exists for: a file written newest-first was
    /// handed the *oldest* 500 by a gate that only ever took the bottom.
    @Test func latestTakesTheTopOfANewestFirstFile() {
        let result = scan(rows(count: 800), end: .top)
        guard let kept = result.rows(for: .latest(500), excludingKnown: true) else {
            Issue.record("A limit should produce a row set")
            return
        }
        #expect(kept.count == 500)
        #expect(kept.contains(0), "The very first row is the newest card")
        #expect(!kept.contains(500))
        #expect(!kept.contains(799), "The bottom of the file is the old end here")
        #expect(result.windowStart(for: .latest(500), excludingKnown: true) == 0)
    }

    /// Taking the whole file is the same read whichever way up it is.
    @Test func theEndChangesNothingWhenEverythingIsTaken() {
        let fromTop = scan(rows(count: 700), end: .top)
        let fromBottom = scan(rows(count: 700), end: .bottom)
        #expect(fromTop.newCards == fromBottom.newCards)
        #expect(fromTop.rows(for: .all, excludingKnown: false) == nil)
        #expect(fromBottom.rows(for: .all, excludingKnown: false) == nil)
    }

    /// A repeated number must resolve toward the end being kept, or the survivor
    /// lands in a row the import was never going to read.
    @Test func aRepeatedNumberKeepsTheCopyNearestTheChosenEnd() {
        var sheet = rows(count: 5)
        sheet.append(cells([Self.number(at: 1), "12/29", "123"]))

        let fromTop = scan(sheet, end: .top)
        #expect(fromTop.repeatedInFile == 1)
        #expect(fromTop.newCards == 5)
        #expect(fromTop.eligibleRows.contains(1), "The upper copy is the newest one here")
        #expect(!fromTop.eligibleRows.contains(5))
    }

    // MARK: - Naming the window

    /// The window has to be recognisable before the read, not after it.
    @Test func theWindowNamesItsOwnEnds() {
        let result = scan(rows(count: 800))
        guard let window = result.window(for: .latest(500), excludingKnown: true) else {
            Issue.record("A window should be describable")
            return
        }
        #expect(window.cardCount == 500)
        // Row one is the header, so the first data row is row two.
        #expect(window.firstSourceRow == 302)
        #expect(window.lastSourceRow == 801)
        #expect(window.finalSourceRow == 801)
        #expect(window.firstCard?.lastFour == String(Self.number(at: 300).suffix(4)))
        #expect(window.lastCard?.lastFour == String(Self.number(at: 799).suffix(4)))
        #expect(window.rowRangeDescription.contains("302"))
    }

    @Test func theWindowFollowsTheEndItIsTakenFrom() {
        let result = scan(rows(count: 800), end: .top)
        guard let window = result.window(for: .latest(500), excludingKnown: true) else {
            Issue.record("A window should be describable")
            return
        }
        #expect(window.firstSourceRow == 2, "Straight after the header")
        #expect(window.lastSourceRow == 501)
        #expect(window.firstCard?.lastFour == String(Self.number(at: 0).suffix(4)))
    }

    // MARK: - Reading the file's direction

    /// A dated file answers the question itself, so the user does not have to.
    @Test func aDateColumnPointsAtTheNewestEnd() {
        let dateHeaders = cells(["Card Num", "Exp Date", "CVV", "Date Added"])

        let newestFirst = SpreadsheetImportPipeline.scanSize(
            rows: [dateHeaders] + datedRows(count: 600, newestFirst: true),
            existingNumbers: [],
            failedNumbers: []
        )
        #expect(newestFirst.datedEnd == .top)

        let newestLast = SpreadsheetImportPipeline.scanSize(
            rows: [dateHeaders] + datedRows(count: 600, newestFirst: false),
            existingNumbers: [],
            failedNumbers: []
        )
        #expect(newestLast.datedEnd == .bottom)
    }

    /// No date column means no opinion, so the remembered answer stands. The
    /// expiry column must not be mistaken for one: every row would read as the
    /// same far-future month and the file would appear to have no direction.
    @Test func aFileWithoutDatesSaysNothingAboutItsDirection() {
        #expect(scan(rows(count: 600)).datedEnd == nil)
    }

    /// Excluded rows must not be smuggled back in by the window.
    @Test func excludedRowsStayOutOfTheWindow() {
        let saved: Set<String> = [Self.number(at: 795), Self.number(at: 799)]
        let result = scan(rows(count: 800), existing: saved)

        guard let kept = result.rows(for: .latest(100), excludingKnown: true) else {
            Issue.record("A limit should produce a row set")
            return
        }
        #expect(!kept.contains(795))
        #expect(!kept.contains(799))
        #expect(kept.count == 100)
    }

    /// Taking the file whole with nothing excluded must not filter at all.
    ///
    /// `nil` rather than a set of every index: the reader treats nil as "read it
    /// as it stands", which is the one path that has to behave exactly as it did
    /// before the gate existed.
    @Test func allWithNoExclusionDoesNotFilterAnything() {
        let result = scan(rows(count: 700))
        #expect(result.rows(for: .all, excludingKnown: false) == nil)
        #expect(result.rows(for: .all, excludingKnown: true) != nil)
    }

    // MARK: - End to end

    /// The gate's promise: what it counted is what the real read produces.
    ///
    /// The scan and the reader are two different passes over the same rows, so
    /// they are exactly the sort of pair that drifts. If this ever fails, the
    /// button said "Read 500 Cards" and the review screen showed some other number.
    @Test func theRealReadProducesWhatTheGatePromised() {
        let saved = Set((0..<50).map { Self.number(at: $0) })
        let sheet = [headers] + rows(count: 700)
        let result = SpreadsheetImportPipeline.scanSize(
            rows: sheet,
            existingNumbers: saved,
            failedNumbers: []
        )

        #expect(result.newCards == 650)

        let kept = result.rows(for: .latest(500), excludingKnown: true)
        let preview = SpreadsheetImportPipeline.buildPreview(
            rows: sheet,
            sourceName: "test.xlsx",
            sheetName: "Sheet1",
            existingNumbers: saved,
            keptRows: kept
        )

        #expect(preview.cards.count == 500)
        #expect(preview.cards.allSatisfy { !$0.isDuplicateOfExisting })
    }

    /// An unreadable row inside the chosen window is still reported.
    ///
    /// Narrowing the file must not quietly hide the rows that need fixing — but a
    /// junk row four hundred lines above the window is not dragged in either.
    @Test func unreadableRowsInsideTheWindowSurvive() {
        var sheet = rows(count: 600)
        sheet.insert(cells(["junk near the top", "", ""]), at: 10)
        sheet.append(cells(["junk at the bottom", "", ""]))

        let full = [headers] + sheet
        let result = SpreadsheetImportPipeline.scanSize(
            rows: full,
            existingNumbers: [],
            failedNumbers: []
        )
        let preview = SpreadsheetImportPipeline.buildPreview(
            rows: full,
            sourceName: "test.csv",
            sheetName: "Sheet1",
            existingNumbers: [],
            keptRows: result.rows(for: .latest(100), excludingKnown: true)
        )

        #expect(preview.cards.count == 100)
        #expect(preview.parsedCardCount == 100)
        #expect(preview.unreadableRowCount == 0)
        #expect(preview.excludedNonCardCount == 1)
    }

    /// The same promise from the other end: junk far below a top window is no
    /// more part of this import than junk far above a bottom one.
    @Test func unreadableRowsBelowATopWindowAreLeftOut() {
        var sheet = rows(count: 600)
        sheet.insert(cells(["junk near the top", "", ""]), at: 10)
        sheet.append(cells(["junk at the bottom", "", ""]))

        let full = [headers] + sheet
        let result = SpreadsheetImportPipeline.scanSize(
            rows: full,
            existingNumbers: [],
            failedNumbers: [],
            keepingEnd: .top
        )
        let preview = SpreadsheetImportPipeline.buildPreview(
            rows: full,
            sourceName: "test.csv",
            sheetName: "Sheet1",
            existingNumbers: [],
            keptRows: result.rows(for: .latest(100), excludingKnown: true)
        )

        #expect(preview.cards.count == 100)
        #expect(preview.parsedCardCount == 100)
        #expect(preview.unreadableRowCount == 0)
        #expect(preview.excludedNonCardCount == 1)
    }
}
