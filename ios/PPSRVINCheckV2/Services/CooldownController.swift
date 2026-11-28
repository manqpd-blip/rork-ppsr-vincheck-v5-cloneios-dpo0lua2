import Foundation

/// The one place the app knows a run should pause before the next paid check.
///
/// Written by the engine when a page classification or a connection loss calls
/// for it, read by the run loop before launching anything new and by the
/// connection diagnostics when they report. A singleton rather than engine
/// state because diagnostics runs outside any engine, and two engines (the run
/// and a one-press check) must share one pacing clock.
@MainActor
final class CooldownController {
    static let shared = CooldownController()

    /// When the cooldown expires.
    private(set) var activeUntil: Date = .distantPast
    /// Human-readable cause, for the pill and the diagnostics row.
    private(set) var reason: String?

    private init() {}

    var remaining: TimeInterval {
        max(0, activeUntil.timeIntervalSinceNow)
    }

    var isActive: Bool { remaining > 0 }

    /// Starts (or extends) a cooldown.
    ///
    /// Only a cooldown that actually moves the clock forward may rename it:
    /// a 2s connection backoff must not relabel a 300s maintenance hold.
    func note(duration: TimeInterval, reason: String?) {
        let next = Date().addingTimeInterval(duration)
        if next > activeUntil {
            activeUntil = next
            self.reason = reason
        }
    }

    /// Clears the cooldown early — e.g. after a successful health check.
    func clear() {
        activeUntil = .distantPast
        reason = nil
    }
}
