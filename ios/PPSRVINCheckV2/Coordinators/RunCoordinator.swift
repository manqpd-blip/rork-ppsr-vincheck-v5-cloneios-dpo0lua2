import Foundation

/// Owns run lifecycle that still lives inside `AutomationViewModel` today.
///
/// Extracted shell for the migration: queue start/stop, wave continuation,
/// interrupted-run recovery, and Live Activity / standby pill updates that
/// follow an active check. The ViewModel still holds the live engine and
/// card array until callers move across.
@MainActor
@Observable
final class RunCoordinator {
    /// True while a PPSR / tokenise / PayWay / BoatFacts run is in flight.
    var isRunning: Bool = false

    /// Human-readable reason the last run stopped, if any.
    var lastStopReason: String?

    func noteStarted() {
        isRunning = true
        lastStopReason = nil
    }

    func noteStopped(reason: String? = nil) {
        isRunning = false
        lastStopReason = reason
    }
}
