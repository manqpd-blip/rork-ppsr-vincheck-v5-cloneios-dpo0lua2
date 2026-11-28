import AppIntents
import Foundation

/// The cancel channel between the pill's stop button and the running check.
///
/// Compiled into both the app and the widget extension, so — like the activity
/// attributes — it depends on nothing but Foundation and App Intents.
///
/// The two processes cannot share memory, so the signal travels through the App
/// Group both targets already carry. A timestamp rather than a flag: a stale
/// "stop" left behind by a previous check must not silently kill the next one, so
/// the coordinator only honours a request newer than the run it is executing.
nonisolated enum ScreenCheckStopSignal {
    private static let key = "screen_check_stop_requested_at"

    private static var defaults: UserDefaults? {
        AppGroup.defaults
    }

    /// Records that the user pressed stop.
    static func request() {
        defaults?.set(Date().timeIntervalSince1970, forKey: key)
    }

    /// Clears any previous request. Called as each run starts.
    static func clear() {
        defaults?.removeObject(forKey: key)
    }

    /// True when a stop was asked for after the given run began.
    static func isRequested(after start: Date) -> Bool {
        guard let stamp = defaults?.double(forKey: key), stamp > 0 else { return false }
        return stamp >= start.timeIntervalSince1970
    }
}

/// The stop button on the pill.
///
/// A `LiveActivityIntent` runs in the app's process rather than the widget's, which
/// is what lets a button on the Lock Screen reach the check that is actually
/// running. It writes the signal and returns immediately — the coordinator does
/// the unwinding, because only it knows what has been paid for and what has not.
nonisolated struct StopScreenCheckIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop screen check"
    static let description = IntentDescription("Cancels the screen check that is currently running.")

    /// Kept out of the Shortcuts action list: this exists for the pill's button,
    /// and offering it as a standalone action would only invite confusion.
    static let isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        ScreenCheckStopSignal.request()
        return .result()
    }
}
