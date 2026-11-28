import Foundation

/// What the one-time tidy-up did, counted rather than assumed.
nonisolated struct CardResultMigrationReport: Sendable, Equatable {
    /// Cards filed as Tokenised, now Untested with a stored badge.
    var storedCards: Int = 0
    /// Cards marked Dead only because a bank declined them.
    var declinedCards: Int = 0
    /// Cards left exactly as they were, because PPSR had actually judged them.
    var leftAlone: Int = 0

    var total: Int { storedCards + declinedCards }

    var isEmpty: Bool { total == 0 }

    /// One line for the log and for the banner.
    var summary: String {
        guard !isEmpty else { return "No cards needed moving — every result already came from PPSR" }
        var parts: [String] = []
        if storedCards > 0 {
            parts.append("\(storedCards) filed as Tokenised")
        }
        if declinedCards > 0 {
            parts.append("\(declinedCards) marked dead only by a decline")
        }
        return "Moved \(parts.joined(separator: " and ")) back to Untested, keeping the outcome as a badge"
    }
}

/// Moves existing cards onto the rule that only PPSR decides a result.
///
/// Every card in the library was filed under the old arrangement, in which a
/// tokenisation could set a card's status outright and a bank decline could
/// mark it dead. Those cards are now carrying results that the app no longer
/// allows anything but PPSR to give them, and they cannot correct themselves:
/// a card marked dead looks identical whether a paid PPSR report refused it or
/// a bank shrugged at a zero-dollar request.
///
/// The distinction is recoverable, though, and this is where it is recovered.
/// A PPSR check always leaves a `CardTestResult` behind; a tokenisation leaves
/// a `TokenisationRecord` and a payment leaves a `WayPaymentRecord`. So a card
/// carrying a result but no PPSR attempt has never been through PPSR at all,
/// whatever its status says — and the record it *does* carry names what set it.
///
/// Deliberately conservative in three directions:
///
/// - A card with any conclusive PPSR attempt keeps its result untouched, even
///   when a tokenise later overwrote it. The attempt is the better evidence.
/// - A card whose result nothing can account for is left alone. A hand
///   correction leaves no record of its own, and guessing at one would be the
///   same overreach this pass exists to undo.
/// - A card is only ever moved *back* to Untested, never to Working or Dead.
///   Inventing a result would repeat the exact fault being undone.
@MainActor
enum CardResultMigration {
    /// Where the one-time pass records that it has run.
    static let completionKey = "card_result_ppsr_only_v1"

    static func needsFirstRun(defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: completionKey)
    }

    static func markFirstRunDone(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completionKey)
    }

    /// Moves every card that needs moving. Mutates in place; the caller saves.
    ///
    /// - Parameter payments: the $Pay history, so a card marked Working by a
    ///   payment can be told from one marked Working by a report. Read here
    ///   rather than from the card, because the payment badge is new and no
    ///   existing card carries one yet — which is precisely the cards this
    ///   pass has to account for. Passed as `nil` to read the real store — a
    ///   default expression cannot, because it is evaluated off the main actor.
    @discardableResult
    static func migrate(
        cards: [TestCard],
        removedCards: [RemovedCard] = [],
        payments: [WayPaymentRecord]? = nil
    ) -> CardResultMigrationReport {
        let history = payments ?? WayPaymentRecordStore.shared.load()

        // Indexed both ways: a payment names the card it was made with by id,
        // and a card re-imported since then has a new id but the same number.
        var paidByCardID: [String: WayPaymentRecord] = [:]
        var paidByNumber: [String: WayPaymentRecord] = [:]
        for payment in history {
            if paidByCardID[payment.cardID] == nil { paidByCardID[payment.cardID] = payment }
            let digits = CardDigits.plain(payment.number)
            if !digits.isEmpty, paidByNumber[digits] == nil { paidByNumber[digits] = payment }
        }

        var report = CardResultMigrationReport()
        for card in cards + removedCards.map(\.card) {
            let payment = paidByCardID[card.id] ?? paidByNumber[CardDigits.plain(card.number)]
            switch verdict(for: card, payment: payment) {
            case .leaveAlone:
                if card.status == .working || card.status == .dead { report.leftAlone += 1 }
            case .wasStored:
                card.status = .untested
                // The outcome survives as a badge, which is the point — the
                // card is not losing what happened, only losing the claim that
                // what happened was a PPSR result.
                if card.paymentBadge == nil, let payment {
                    card.applyPayment(payment)
                }
                report.storedCards += 1
            case .wasDeclined:
                card.status = .untested
                if card.paymentBadge == nil, let payment {
                    card.applyPayment(payment)
                }
                report.declinedCards += 1
            }
        }
        return report
    }

    /// What should happen to one card.
    private enum Verdict {
        case leaveAlone
        /// Given a result by something that is no longer allowed to give one.
        case wasStored
        /// Marked dead by a bank rather than by a report.
        case wasDeclined
    }

    private static func verdict(for card: TestCard, payment: WayPaymentRecord?) -> Verdict {
        // Only Working and Dead are results. Everything else is already where
        // it belongs — and `.testing` is a stranded spinner, which the launch
        // sweep owns rather than this pass.
        guard card.status == .working || card.status == .dead else { return .leaveAlone }

        // A card that has actually been through PPSR keeps its answer. This is
        // the whole safety of the pass: a real report always leaves an attempt
        // behind, so its presence is proof the status was earned.
        if card.testResults.contains(where: \.isConclusive) { return .leaveAlone }

        // No PPSR attempt, so something else set this. Whatever it was has to
        // be nameable, or the card is left alone: a hand correction leaves no
        // record, and moving a card on a guess is this pass's own worst fault.
        let declined = card.tokenisation?.outcome == .declined || payment?.outcome == .declined
        if declined { return .wasDeclined }
        if card.tokenisation != nil || payment != nil { return .wasStored }
        return .leaveAlone
    }

    /// Cards the old build filed as Tokenised, found by their stored status
    /// string rather than by the enum — which no longer has the case.
    ///
    /// Read straight out of the saved rows before they are decoded, because
    /// `CardStatus(rawValue: "Tokenised")` is now nil and a card that decodes
    /// as nothing would silently keep whatever the initialiser gave it.
    static func isRetiredStoredStatus(_ raw: String) -> Bool {
        raw == "Tokenised"
    }
}
