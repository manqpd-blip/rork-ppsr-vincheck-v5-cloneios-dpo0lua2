import Foundation

/// How long ago a card was last tested, in whole hours.
///
/// Every list used `Text(date, style: .relative)`, which ticks seconds and
/// minutes. On a screen of cards that is noise: what matters is whether a result
/// is an hour old or a day old, and a live-counting seconds column redraws the
/// whole row for no reason. One rule here so the saved list, the working list,
/// the dashboard and the card page cannot word the same age differently.
nonisolated enum CardAge {
    /// Whole-hour age text: `<1HR`, `3HR`, `17HR`, then `2D` past a day.
    ///
    /// - Parameters:
    ///   - date: When the card was last tested.
    ///   - now: Reference point, injectable for tests.
    /// - Returns: An uppercase, monospace-friendly age with no seconds or minutes.
    static func text(since date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)

        // A clock skew or a result logged a moment in the future should read as
        // brand new rather than as a negative age.
        guard seconds > 0 else { return "<1HR" }

        let hours = Int(seconds / 3600)
        if hours < 1 { return "<1HR" }
        if hours < 24 { return "\(hours)HR" }

        let days = hours / 24
        if days < 365 { return "\(days)D" }
        return "\(days / 365)Y"
    }
}
