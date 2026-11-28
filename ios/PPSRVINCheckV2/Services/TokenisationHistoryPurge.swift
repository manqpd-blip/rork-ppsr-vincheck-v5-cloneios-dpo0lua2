import Foundation

/// What a purge actually removed, counted rather than assumed.
///
/// Every number in here is measured twice: once as the purge takes each store
/// apart, and once by reading all four stores back afterwards. `leftBehind` is
/// that second reading, and it is the only field worth trusting — a purge that
/// believes it cleared everything while a file still holds records is precisely
/// the failure this report exists to catch.
nonisolated struct TokenisationPurgeReport: Sendable, Equatable {
    /// Rows dropped from the attempt log.
    var attemptRecords: Int = 0
    /// Cards that were carrying a stored-card record.
    var cardsCleared: Int = 0
    /// Removed cards that were carrying one.
    var removedCardsCleared: Int = 0
    /// Permanent-history rows whose verdict came from a tokenisation.
    var ledgerRows: Int = 0
    /// Anything still findable after the purge. Zero, or the purge failed.
    var leftBehind: Int = 0

    var total: Int { attemptRecords + cardsCleared + removedCardsCleared + ledgerRows }

    var isEmpty: Bool { total == 0 }

    /// True only when a read-back found nothing anywhere.
    var didClearEverything: Bool { leftBehind == 0 }

    /// One line for the log and the Settings row.
    var summary: String {
        guard !isEmpty else { return "No tokenisation history to delete" }
        var parts: [String] = []
        if attemptRecords > 0 { parts.append("\(attemptRecords) attempt\(attemptRecords == 1 ? "" : "s")") }
        if cardsCleared > 0 { parts.append("\(cardsCleared) card\(cardsCleared == 1 ? "" : "s")") }
        if removedCardsCleared > 0 { parts.append("\(removedCardsCleared) removed") }
        if ledgerRows > 0 { parts.append("\(ledgerRows) history row\(ledgerRows == 1 ? "" : "s")") }
        let cleared = parts.joined(separator: ", ")
        guard didClearEverything else {
            return "Deleted \(cleared) — \(leftBehind) could not be removed"
        }
        return "Deleted \(cleared)"
    }
}

/// Deletes every trace of tokenisation history, end to end.
///
/// Written as one pass over every store rather than a tidy-up in each of them,
/// because the whole value is in the "end to end" part: a stored-card verdict
/// is kept in four separate places, and clearing three of them would leave the
/// app looking clean while a card still carried an account code that no longer
/// has any history behind it.
///
/// The four places:
///
/// 1. The attempt log — every tokenisation ever recorded.
/// 2. The card itself — the record fastened to it, and the Tokenised status.
/// 3. Removed cards — the same, on cards already out of the library.
/// 4. The permanent ledger — rows whose standing verdict came from tokenisation.
///
/// Cards go back to Untested rather than to Dead or Working: with the record
/// gone there is no evidence either way, and inventing one would repeat the
/// exact fault this purge is here to undo.
@MainActor
enum TokenisationHistoryPurge {
    /// Where the one-time pass records that it has run.
    static let completionKey = "tokenisation_history_purged_v1"

    /// Wipes the lot and reports what went.
    ///
    /// - Parameters:
    ///   - cards: The live library. Mutated in place; the caller saves.
    ///   - removedCards: The removed list. Mutated in place; the caller saves.
    @discardableResult
    static func purge(
        cards: [TestCard],
        removedCards: [RemovedCard],
        recordStore: TokenisationRecordStore = .shared,
        ledger: CardLedger = .shared
    ) -> TokenisationPurgeReport {
        var report = TokenisationPurgeReport()

        report.attemptRecords = recordStore.load().count
        recordStore.removeAll()

        report.cardsCleared = clear(cards)
        report.removedCardsCleared = clear(removedCards.map(\.card))
        report.ledgerRows = ledger.forgetTokenisationHistory()

        // Read everything back rather than trusting the counts above. The
        // stores are separate files and a failed write is silent.
        report.leftBehind = remaining(
            cards: cards,
            removedCards: removedCards,
            recordStore: recordStore,
            ledger: ledger
        )
        return report
    }

    /// Strips the stored-card record from a set of cards.
    ///
    /// Nothing here touches `status` any more, and it no longer needs to: a
    /// tokenisation cannot set a card's result, so there is no tokenise-shaped
    /// verdict left on a card for a purge to undo. Only the record goes.
    @discardableResult
    private static func clear(_ cards: [TestCard]) -> Int {
        var count = 0
        for card in cards where card.tokenisation != nil {
            card.tokenisation = nil
            count += 1
        }
        return count
    }

    /// How much tokenisation history is still findable anywhere.
    static func remaining(
        cards: [TestCard],
        removedCards: [RemovedCard],
        recordStore: TokenisationRecordStore = .shared,
        ledger: CardLedger = .shared
    ) -> Int {
        let stored = recordStore.load().count
        let onCards = cards.filter { $0.tokenisation != nil }.count
        let onRemoved = removedCards.filter { $0.card.tokenisation != nil }.count
        return stored + onCards + onRemoved + ledger.tokenisationRowCount
    }

    /// True when the one-time pass has not run on this device yet.
    static func needsFirstRun(defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: completionKey)
    }

    static func markFirstRunDone(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completionKey)
    }
}
