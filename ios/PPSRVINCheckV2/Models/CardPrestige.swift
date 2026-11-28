import Foundation

/// What a card has earned on top of its result.
///
/// Diamond and fire are prestige, never a verdict. A card can be diamond-plated
/// and still fail a later check; the plating comes off the moment the record is
/// no longer perfect. The record counts PPSR, BoatFacts and PayWay together —
/// and the optimal card is proven on both, so a tier also needs at least one
/// report-register pass (PPSR or BoatFacts) and at least one paid PayWay on
/// its own.
nonisolated enum CardPrestige: Equatable, Sendable {
    case none
    /// Perfect record of at least 3 conclusive answers across both systems, and $100+ paid in total.
    case diamond
    /// Perfect record of at least 5 conclusive answers across both systems, and $200+ paid in total.
    case onFire

    /// The line under a row that says what earned this.
    var explanation: String? {
        switch self {
        case .none: nil
        case .diamond:
            "Diamond — proven on both: checks, BoatFacts and PayWay perfect together, 3+ answers and $100+ paid"
        case .onFire:
            "On fire — proven on both, 5+ perfect answers across checks, BoatFacts and payments, $200+ paid"
        }
    }
}

extension TestCard {
    /// The prestige this card currently qualifies for.
    ///
    /// Fire takes precedence over diamond. Both demand a perfect record on the
    /// combined tally — any conclusive fail drops the card back to none, even
    /// with a large paid badge — and both demand the card be proven on each
    /// system: a card that only ever pays, or only ever checks, earns nothing.
    /// Paid dollars add up across every payment and every $15 report the card
    /// has completed.
    var prestige: CardPrestige {
        let paidDollars = payWayPaidDollarsTotal + boatFactsPaidDollarsTotal
        let perfect = hasPerfectCombinedRecord && isProvenOnBothSystems
        if perfect && combinedConclusiveCount >= 5 && paidDollars >= 200 {
            return .onFire
        }
        if perfect && combinedConclusiveCount >= 3 && paidDollars >= 100 {
            return .diamond
        }
        return .none
    }
}

/// Remembers which cards have already played their first ignition, so a list
/// that scrolls fire-cards back on screen does not keep bursting.
enum CardFireRevealStore {
    private static let key = "cardFireRevealIDs"

    static func hasPlayed(id: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(id)
    }

    static func markPlayed(id: String) {
        var ids = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !ids.contains(id) else { return }
        ids.append(id)
        if ids.count > 500 {
            ids.removeFirst(ids.count - 500)
        }
        UserDefaults.standard.set(ids, forKey: key)
    }
}
