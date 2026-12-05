import Foundation

/// Card library mutations that used to live only inside AutomationViewModel.
/// The ViewModel still owns the live `cards` array during migration; this type
/// holds shared policy helpers so delete/dedupe/queue counting stay consistent.
@MainActor
enum LibraryCoordinator {
    static func waitingCount(in cards: [TestCard]) -> Int {
        QueueRules.waitingCount(in: cards)
    }

    static func waveETA(queued: Int, cap: Int) -> (queued: Int, waves: Int) {
        (queued, QueueRules.wavesNeeded(queued: queued, cap: cap))
    }
}
