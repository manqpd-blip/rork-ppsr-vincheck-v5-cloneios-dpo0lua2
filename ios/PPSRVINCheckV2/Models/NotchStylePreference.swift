import Foundation

/// Where the chosen notch style lives, and how the widget gets told about it.
///
/// The app and the widget extension are separate processes that share no memory,
/// so the choice travels through the App Group both targets already carry rather
/// than `UserDefaults.standard` — which, from the extension's side, is a different
/// store entirely and would always read as the default.
///
/// Compiled into both targets, so it depends on nothing but Foundation.
nonisolated enum NotchStylePreference {
    private static let key = "notch_style_v1"

    private static var defaults: UserDefaults? {
        AppGroup.defaults
    }

    /// The style to draw with right now.
    ///
    /// Falls back to `.signal` rather than throwing: a pill that cannot read the
    /// setting must still render, and the original look is the safe answer.
    static var current: NotchStyle {
        guard let raw = defaults?.string(forKey: key),
              let style = NotchStyle(rawValue: raw) else {
            return .signal
        }
        return style
    }

    static func set(_ style: NotchStyle) {
        defaults?.set(style.rawValue, forKey: key)
    }
}
