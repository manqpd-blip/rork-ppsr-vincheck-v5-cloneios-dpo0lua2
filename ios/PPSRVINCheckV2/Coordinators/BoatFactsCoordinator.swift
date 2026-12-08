import Foundation

/// Owns BoatFacts register runs still inside `AutomationViewModel`.
///
/// Extracted shell for the migration: headful vs headless report purchase,
/// live BoatFacts page watch, and proving-run isolation so a deliberate check
/// cannot rewrite card tallies. The ViewModel still owns `BoatFactsRunner`
/// and the live-page flags until callers move across.
@MainActor
@Observable
final class BoatFactsCoordinator {
    var checkEnabled: Bool = false
    var headless: Bool = false
    var liveWatchMinimised: Bool = false
    var isLivePageReady: Bool = false

    func resetWatch() {
        liveWatchMinimised = false
        isLivePageReady = false
    }
}
