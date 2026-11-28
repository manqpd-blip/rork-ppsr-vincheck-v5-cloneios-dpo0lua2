import UIKit
import os

/// Keeps a batch run alive as the app moves between foreground and background.
///
/// Previously nothing coordinated this at all: if the screen slept or the user
/// switched away mid-run, the system suspended the app and every WebView froze.
/// The checks did not fail, they stopped dead — and on return all of them were
/// instantly past their time limit and requeued at once, so a long run left alone
/// destroyed itself and every paid search in flight was wasted.
@MainActor
final class BackgroundActivityService {
    static let shared = BackgroundActivityService()

    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PPSRVINCheckV2",
        category: "background"
    )

    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    /// Work to perform when the system grants a periodic background wake.
    ///
    /// The registered `BGAppRefreshTask` used to complete immediately without doing
    /// anything, so every wake the system granted was thrown away.
    var onPeriodicRefresh: (() async -> Void)?

    /// Called when the app is heading to the background while a run is active, and
    /// again when the grace period is about to expire, so the run can stop at a
    /// safe point rather than having every in-flight check time out together.
    var onGracePeriodExpiring: (() -> Void)?

    private init() {}

    /// Prevents the screen from sleeping during a run.
    ///
    /// Screen sleep is the most common way a run gets suspended, and the app never
    /// asked to stay awake.
    func setKeepScreenAwake(_ enabled: Bool) {
        guard UIApplication.shared.isIdleTimerDisabled != enabled else { return }
        UIApplication.shared.isIdleTimerDisabled = enabled
        logger.debug("Idle timer disabled: \(enabled, privacy: .public)")
    }

    /// Requests the system's extra execution time on the way to the background.
    ///
    /// Without this the app is suspended almost immediately on backgrounding. The
    /// grace period is short and not guaranteed, so it is used to wind down
    /// cleanly rather than to keep testing indefinitely.
    func beginGracePeriod(reason: String) {
        guard backgroundTaskID == .invalid else { return }

        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: reason) {
            // May arrive on a non-main thread, so hop before touching state.
            Task { @MainActor in
                BackgroundActivityService.shared.handleGracePeriodExpiry()
            }
        }

        if backgroundTaskID == .invalid {
            logger.warning("System refused a background task assertion")
        } else {
            logger.debug("Background grace period started: \(reason, privacy: .public)")
        }
    }

    func endGracePeriod() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
        logger.debug("Background grace period ended")
    }

    /// Remaining background execution time, or `nil` when unlimited/unknown.
    var remainingBackgroundTime: TimeInterval? {
        let remaining = UIApplication.shared.backgroundTimeRemaining
        guard remaining.isFinite, remaining < 60 * 60 else { return nil }
        return remaining
    }

    private func handleGracePeriodExpiry() {
        logger.notice("Background grace period expiring — winding the run down")
        onGracePeriodExpiring?()
        endGracePeriod()
    }
}
