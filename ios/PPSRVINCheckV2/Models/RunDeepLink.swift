import Foundation

/// The links the pill and the widget hand back to the app when tapped.
///
/// Compiled into both the app and the widget extension so the two sides cannot
/// drift apart: the extension builds the URL, the app matches on it.
///
/// The scheme is deliberately not registered as a public URL type. Taps on a widget
/// or a Live Activity are delivered straight to the owning app by the system, so
/// registering it would only advertise an entry point to everything else on the
/// device for no benefit here.
nonisolated enum RunDeepLink: Sendable {
    /// Tapped on the run pill, whether it is moving or parked.
    static let activeRun = URL(string: "ppsr://run")

    /// Tapped on the home screen widget showing the last finished run.
    static let lastRun = URL(string: "ppsr://last-run")

    /// Tapped on the standby pill listing the cards that are ready to copy.
    static let oneTapList = URL(string: "ppsr://one-tap-list")

    static func isActiveRun(_ url: URL) -> Bool {
        url.scheme == "ppsr" && url.host == "run"
    }

    static func isLastRun(_ url: URL) -> Bool {
        url.scheme == "ppsr" && url.host == "last-run"
    }

    static func isOneTapList(_ url: URL) -> Bool {
        url.scheme == "ppsr" && url.host == "one-tap-list"
    }
}
