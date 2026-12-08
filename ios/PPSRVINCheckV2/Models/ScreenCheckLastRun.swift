import Foundation

/// What the last one-press screen check actually did, and when.
///
/// The setup screen used to end at "now go and press it" and never mention the
/// result again. If the shortcut was assembled slightly wrong — the screenshot
/// action after the check instead of before it, say — nothing anywhere said so.
/// The press appeared to work, the pill flashed something, and the user was left
/// guessing whether the wiring was right.
///
/// Recorded into the App Group rather than the app's own storage because the check
/// runs in a different process, usually with the app closed. This is the only route
/// by which the app can find out what happened while it was not running.
nonisolated struct ScreenCheckLastRun: Codable, Hashable, Sendable {
    /// The settled stage's own word, already user-facing.
    var outcome: String
    /// The one-line explanation the pill finished on.
    var detail: String
    /// The card label, when a card was found at all. Brand and number in full.
    var cardLabel: String
    /// How far the reader had to escalate.
    var tierLabel: String
    /// When it finished.
    var finishedAt: Date
    /// True when the run ended on a real verdict rather than a non-result.
    var isVerdict: Bool

    /// Plain wording for how long ago, kept short enough for a caption.
    func agoDescription(now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(finishedAt)
        if seconds < 60 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: finishedAt, relativeTo: now)
    }
}

nonisolated enum ScreenCheckLastRunStore {
    private static let key = "screen_check_last_run_v1"

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: NotchPreferencesStore.suiteName)
    }

    static var current: ScreenCheckLastRun? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ScreenCheckLastRun.self, from: data)
    }

    static func record(_ run: ScreenCheckLastRun) {
        // Product decision: persist the full card label — no PAN masking.
        // Cleared on lock via `clear()` so App Group CHD does not outlive the cover.
        guard let data = try? JSONEncoder().encode(run) else { return }
        defaults?.set(data, forKey: key)
    }

    /// Drops the last-run record from the App Group (called when locking).
    static func clear() {
        defaults?.removeObject(forKey: key)
    }
}
