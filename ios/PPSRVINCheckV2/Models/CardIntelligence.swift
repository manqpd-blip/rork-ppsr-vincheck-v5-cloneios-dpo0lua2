import Foundation

/// One group of cards that share a BIN or a bank, and how they have performed.
///
/// The unit the front page ranks by. Kept as a plain value with the counts it was
/// built from, rather than a bare percentage, because the percentage on its own is
/// the thing that misleads: two cards, both alive, is 100% and means nothing.
nonisolated struct CardCohort: Sendable, Equatable, Identifiable {
    /// The value being grouped by — a six-digit BIN, or a bank name.
    let value: String
    /// Cards in this group that have reached a verdict.
    let settled: Int
    /// Of those, the ones that came back alive.
    let alive: Int
    /// Every card in the group, including ones never checked.
    let total: Int
    /// A brand word, when every card in the group agrees on one.
    let brand: String

    var id: String { value }

    var rate: Double {
        guard settled > 0 else { return 0 }
        return Double(alive) / Double(settled)
    }

    var percent: Int { Int((rate * 100).rounded()) }

    /// Cards in this group nobody has spent a search on yet.
    var untested: Int { max(0, total - settled) }

    /// Whether the sample is big enough to be worth acting on.
    ///
    /// Four is not statistics, but it is the line between "this is a pattern" and
    /// "this is one card". Below it the group is still shown — with its sample size
    /// said plainly — and simply is not allowed to top the ranking.
    var isTrustworthy: Bool { settled >= CardIntelligence.minimumSample }

    /// A short line saying what the rate is actually built on.
    var evidence: String {
        guard settled > 0 else {
            return total == 1 ? "1 card, never checked" : "\(total) cards, never checked"
        }
        var text = "\(alive) of \(settled) alive"
        if untested > 0 { text += " · \(untested) untested" }
        return text
    }
}

/// What the saved cards say about which ranges and banks are worth importing.
///
/// Deliberately a pure value computed from the cards, not something accumulated as
/// runs happen. Anything accumulated drifts from what is actually in the app the
/// moment a card is deleted or a list is purged, and a dashboard that disagrees
/// with the card list is worse than one that says nothing.
nonisolated struct CardIntelligence: Sendable, Equatable {
    var bins: [CardCohort] = []
    var banks: [CardCohort] = []

    /// Settled checks needed before a group is allowed to lead the ranking.
    static let minimumSample = 4

    var hasAnything: Bool { !bins.isEmpty || !banks.isEmpty }

    /// Groups worth acting on, best first.
    ///
    /// Sorted by rate, then by how much evidence is behind it — so 80% of twenty
    /// beats 80% of five, which is the order a person would rank them in.
    static func best(_ cohorts: [CardCohort], limit: Int = 3) -> [CardCohort] {
        cohorts
            .filter { $0.isTrustworthy && $0.alive > 0 }
            .sorted { first, second in
                if first.rate != second.rate { return first.rate > second.rate }
                return first.settled > second.settled
            }
            .prefix(limit)
            .map { $0 }
    }

    /// Groups actively wasting searches, worst first.
    ///
    /// The half people skip and the half that saves the money: knowing a range is
    /// dead is worth more than knowing another one is good, because it tells you
    /// what to stop importing.
    static func worst(_ cohorts: [CardCohort], limit: Int = 3) -> [CardCohort] {
        cohorts
            .filter { $0.isTrustworthy }
            .sorted { first, second in
                if first.rate != second.rate { return first.rate < second.rate }
                return first.settled > second.settled
            }
            .prefix(limit)
            .map { $0 }
    }

    /// Builds the report from already-reduced rows.
    ///
    /// Takes plain tuples rather than cards so the ranking can be tested without
    /// building observable card objects — and so the walk over what may be
    /// thousands of cards happens once, in the caller, rather than twice here.
    static func make(bins: [CardCohort], banks: [CardCohort]) -> CardIntelligence {
        CardIntelligence(
            bins: bins.filter { $0.total > 0 },
            banks: banks.filter { !$0.value.isEmpty && $0.total > 0 }
        )
    }
}

/// A running tally used while grouping cards, before it becomes a cohort.
nonisolated struct CohortTally: Sendable {
    var settled: Int = 0
    var alive: Int = 0
    var total: Int = 0
    var brands: Set<String> = []

    mutating func add(isSettled: Bool, isAlive: Bool, brand: String) {
        total += 1
        if isSettled { settled += 1 }
        if isAlive { alive += 1 }
        if !brand.isEmpty { brands.insert(brand) }
    }

    func cohort(value: String) -> CardCohort {
        CardCohort(
            value: value,
            settled: settled,
            alive: alive,
            total: total,
            brand: brands.count == 1 ? (brands.first ?? "") : ""
        )
    }
}
