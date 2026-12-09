import Foundation

/// When a card is *certain* dead — failed by enough independent systems that
/// it may be sealed, purged, and blocked from every future import forever.
///
/// Four systems vote. A card needs at least three fail votes before it is
/// treated as certain. Until then a single PPSR or BoatFacts fail keeps the
/// card Dead in the library for more opinions, but does not permanently
/// exclude the number from imports or auto-remove it.
nonisolated enum DeathCertaintyPolicy {
    /// PPSR, PayWay, BoatFacts, Tokenise.
    static let systemsCount = 4
    /// Fail votes required before certain-dead / never-see-again.
    static let requiredFailVotes = 3

    /// One snapshot of how the four systems have answered so far.
    struct Snapshot: Sendable, Equatable {
        var ppsrFailed: Bool
        var boatFactsFailed: Bool
        var payWayFailed: Bool
        var tokeniseFailed: Bool

        var failVotes: Int {
            [ppsrFailed, boatFactsFailed, payWayFailed, tokeniseFailed]
                .filter(\.self)
                .count
        }

        var isCertainDead: Bool { failVotes >= DeathCertaintyPolicy.requiredFailVotes }

        var summary: String {
            var parts: [String] = []
            if ppsrFailed { parts.append("PPSR") }
            if boatFactsFailed { parts.append("BoatFacts") }
            if payWayFailed { parts.append("PayWay") }
            if tokeniseFailed { parts.append("Tokenise") }
            return "\(failVotes)/\(DeathCertaintyPolicy.systemsCount) failed"
                + (parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))")
        }

        /// Preferred ledger source when sealing — a paid register when available.
        var primaryFailSource: CardLedgerSource {
            if ppsrFailed { return .ppsr }
            if boatFactsFailed { return .boatFacts }
            return .ppsr
        }
    }

    static func snapshot(for card: TestCard) -> Snapshot {
        Snapshot(
            ppsrFailed: card.hasConclusivePPSRFail,
            boatFactsFailed: card.hasBoatFactsDecline,
            payWayFailed: card.hasPayWayDecline,
            tokeniseFailed: card.hasTokeniseDecline
        )
    }

    static func isCertainDead(_ card: TestCard) -> Bool {
        snapshot(for: card).isCertainDead
    }
}
