import Foundation

/// Spendable-queue eligibility and counting — one rule for Settings, Dashboard,
/// Notch controls, ScreenCheck, and batch wave ETA copy.
nonisolated enum QueueRules {
    /// Cards the app is allowed to spend money on unattended.
    static func waiting(_ cards: [TestCard]) -> [TestCard] {
        cards.filter(\.isWaitingInQueue)
    }

    static func waitingCount(in cards: [TestCard]) -> Int {
        waiting(cards).count
    }

    /// Waves needed at a given batch cap (rounded up). Zero when nothing waits.
    static func wavesNeeded(queued: Int, cap: Int) -> Int {
        guard queued > 0, cap > 0 else { return 0 }
        return Int((Double(queued) / Double(cap)).rounded(.up))
    }
}
