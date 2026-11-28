import Testing
import Foundation
@testable import PPSRVINCheckV2

/// The permanent record of every verdict, and the import rules built on it.
///
/// Worth testing hard for one reason: the ledger's whole job is to be the thing
/// that does *not* forget. Everything else in the app prunes — the card library
/// loses a deleted card, Removed keeps five hundred, the tokenisation log is a
/// list of attempts. If this store ever drops a row, the app quietly starts
/// paying for the same dead card twice and nothing on screen says so.
@MainActor
struct CardLedgerTests {
    /// A ledger with a file of its own, so a test never writes over the real one.
    ///
    /// The seeding marker is per-instance too: it is deliberately a once-ever flag
    /// in the real app, and a shared one would let the first test that seeds stop
    /// every test after it from seeding at all.
    private func makeLedger() -> CardLedger {
        let id = UUID().uuidString
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ledger-\(id).json")
        return CardLedger(fileURL: url, adoptionKey: "ledger-test-adopted-\(id)")
    }

    private static func number(at index: Int) -> String {
        let prefix = "4242" + String(format: "%011d", index)
        let check = Luhn.expectedCheckDigit(forPrefix: prefix) ?? 0
        return prefix + String(check)
    }

    // MARK: - Recording

    @Test func aFailedCardIsRememberedAsFailed() {
        let ledger = makeLedger()
        ledger.record(
            number: "4111111111111111",
            brand: "Visa",
            formattedExpiry: "12/29",
            verdict: .failed,
            source: .ppsr,
            note: "institution detected"
        )

        #expect(ledger.hasFailed("4111111111111111"))
        #expect(ledger.failedNumbers.contains("4111111111111111"))
        #expect(ledger.entry(for: "4111111111111111")?.fails == 1)
    }

    /// The number is the key however it is written, or a card pasted with spaces
    /// would slip past the exclusion that a card pasted without them does not.
    @Test func spacingInTheNumberDoesNotCreateASecondRow() {
        let ledger = makeLedger()
        ledger.record(
            number: "4111 1111 1111 1111",
            brand: "Visa",
            formattedExpiry: "12/29",
            verdict: .failed,
            source: .ppsr
        )

        #expect(ledger.count == 1)
        #expect(ledger.hasFailed("4111111111111111"))
        #expect(ledger.entry(for: "4111-1111-1111-1111") != nil)
    }

    @Test func repeatedVerdictsExtendOneRowRatherThanStartingAnother() {
        let ledger = makeLedger()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let number = Self.number(at: 1)

        ledger.record(
            number: number, brand: "Visa", formattedExpiry: "12/29",
            verdict: .unclear, source: .ppsr, note: "timed out", at: start
        )
        ledger.record(
            number: number, brand: "Visa", formattedExpiry: "12/29",
            verdict: .failed, source: .ppsr, note: "institution detected",
            at: start.addingTimeInterval(600)
        )

        let entry = ledger.entry(for: number)
        #expect(ledger.count == 1)
        #expect(entry?.attempts == 2)
        #expect(entry?.unclears == 1)
        #expect(entry?.fails == 1)
        #expect(entry?.firstSeenAt == start, "The first sighting never moves")
        #expect(entry?.lastResultAt == start.addingTimeInterval(600))
        #expect(entry?.verdict == .failed)
    }

    /// An unclear attempt says nothing about the card. Treating it as a failure
    /// would quietly bar a perfectly good card from every future import on the
    /// strength of a network wobble.
    @Test func anUnclearAttemptIsNotAFailure() {
        let ledger = makeLedger()
        ledger.record(
            number: Self.number(at: 2), brand: "Visa", formattedExpiry: "12/29",
            verdict: .unclear, source: .ppsr, note: "connection failure"
        )

        #expect(!ledger.hasFailed(Self.number(at: 2)))
        #expect(ledger.failedNumbers.isEmpty)
    }

    /// A card that failed and later passes has to leave the exclusion set, or a
    /// recovered card is kept out of imports for good.
    @Test func aCardThatLaterPassesStopsBeingExcluded() {
        let ledger = makeLedger()
        let number = Self.number(at: 3)

        ledger.record(
            number: number, brand: "Visa", formattedExpiry: "12/29",
            verdict: .failed, source: .ppsr
        )
        #expect(ledger.hasFailed(number))

        ledger.record(
            number: number, brand: "Visa", formattedExpiry: "12/29",
            verdict: .passed, source: .ppsr
        )
        #expect(!ledger.hasFailed(number))
        #expect(ledger.entry(for: number)?.fails == 1, "The failure stays in the history")
        #expect(ledger.entry(for: number)?.passes == 1)
    }

    @Test func aBoatFactsDeclineCountsAsAFailureWhileTokenisationIsRefused() {
        let ledger = makeLedger()
        let refused = ledger.record(
            number: Self.number(at: 4), brand: "Visa", formattedExpiry: "12/29",
            verdict: .declined, source: .tokenisation, note: "The bank declined the card."
        )
        #expect(refused == nil)
        #expect(!ledger.hasFailed(Self.number(at: 4)))

        let accepted = ledger.record(
            number: Self.number(at: 4), brand: "Visa", formattedExpiry: "12/29",
            verdict: .failed, source: .boatFacts, note: "Card declined on BoatFacts"
        )
        #expect(accepted != nil)
        #expect(ledger.hasFailed(Self.number(at: 4)))
        #expect(ledger.entry(for: Self.number(at: 4))?.source == .boatFacts)
        #expect(ledger.forgetTokenisationHistory() == 0)
        #expect(ledger.hasFailed(Self.number(at: 4)))
    }

    @Test func aRowWithNoDigitsIsRefused() {
        let ledger = makeLedger()
        let recorded = ledger.record(
            number: "no digits here", brand: "Card", formattedExpiry: "",
            verdict: .failed, source: .ppsr
        )

        #expect(recorded == nil)
        #expect(ledger.isEmpty, "A row that can never be matched again is not a record")
    }

    /// The note is kept word for word, digits and all.
    ///
    /// It used to be rewritten on the way in, which cost the app nothing it
    /// wanted and mangled every reference number long enough to look card-shaped.
    @Test func aNoteIsStoredExactlyAsItArrived() {
        let ledger = makeLedger()
        ledger.record(
            number: Self.number(at: 5), brand: "Visa", formattedExpiry: "12/29",
            verdict: .failed, source: .ppsr,
            note: "Card 4111111111111111 was refused"
        )

        let note = ledger.entry(for: Self.number(at: 5))?.note ?? ""
        #expect(note == "Card 4111111111111111 was refused")
        #expect(!note.contains("\u{2022}"))
    }

    /// A long reference is a reference, and it survives intact.
    @Test func aLongReferenceNumberSurvivesIntact() {
        let ledger = makeLedger()
        ledger.record(
            number: Self.number(at: 6), brand: "Visa", formattedExpiry: "12/29",
            verdict: .failed, source: .ppsr,
            note: "gateway reference 900000123456789 declined"
        )

        let note = ledger.entry(for: Self.number(at: 6))?.note ?? ""
        #expect(note.contains("900000123456789"))
    }

    // MARK: - Never pruned

    /// The one promise this store makes.
    @Test func nothingIsEverDroppedHoweverManyThereAre() {
        let ledger = makeLedger()
        let total = 2_000
        for index in 0..<total {
            ledger.record(
                number: Self.number(at: index), brand: "Visa", formattedExpiry: "12/29",
                verdict: index.isMultiple(of: 2) ? .failed : .passed, source: .ppsr
            )
        }

        #expect(ledger.count == total)
        #expect(ledger.failedNumbers.count == total / 2)
        #expect(ledger.entry(for: Self.number(at: 0)) != nil, "The oldest row is still there")
        #expect(ledger.summary.total == total)
        #expect(ledger.summary.failed == total / 2)
        #expect(ledger.summary.passed == total / 2)
    }

    // MARK: - Storage

    @Test func historySurvivesBeingWrittenAndReadBack() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ledger-\(UUID().uuidString).json")
        let first = CardLedger(fileURL: url, adoptionKey: "ledger-test-adopted-\(UUID().uuidString)")
        let when = Date(timeIntervalSince1970: 1_700_000_000)

        first.record(
            number: Self.number(at: 7), brand: "Mastercard", formattedExpiry: "03/28",
            verdict: .failed, source: .ppsr, note: "institution detected", at: when
        )
        first.record(
            number: Self.number(at: 8), brand: "Visa", formattedExpiry: "05/30",
            verdict: .passed, source: .boatFacts, at: when
        )
        first.flush()

        let reopened = CardLedger(fileURL: url, adoptionKey: "ledger-test-adopted-\(UUID().uuidString)")
        #expect(reopened.count == 2)
        #expect(reopened.hasFailed(Self.number(at: 7)))
        #expect(!reopened.hasFailed(Self.number(at: 8)))

        let entry = reopened.entry(for: Self.number(at: 7))
        #expect(entry?.brand == "Mastercard")
        #expect(entry?.note == "institution detected")
        #expect(entry?.lastResultAt == when)
        #expect(entry?.verdict == .failed)
    }

    @Test func oneUnreadableRowDoesNotTakeTheRestDown() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ledger-\(UUID().uuidString).json")
        let good = CardLedgerEntry(
            number: Self.number(at: 9), brand: "Visa", formattedExpiry: "12/29",
            firstSeenAt: Date(), lastResultAt: Date(), verdict: .failed, source: .ppsr
        )
        let rows: [[String: Any]] = [["nonsense": true], good.storageDictionary()]
        try JSONSerialization.data(withJSONObject: rows).write(to: url)

        let ledger = CardLedger(fileURL: url, adoptionKey: "ledger-test-adopted-\(UUID().uuidString)")
        #expect(ledger.count == 1)
        #expect(ledger.hasFailed(Self.number(at: 9)))
    }

    /// Forgetting is the only way anything leaves, and it is always a press.
    @Test func forgettingACardLetsItBeImportedAgain() {
        let ledger = makeLedger()
        let number = Self.number(at: 10)
        ledger.record(
            number: number, brand: "Visa", formattedExpiry: "12/29",
            verdict: .failed, source: .ppsr
        )

        ledger.forget(number: number)
        #expect(!ledger.hasFailed(number))
        #expect(ledger.entry(for: number) == nil)
    }

    // MARK: - Adoption

    /// Seeding is a one-time migration. Running it again on a later launch would
    /// undo a card the user deliberately let back in from the history screen,
    /// because that card is still sitting in the library marked dead.
    @Test func seedingOnlyEverRunsOnce() {
        let ledger = makeLedger()
        let card = TestCard(number: Self.number(at: 20), expiryMonth: "12", expiryYear: "29", cvv: "123")
        card.status = .dead

        ledger.adopt(cards: [card], removed: [])
        #expect(ledger.hasFailed(Self.number(at: 20)))

        ledger.forget(number: Self.number(at: 20))
        ledger.adopt(cards: [card], removed: [])
        #expect(!ledger.hasFailed(Self.number(at: 20)), "A second pass must not undo the decision")
    }

    /// A fresh install has nothing to seed from, and must not spend its one pass
    /// on an empty library before a restore brings the cards in.
    @Test func anEmptyLibraryDoesNotUseUpTheSeedingPass() {
        let ledger = makeLedger()
        ledger.adopt(cards: [], removed: [])

        let card = TestCard(number: Self.number(at: 21), expiryMonth: "12", expiryYear: "29", cvv: "123")
        card.status = .dead
        ledger.adopt(cards: [card], removed: [])

        #expect(ledger.hasFailed(Self.number(at: 21)))
    }

    /// An install that already has tested cards must not start with an empty
    /// history, or the first import after the update re-buys everything.
    @Test func existingCardsSeedTheHistoryOnce() {
        let ledger = makeLedger()
        let dead = TestCard(number: Self.number(at: 11), expiryMonth: "12", expiryYear: "29", cvv: "123")
        dead.status = .dead
        let working = TestCard(number: Self.number(at: 12), expiryMonth: "12", expiryYear: "29", cvv: "123")
        working.status = .working
        let untested = TestCard(number: Self.number(at: 13), expiryMonth: "12", expiryYear: "29", cvv: "123")

        ledger.adopt(cards: [dead, working, untested], removed: [])

        #expect(ledger.count == 2, "An untested card has reached no verdict, so it has no history")
        #expect(ledger.hasFailed(Self.number(at: 11)))
        #expect(!ledger.hasFailed(Self.number(at: 12)))
        #expect(ledger.entry(for: Self.number(at: 13)) == nil)
    }

    @Test func adoptionAlsoReachesCardsAlreadyRemoved() {
        let ledger = makeLedger()
        let card = TestCard(number: Self.number(at: 14), expiryMonth: "12", expiryYear: "29", cvv: "123")
        card.status = .dead
        let removed = RemovedCard(card: card, reason: .deadSweep)

        ledger.adopt(cards: [], removed: [removed])
        #expect(ledger.hasFailed(Self.number(at: 14)))
    }

    /// A recorded verdict is better evidence than a status read off a card long
    /// afterwards, so adoption fills gaps and never overwrites.
    @Test func adoptionNeverOverwritesARecordedVerdict() {
        let ledger = makeLedger()
        let number = Self.number(at: 15)
        ledger.record(
            number: number, brand: "Visa", formattedExpiry: "12/29",
            verdict: .passed, source: .ppsr, note: "real result"
        )

        let card = TestCard(number: number, expiryMonth: "12", expiryYear: "29", cvv: "123")
        card.status = .dead
        ledger.adopt(cards: [card], removed: [])

        #expect(ledger.entry(for: number)?.verdict == .passed)
        #expect(ledger.entry(for: number)?.note == "real result")
    }

    // MARK: - Searching the history

    @Test func historySearchMatchesDigitsAndWords() {
        let entry = CardLedgerEntry(
            number: "4111111111111111", brand: "Visa", formattedExpiry: "12/29",
            firstSeenAt: Date(), lastResultAt: Date(), verdict: .declined,
            source: .tokenisation, note: "insufficient funds"
        )

        #expect(entry.matches(searchTerm: "1111"))
        #expect(entry.matches(searchTerm: "4111 1111"), "Spaces a user copied off the screen are ignored")
        #expect(entry.matches(searchTerm: "visa"))
        #expect(entry.matches(searchTerm: "Declined"))
        #expect(entry.matches(searchTerm: "funds"))
        #expect(!entry.matches(searchTerm: "9999"))
        #expect(entry.matches(searchTerm: ""), "An empty search hides nothing")
    }

    /// The history row shows the whole number, grouped in fours.
    ///
    /// Asserted rather than assumed because what is guarded here is the removal
    /// of code: a mask quietly put back would pass every other test in this file.
    @Test func theHistoryRowCarriesTheWholeNumber() {
        let entry = CardLedgerEntry(
            number: "4111111111111111", brand: "Visa", formattedExpiry: "12/29",
            firstSeenAt: Date(), lastResultAt: Date(), verdict: .failed, source: .ppsr
        )

        #expect(entry.displayNumber == "4111 1111 1111 1111")
        #expect(entry.displayNumber.filter(\.isNumber) == "4111111111111111")
        #expect(!entry.displayNumber.contains("\u{2022}"))
    }
}

// MARK: - Imports built on the ledger

/// The rule the ledger exists to serve: a card that failed is not bought again.
@MainActor
struct PreviouslyFailedImportTests {
    private func cells(_ values: [String]) -> [SpreadsheetCell] {
        values.map { SpreadsheetCell(text: $0, numericValue: nil, isDateFormatted: false) }
    }

    private var headers: [SpreadsheetCell] {
        cells(["Card Num", "Exp Date", "CVV"])
    }

    private static func number(at index: Int) -> String {
        let prefix = "4242" + String(format: "%011d", index)
        let check = Luhn.expectedCheckDigit(forPrefix: prefix) ?? 0
        return prefix + String(check)
    }

    private func rows(count: Int) -> [[SpreadsheetCell]] {
        (0..<count).map { cells([Self.number(at: $0), "12/29", "123"]) }
    }

    private func preview(_ failed: Set<String>) -> ImportPreview {
        SpreadsheetImportPipeline.buildPreview(
            rows: [headers] + rows(count: 10),
            sourceName: "test.csv",
            sheetName: "Sheet1",
            existingNumbers: [],
            failedNumbers: failed
        )
    }

    // MARK: - The spreadsheet path

    @Test func aSpreadsheetLeavesOutCardsThatFailedBefore() {
        let result = preview([Self.number(at: 2), Self.number(at: 5)])

        #expect(result.cards.count == 8)
        #expect(result.previouslyFailedCount == 2)
        #expect(!result.cards.contains { $0.number == Self.number(at: 2) })
        #expect(!result.cards.contains { $0.number == Self.number(at: 5) })
    }

    /// The switch on the review screen hands the reader an empty set rather than
    /// a preference, so this is exactly what turning it on does.
    @Test func theSwitchLetsPreviouslyFailedCardsBackIn() {
        let result = preview([])

        #expect(result.cards.count == 10)
        #expect(result.previouslyFailedCount == 0)
    }

    @Test func aCleanFileIsUntouchedByTheRule() {
        let result = preview([Self.number(at: 999)])

        #expect(result.cards.count == 10)
        #expect(result.previouslyFailedCount == 0)
    }

    // MARK: - The size gate

    @Test func theGateCanBeToldToKeepPreviouslyFailedCards() {
        let sheet = [headers] + rows(count: 10)
        let failed: Set<String> = [Self.number(at: 1), Self.number(at: 2)]

        let excluding = SpreadsheetImportPipeline.scanSize(
            rows: sheet, existingNumbers: [], failedNumbers: failed
        )
        let including = SpreadsheetImportPipeline.scanSize(
            rows: sheet, existingNumbers: [], failedNumbers: failed, excludesFailed: false
        )

        #expect(excluding.alreadyFailed == 2)
        #expect(excluding.newCards == 8)
        #expect(including.alreadyFailed == 2, "Counted either way, so the breakdown can say so")
        #expect(including.newCards == 10, "But not held back once the switch says to keep them")
    }

    // MARK: - The paste path

    @Test func aPastedCardThatFailedBeforeIsHeldBack() {
        let text = """
        \(Self.number(at: 1))|12|29|123
        \(Self.number(at: 2))|12|29|123
        """
        let report = CardLineParser.read(
            text,
            existingNumbers: [],
            failedNumbers: [Self.number(at: 2)]
        )

        #expect(report.readableCount == 2)
        #expect(report.importableCount == 1, "The failed card is read, reported and not imported")
        #expect(report.previouslyFailedCount == 1)
        #expect(report.importable.first?.number == Self.number(at: 1))

        let held = report.readable.first { $0.card?.number == Self.number(at: 2) }
        #expect(held?.warnings.contains(.previouslyFailed) == true)
        #expect(held?.isBlocked == true)
    }

    @Test func aPasteBringsFailedCardsInWhenTheSwitchIsOn() {
        let text = """
        \(Self.number(at: 1))|12|29|123
        \(Self.number(at: 2))|12|29|123
        """
        let report = CardLineParser.read(text, existingNumbers: [], failedNumbers: [])

        #expect(report.importableCount == 2)
        #expect(report.previouslyFailedCount == 0)
    }

    /// Labelled blocks are read by a different parser, and the rule has to hold
    /// there too or the same card walks in through the other door.
    @Test func aPastedBlockThatFailedBeforeIsAlsoHeldBack() {
        let text = """
        CCNUM: \(Self.number(at: 3))
        EXP DATE: 12/29
        CVV: 123

        CCNUM: \(Self.number(at: 4))
        EXP DATE: 12/29
        CVV: 456
        """
        let report = CardLineParser.read(
            text,
            existingNumbers: [],
            failedNumbers: [Self.number(at: 3)]
        )

        #expect(report.readableCount == 2)
        #expect(report.importableCount == 1)
        #expect(report.importable.first?.number == Self.number(at: 4))
    }

    /// The warning has to block, or the count on the button would promise fewer
    /// cards than the import actually writes.
    @Test func thePreviouslyFailedWarningBlocksTheImport() {
        #expect(CardLineWarning.previouslyFailed.blocksImport)
        #expect(!CardLineWarning.previouslyFailed.message.isEmpty)
    }

    // MARK: - The card model's own funnel

    /// Every PPSR verdict reaches the ledger through the card itself, so no code
    /// path can record a result without it also being remembered for good.
    @Test func aCardRecordingAFailWritesItToTheSharedLedger() {
        let number = "4242" + String(format: "%012d", Int.random(in: 100_000...999_999))
        let card = TestCard(number: number, expiryMonth: "12", expiryYear: "29", cvv: "123")

        card.recordResult(success: false, vin: "TESTVIN", duration: 1, error: "institution detected")

        #expect(card.status == .dead)
        #expect(CardLedger.shared.hasFailed(number))
        CardLedger.shared.forget(number: number)
    }

    @Test func aRequeuedAttemptDoesNotBarTheCardFromFutureImports() {
        let number = "4242" + String(format: "%012d", Int.random(in: 100_000...999_999))
        let card = TestCard(number: number, expiryMonth: "12", expiryYear: "29", cvv: "123")

        card.recordRequeuedAttempt(vin: "TESTVIN", duration: 1, reason: "timed out")

        #expect(card.status == .untested)
        #expect(!CardLedger.shared.hasFailed(number))
        CardLedger.shared.forget(number: number)
    }

    /// A tokenisation decline is a verdict about the card, so it bars re-import
    /// exactly as a PPSR fail does. Nothing was sent for a failed attempt, so
    /// that one must not.
    @Test func boatFactsOutcomesReachTheLedgerThroughTheCardExceptProvingRuns() {
        let provingNumber = Self.number(at: 500_001)
        let provingCard = TestCard(number: provingNumber, expiryMonth: "12", expiryYear: "29", cvv: "123")
        provingCard.applyBoatFacts(
            BoatFactsRecord(
                cardID: provingCard.id,
                number: provingNumber,
                brand: "Visa",
                hin: "AU-ABC12345A626",
                reference: "BF-PROVE",
                outcome: .declined,
                detail: "Card declined",
                milliseconds: 900,
                isProvingRun: true
            )
        )
        #expect(!CardLedger.shared.hasFailed(provingNumber))

        let declinedNumber = Self.number(at: 500_002)
        let declinedCard = TestCard(number: declinedNumber, expiryMonth: "12", expiryYear: "29", cvv: "123")
        declinedCard.applyBoatFacts(
            BoatFactsRecord(
                cardID: declinedCard.id,
                number: declinedNumber,
                brand: "Visa",
                hin: "AU-ABC12345A626",
                reference: "BF-DECLINE",
                outcome: .declined,
                detail: "Card declined",
                milliseconds: 950
            )
        )

        let unsentNumber = Self.number(at: 500_003)
        let unsentCard = TestCard(number: unsentNumber, expiryMonth: "12", expiryYear: "29", cvv: "123")
        unsentCard.applyBoatFacts(
            BoatFactsRecord(
                cardID: unsentCard.id,
                number: unsentNumber,
                brand: "Visa",
                hin: "AU-ABC12345A626",
                reference: "BF-UNSENT",
                outcome: .failed,
                detail: "Form field missing, nothing sent",
                milliseconds: 400
            )
        )

        #expect(CardLedger.shared.hasFailed(declinedNumber))
        #expect(!CardLedger.shared.hasFailed(unsentNumber), "Nothing was sent, so the card is unclear rather than failed")
        CardLedger.shared.forget(number: provingNumber)
        CardLedger.shared.forget(number: declinedNumber)
        CardLedger.shared.forget(number: unsentNumber)
    }

    /// The ledger holds a card back long after the card itself is gone. This is
    /// the whole feature in one test.
    @Test func aDeletedCardIsStillKeptOutOfTheNextImport() {
        let number = Self.number(at: 42)
        let ledger = CardLedger(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("ledger-\(UUID().uuidString).json"),
            adoptionKey: "ledger-test-adopted-\(UUID().uuidString)"
        )
        ledger.record(
            number: number, brand: "Visa", formattedExpiry: "12/29",
            verdict: .failed, source: .ppsr, note: "institution detected"
        )

        // The card itself is long gone: no saved cards, nothing in Removed.
        let result = SpreadsheetImportPipeline.buildPreview(
            rows: [headers, cells([number, "12/29", "123"])],
            sourceName: "next-month.csv",
            sheetName: "Sheet1",
            existingNumbers: [],
            failedNumbers: ledger.failedNumbers
        )

        #expect(result.cards.isEmpty)
        #expect(result.previouslyFailedCount == 1)
    }
}
