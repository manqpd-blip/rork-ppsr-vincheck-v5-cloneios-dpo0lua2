import Foundation
import Testing
@testable import PPSRVINCheckV2

/// Covers the end-to-end deletion of tokenisation history.
///
/// The point of these is the "end to end" part: a stored-card verdict lives in
/// four separate places, and a purge that clears three of them leaves the app
/// looking clean while a card still carries a code with no history behind it.
/// Every test here checks the read-back, not the intention.
///
/// E10: migrated from XCTest to Swift Testing with a fresh temp directory per test.
@MainActor
struct TokenisationPurgeTests {
    // MARK: - Fixtures

    private func withTempDirectory(
        _ body: (URL) throws -> Void
    ) throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("purge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        try body(temporaryDirectory)
    }

    private func makeStore(in temporaryDirectory: URL) -> TokenisationRecordStore {
        TokenisationRecordStore(
            fileURL: temporaryDirectory.appendingPathComponent("tokenisation_records_test.json")
        )
    }

    private func makeLedger(in temporaryDirectory: URL) -> CardLedger {
        CardLedger(
            fileURL: temporaryDirectory.appendingPathComponent("card_ledger_test.json"),
            adoptionKey: "card_ledger_adopted_test_\(UUID().uuidString)"
        )
    }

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

    @Test func purgeEmptiesTheAttemptLog() throws {
        try withTempDirectory { temporaryDirectory in
            let store = makeStore(in: temporaryDirectory)
            let ledger = makeLedger(in: temporaryDirectory)
            let card = makeCard()
            store.append(record(for: card))
            store.append(record(for: card))
            #expect(store.load().count == 2)

            let report = TokenisationHistoryPurge.purge(
                cards: [card],
                removedCards: [],
                recordStore: store,
                ledger: ledger
            )

            #expect(report.attemptRecords == 2)
            #expect(store.load().isEmpty, "records survived the purge")
        }
    }

    @Test func purgeSurvivesARelaunchOfTheStore() throws {
        try withTempDirectory { temporaryDirectory in
            let url = temporaryDirectory.appendingPathComponent("relaunch.json")
            let first = TokenisationRecordStore(fileURL: url)
            let card = makeCard()
            first.append(record(for: card))
            first.removeAll()

            // A brand new reader on the same file: the deletion has to be on disk,
            // not just in whatever the first instance was holding.
            let second = TokenisationRecordStore(fileURL: url)
            #expect(second.load().isEmpty)
        }
    }

    // MARK: - Cards

    @Test func purgeStripsTheRecordAndLeavesTheResultAlone() throws {
        try withTempDirectory { temporaryDirectory in
            let store = makeStore(in: temporaryDirectory)
            let ledger = makeLedger(in: temporaryDirectory)
            let card = makeCard(status: .untested)

            let report = TokenisationHistoryPurge.purge(
                cards: [card],
                removedCards: [],
                recordStore: store,
                ledger: ledger
            )

            #expect(report.cardsCleared == 1)
            #expect(card.tokenisation == nil)
            #expect(card.status == .untested, "a purged card must not keep a verdict")
        }
    }

    /// A tokenisation can no longer set a result, so a purge has no result of
    /// its own to undo — it takes the record and leaves the PPSR answer alone.
    @Test func purgeNeverTouchesAResultPPSRGave() throws {
        try withTempDirectory { temporaryDirectory in
            let store = makeStore(in: temporaryDirectory)
            let ledger = makeLedger(in: temporaryDirectory)
            let card = makeCard(status: .dead)

            TokenisationHistoryPurge.purge(
                cards: [card],
                removedCards: [],
                recordStore: store,
                ledger: ledger
            )

            #expect(card.tokenisation == nil)
            #expect(card.status == .dead, "the purge rewrote a result it does not own")
        }
    }

    @Test func purgeLeavesAPPSRVerdictAlone() throws {
        try withTempDirectory { temporaryDirectory in
            let store = makeStore(in: temporaryDirectory)
            let ledger = makeLedger(in: temporaryDirectory)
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

            #expect(card.tokenisation == nil)
            #expect(card.status == .working)
        }
    }

    @Test func purgeIgnoresCardsThatNeverCarriedARecord() throws {
        try withTempDirectory { temporaryDirectory in
            let store = makeStore(in: temporaryDirectory)
            let ledger = makeLedger(in: temporaryDirectory)
            let untouched = TestCard(
                number: "4631770030000001",
                expiryMonth: "01",
                expiryYear: "31",
                cvv: "222"
            )
            untouched.status = .dead

            let report = TokenisationHistoryPurge.purge(
                cards: [untouched],
                removedCards: [],
                recordStore: store,
                ledger: ledger
            )

            #expect(report.cardsCleared == 0)
            #expect(untouched.status == .dead)
            #expect(report.isEmpty)
            #expect(report.summary == "No tokenisation history to delete")
        }
    }

    @Test func purgeClearsRemovedCardsToo() throws {
        try withTempDirectory { temporaryDirectory in
            let store = makeStore(in: temporaryDirectory)
            let ledger = makeLedger(in: temporaryDirectory)
            let removed = RemovedCard(card: makeCard(), reason: .userDeleted)

            let report = TokenisationHistoryPurge.purge(
                cards: [],
                removedCards: [removed],
                recordStore: store,
                ledger: ledger
            )

            #expect(report.removedCardsCleared == 1)
            #expect(removed.card.tokenisation == nil)
            #expect(removed.card.status == .untested)
        }
    }

    // MARK: - The ledger refuses non-PPSR rows outright

    /// The purge's own job, made unnecessary at the source.
    ///
    /// A row that never gets written cannot need deleting later, and this is
    /// what stops a bank's answer ever reaching the store that governs imports.
    @Test func theLedgerRefusesATokenisationRowAtTheDoor() throws {
        try withTempDirectory { temporaryDirectory in
            let ledger = makeLedger(in: temporaryDirectory)
            let written = ledger.record(
                number: "4631770080000000",
                brand: "Visa",
                formattedExpiry: "09/30",
                verdict: .declined,
                source: .tokenisation
            )

            #expect(written == nil, "a non-PPSR verdict must never reach the permanent history")
            #expect(ledger.isEmpty)
            #expect(!ledger.hasFailed("4631770080000000"))
        }
    }

    // MARK: - The permanent ledger

    @Test func purgeDropsTokenisationRowsAndKeepsPPSRRows() throws {
        try withTempDirectory { temporaryDirectory in
            let store = makeStore(in: temporaryDirectory)
            let ledger = makeLedger(in: temporaryDirectory)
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
            #expect(ledger.count == 2)

            let report = TokenisationHistoryPurge.purge(
                cards: [],
                removedCards: [],
                recordStore: store,
                ledger: ledger
            )

            #expect(report.ledgerRows == 1)
            #expect(ledger.count == 1)
            #expect(ledger.entry(for: "4631770030000001") != nil, "a PPSR verdict was deleted")
            #expect(ledger.entry(for: "4631770080000000") == nil)
        }
    }

    @Test func purgeLetsATokenisationDeclineBackIntoImports() throws {
        try withTempDirectory { temporaryDirectory in
            let store = makeStore(in: temporaryDirectory)
            let ledger = makeLedger(in: temporaryDirectory)
            ledger.record(
                number: "4631770030000001",
                brand: "Visa",
                formattedExpiry: "01/31",
                verdict: .declined,
                source: .tokenisation
            )
            #expect(ledger.hasFailed("4631770030000001"))

            TokenisationHistoryPurge.purge(
                cards: [],
                removedCards: [],
                recordStore: store,
                ledger: ledger
            )

            // The exclusion was built on a tokenisation answer, and every one of
            // those is being discarded — so the number stops being excluded too.
            #expect(!ledger.hasFailed("4631770030000001"))
        }
    }

    @Test func purgeKeepsAPPSRFailureExcluded() throws {
        try withTempDirectory { temporaryDirectory in
            let store = makeStore(in: temporaryDirectory)
            let ledger = makeLedger(in: temporaryDirectory)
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

            #expect(
                ledger.hasFailed("4631770070000002"),
                "a paid-for PPSR failure must still keep the card out of imports"
            )
        }
    }

    // MARK: - The read-back

    @Test func nothingIsFindableAnywhereAfterAPurge() throws {
        try withTempDirectory { temporaryDirectory in
            let store = makeStore(in: temporaryDirectory)
            let ledger = makeLedger(in: temporaryDirectory)
            let card = makeCard()
            let removed = RemovedCard(
                card: makeCard(number: "5162270010000000"),
                reason: .deadSweep
            )
            store.append(record(for: card))
            ledger.record(
                number: card.number,
                brand: "Visa",
                formattedExpiry: "09/30",
                verdict: .tokenised,
                source: .tokenisation
            )

            #expect(
                TokenisationHistoryPurge.remaining(
                    cards: [card],
                    removedCards: [removed],
                    recordStore: store,
                    ledger: ledger
                ) > 0
            )

            let report = TokenisationHistoryPurge.purge(
                cards: [card],
                removedCards: [removed],
                recordStore: store,
                ledger: ledger
            )

            #expect(report.leftBehind == 0)
            #expect(report.didClearEverything)
            #expect(
                TokenisationHistoryPurge.remaining(
                    cards: [card],
                    removedCards: [removed],
                    recordStore: store,
                    ledger: ledger
                ) == 0
            )
        }
    }

    @Test func reportCountsEveryStoreItTouched() throws {
        try withTempDirectory { temporaryDirectory in
            let store = makeStore(in: temporaryDirectory)
            let ledger = makeLedger(in: temporaryDirectory)
            let card = makeCard()
            let removed = RemovedCard(
                card: makeCard(number: "5162270010000000"),
                reason: .deadSweep
            )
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

            #expect(report.attemptRecords == 2)
            #expect(report.cardsCleared == 1)
            #expect(report.removedCardsCleared == 1)
            #expect(report.ledgerRows == 1)
            #expect(report.total == 5)
            #expect(!report.isEmpty)
            #expect(report.summary.hasPrefix("Deleted "), "summary was \(report.summary)")
        }
    }

    // MARK: - Consequences

    @Test func aPurgedCardCanNoLongerHaveMoneyTakenFromIt() throws {
        try withTempDirectory { temporaryDirectory in
            let store = makeStore(in: temporaryDirectory)
            let ledger = makeLedger(in: temporaryDirectory)
            let card = makeCard(accountCode: "YBRU6A")
            #expect(
                MoneyLedger.accountCode(for: card) != nil,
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
            #expect(MoneyLedger.accountCode(for: card) == nil)
        }
    }

    // MARK: - The one-time pass

    @Test func firstRunFlagIsRememberedPerDevice() throws {
        let name = "purge-tests-\(UUID().uuidString)"
        let defaults = try #require(
            UserDefaults(suiteName: name),
            "could not make a test defaults suite"
        )
        defer { defaults.removePersistentDomain(forName: name) }

        #expect(TokenisationHistoryPurge.needsFirstRun(defaults: defaults))
        TokenisationHistoryPurge.markFirstRunDone(defaults: defaults)
        #expect(!TokenisationHistoryPurge.needsFirstRun(defaults: defaults))
    }
}
