import XCTest
@testable import PPSRVINCheckV2

/// Covers the end-to-end deletion of tokenisation history.
///
/// The point of these is the "end to end" part: a stored-card verdict lives in
/// four separate places, and a purge that clears three of them leaves the app
/// looking clean while a card still carries a code with no history behind it.
/// Every test here checks the read-back, not the intention.
final class TokenisationPurgeTests: XCTestCase {
    private var temporaryDirectory: URL!

    override func setUp() {
        super.setUp()
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: true
        )
    }

    override func tearDown() {
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
        temporaryDirectory = nil
        super.tearDown()
    }

    // MARK: - Doubles

    @MainActor
    private func makeStore() -> TokenisationRecordStore {
        TokenisationRecordStore(
            fileURL: temporaryDirectory.appendingPathComponent("tokenisation_records_test.json")
        )
    }

    @MainActor
    private func makeLedger() -> CardLedger {
        CardLedger(
            fileURL: temporaryDirectory.appendingPathComponent("card_ledger_test.json"),
            adoptionKey: "card_ledger_adopted_test_\(UUID().uuidString)"
        )
    }

    @MainActor
    private func makeCard(
        number: String = "4631770080000000",
        status: CardStatus = .untested,
        accountCode: String? = "YBRU6A",
        outcome: TokenisationOutcome = .tokenised
    ) -> TestCard {
        let card = TestCard(number: number, expiryMonth: "09", expiryYear: "30", cvv: "123")
        card.status = status
        card.tokenisation = TokenisationRecord.make(
            cardID: card.id,
            number: number,
            brand: card.brand.rawValue,
            formattedExpiry: card.formattedExpiry,
            externalID: "ppsr-\(UUID().uuidString)",
            outcome: outcome,
            accountCode: accountCode
        )
        return card
    }

    @MainActor
    private func record(for card: TestCard) -> TokenisationRecord {
        card.tokenisation ?? TokenisationRecord.make(
            cardID: card.id,
            number: card.number,
            brand: card.brand.rawValue,
            formattedExpiry: card.formattedExpiry,
            externalID: "ppsr-\(UUID().uuidString)",
            outcome: .tokenised
        )
    }

    // MARK: - The attempt log

    @MainActor
    func testPurgeEmptiesTheAttemptLog() {
        let store = makeStore()
        let ledger = makeLedger()
        let card = makeCard()
        store.append(record(for: card))
        store.append(record(for: card))
        XCTAssertEqual(store.load().count, 2)

        let report = TokenisationHistoryPurge.purge(
            cards: [card],
            removedCards: [],
            recordStore: store,
            ledger: ledger
        )

        XCTAssertEqual(report.attemptRecords, 2)
        XCTAssertTrue(store.load().isEmpty, "records survived the purge")
    }

    @MainActor
    func testPurgeSurvivesARelaunchOfTheStore() {
        let url = temporaryDirectory.appendingPathComponent("relaunch.json")
        let first = TokenisationRecordStore(fileURL: url)
        let card = makeCard()
        first.append(record(for: card))
        first.removeAll()

        // A brand new reader on the same file: the deletion has to be on disk,
        // not just in whatever the first instance was holding.
        let second = TokenisationRecordStore(fileURL: url)
        XCTAssertTrue(second.load().isEmpty)
    }

    // MARK: - Cards

    @MainActor
    func testPurgeStripsTheRecordAndLeavesTheResultAlone() {
        let store = makeStore()
        let ledger = makeLedger()
        let card = makeCard(status: .untested)

        let report = TokenisationHistoryPurge.purge(
            cards: [card],
            removedCards: [],
            recordStore: store,
            ledger: ledger
        )

        XCTAssertEqual(report.cardsCleared, 1)
        XCTAssertNil(card.tokenisation)
        XCTAssertEqual(card.status, .untested, "a purged card must not keep a verdict")
    }

    /// A tokenisation can no longer set a result, so a purge has no result of
    /// its own to undo — it takes the record and leaves the PPSR answer alone.
    @MainActor
    func testPurgeNeverTouchesAResultPPSRGave() {
        let store = makeStore()
        let ledger = makeLedger()
        let card = makeCard(status: .dead)

        TokenisationHistoryPurge.purge(
            cards: [card],
            removedCards: [],
            recordStore: store,
            ledger: ledger
        )

        XCTAssertNil(card.tokenisation)
        XCTAssertEqual(card.status, .dead, "the purge rewrote a result it does not own")
    }

    @MainActor
    func testPurgeLeavesAPPSRVerdictAlone() {
        let store = makeStore()
        let ledger = makeLedger()
        // Tokenised once, then run through PPSR and found working. The PPSR
        // verdict was never in question and must not be thrown away with the
        // stored-card record.
        let card = makeCard(status: .working)

        TokenisationHistoryPurge.purge(
            cards: [card],
            removedCards: [],
            recordStore: store,
            ledger: ledger
        )

        XCTAssertNil(card.tokenisation)
        XCTAssertEqual(card.status, .working)
    }

    @MainActor
    func testPurgeIgnoresCardsThatNeverCarriedARecord() {
        let store = makeStore()
        let ledger = makeLedger()
        let untouched = TestCard(number: "4631770030000001", expiryMonth: "01", expiryYear: "31", cvv: "222")
        untouched.status = .dead

        let report = TokenisationHistoryPurge.purge(
            cards: [untouched],
            removedCards: [],
            recordStore: store,
            ledger: ledger
        )

        XCTAssertEqual(report.cardsCleared, 0)
        XCTAssertEqual(untouched.status, .dead)
        XCTAssertTrue(report.isEmpty)
        XCTAssertEqual(report.summary, "No tokenisation history to delete")
    }

    @MainActor
    func testPurgeClearsRemovedCardsToo() {
        let store = makeStore()
        let ledger = makeLedger()
        let removed = RemovedCard(card: makeCard(), reason: .userDeleted)

        let report = TokenisationHistoryPurge.purge(
            cards: [],
            removedCards: [removed],
            recordStore: store,
            ledger: ledger
        )

        XCTAssertEqual(report.removedCardsCleared, 1)
        XCTAssertNil(removed.card.tokenisation)
        XCTAssertEqual(removed.card.status, .untested)
    }

    // MARK: - The ledger refuses non-PPSR rows outright

    /// The purge's own job, made unnecessary at the source.
    ///
    /// A row that never gets written cannot need deleting later, and this is
    /// what stops a bank's answer ever reaching the store that governs imports.
    @MainActor
    func testTheLedgerRefusesATokenisationRowAtTheDoor() {
        let ledger = makeLedger()
        let written = ledger.record(
            number: "4631770080000000",
            brand: "Visa",
            formattedExpiry: "09/30",
            verdict: .declined,
            source: .tokenisation
        )

        XCTAssertNil(written, "a non-PPSR verdict must never reach the permanent history")
        XCTAssertTrue(ledger.isEmpty)
        XCTAssertFalse(ledger.hasFailed("4631770080000000"))
    }

    // MARK: - The permanent ledger

    @MainActor
    func testPurgeDropsTokenisationRowsAndKeepsPPSRRows() {
        let store = makeStore()
        let ledger = makeLedger()
        ledger.record(
            number: "4631770080000000",
            brand: "Visa",
            formattedExpiry: "09/30",
            verdict: .tokenised,
            source: .tokenisation
        )
        ledger.record(
            number: "4631770030000001",
            brand: "Visa",
            formattedExpiry: "01/31",
            verdict: .passed,
            source: .ppsr
        )
        XCTAssertEqual(ledger.count, 2)

        let report = TokenisationHistoryPurge.purge(
            cards: [],
            removedCards: [],
            recordStore: store,
            ledger: ledger
        )

        XCTAssertEqual(report.ledgerRows, 1)
        XCTAssertEqual(ledger.count, 1)
        XCTAssertNotNil(ledger.entry(for: "4631770030000001"), "a PPSR verdict was deleted")
        XCTAssertNil(ledger.entry(for: "4631770080000000"))
    }

    @MainActor
    func testPurgeLetsATokenisationDeclineBackIntoImports() {
        let store = makeStore()
        let ledger = makeLedger()
        ledger.record(
            number: "4631770030000001",
            brand: "Visa",
            formattedExpiry: "01/31",
            verdict: .declined,
            source: .tokenisation
        )
        XCTAssertTrue(ledger.hasFailed("4631770030000001"))

        TokenisationHistoryPurge.purge(
            cards: [],
            removedCards: [],
            recordStore: store,
            ledger: ledger
        )

        // The exclusion was built on a tokenisation answer, and every one of
        // those is being discarded — so the number stops being excluded too.
        XCTAssertFalse(ledger.hasFailed("4631770030000001"))
    }

    @MainActor
    func testPurgeKeepsAPPSRFailureExcluded() {
        let store = makeStore()
        let ledger = makeLedger()
        ledger.record(
            number: "4631770070000002",
            brand: "Visa",
            formattedExpiry: "01/31",
            verdict: .failed,
            source: .ppsr
        )

        TokenisationHistoryPurge.purge(
            cards: [],
            removedCards: [],
            recordStore: store,
            ledger: ledger
        )

        XCTAssertTrue(
            ledger.hasFailed("4631770070000002"),
            "a paid-for PPSR failure must still keep the card out of imports"
        )
    }

    // MARK: - The read-back

    @MainActor
    func testNothingIsFindableAnywhereAfterAPurge() {
        let store = makeStore()
        let ledger = makeLedger()
        let card = makeCard()
        let removed = RemovedCard(card: makeCard(number: "5162270010000000"), reason: .deadSweep)
        store.append(record(for: card))
        ledger.record(
            number: card.number,
            brand: "Visa",
            formattedExpiry: "09/30",
            verdict: .tokenised,
            source: .tokenisation
        )

        XCTAssertGreaterThan(
            TokenisationHistoryPurge.remaining(
                cards: [card],
                removedCards: [removed],
                recordStore: store,
                ledger: ledger
            ),
            0
        )

        let report = TokenisationHistoryPurge.purge(
            cards: [card],
            removedCards: [removed],
            recordStore: store,
            ledger: ledger
        )

        XCTAssertEqual(report.leftBehind, 0)
        XCTAssertTrue(report.didClearEverything)
        XCTAssertEqual(
            TokenisationHistoryPurge.remaining(
                cards: [card],
                removedCards: [removed],
                recordStore: store,
                ledger: ledger
            ),
            0
        )
    }

    @MainActor
    func testReportCountsEveryStoreItTouched() {
        let store = makeStore()
        let ledger = makeLedger()
        let card = makeCard()
        let removed = RemovedCard(card: makeCard(number: "5162270010000000"), reason: .deadSweep)
        store.append(record(for: card))
        store.append(record(for: card))
        ledger.record(
            number: card.number,
            brand: "Visa",
            formattedExpiry: "09/30",
            verdict: .tokenised,
            source: .tokenisation
        )

        let report = TokenisationHistoryPurge.purge(
            cards: [card],
            removedCards: [removed],
            recordStore: store,
            ledger: ledger
        )

        XCTAssertEqual(report.attemptRecords, 2)
        XCTAssertEqual(report.cardsCleared, 1)
        XCTAssertEqual(report.removedCardsCleared, 1)
        XCTAssertEqual(report.ledgerRows, 1)
        XCTAssertEqual(report.total, 5)
        XCTAssertFalse(report.isEmpty)
        XCTAssertTrue(report.summary.hasPrefix("Deleted "), report.summary)
    }

    // MARK: - Consequences

    @MainActor
    func testAPurgedCardCanNoLongerHaveMoneyTakenFromIt() {
        let store = makeStore()
        let ledger = makeLedger()
        let card = makeCard(accountCode: "YBRU6A")
        XCTAssertNotNil(
            MoneyLedger.accountCode(for: card),
            "the card should be chargeable before the purge"
        )

        TokenisationHistoryPurge.purge(
            cards: [card],
            removedCards: [],
            recordStore: store,
            ledger: ledger
        )

        // The safe direction: with no stored code there is nothing to charge
        // against, so the card has to be stored again before money can move.
        XCTAssertNil(MoneyLedger.accountCode(for: card))
    }

    // MARK: - The one-time pass

    @MainActor
    func testFirstRunFlagIsRememberedPerDevice() {
        let name = "purge-tests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else {
            return XCTFail("could not make a test defaults suite")
        }
        defer { defaults.removePersistentDomain(forName: name) }

        XCTAssertTrue(TokenisationHistoryPurge.needsFirstRun(defaults: defaults))
        TokenisationHistoryPurge.markFirstRunDone(defaults: defaults)
        XCTAssertFalse(TokenisationHistoryPurge.needsFirstRun(defaults: defaults))
    }
}
