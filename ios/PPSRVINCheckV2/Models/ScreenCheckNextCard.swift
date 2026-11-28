import AppIntents
import Foundation

/// The Continue button behind the result pill, and the Lock Screen control.
///
/// Compiled into both the app and the widget extension, because the widget has to
/// draw the button and only the app can run the check. A `LiveActivityIntent` is
/// performed in the *app's* process — launched in the background if it is not
/// already there — which is what makes a button on a Lock Screen able to start a
/// real run without bringing the app forward.
///
/// The one compile-time branch in this project, and it earns it: `ScreenCheckCoordinator`
/// owns a web session and the whole automation engine, none of which exists on the
/// extension side. Rather than smuggle the work through shared storage and hope the
/// app happens to be awake to notice, the type is shared and the call is not.
nonisolated struct CheckNextCardIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Check the next card"

    static let description = IntentDescription(
        """
        Runs a PPSR check on the next untested card in the queue and reports it on \
        the Dynamic Island. Does not open the app.
        """,
        categoryName: "Checks",
        searchKeywords: ["next", "card", "check", "queue", "continue"]
    )

    /// Offered in Shortcuts as well as on the pill.
    ///
    /// Unlike the stop button, this is a genuinely useful thing to put in a shortcut
    /// of one's own — it is the whole one-press flow minus the screenshot.
    static let isDiscoverable: Bool = true

    func perform() async throws -> some IntentResult {
        // Silence while the cover screen is up, exactly as the Action Button is.
        // This spends real money on a real check and raises a pill announcing it, so
        // a press by somebody holding the phone must produce nothing at all.
        guard AppLockState.isUnlocked else { return .result() }

        // Nothing to run, so nothing is started and no pill is raised. The button is
        // only drawn when the count says otherwise, but the count is read at draw
        // time and a pill can sit on a Lock Screen for minutes after that.
        guard NotchQuickStore.current.hasNextCard else { return .result() }

        #if !WIDGET_EXTENSION
        await ScreenCheckCoordinator.shared.runNextInQueue()
        #endif
        return .result()
    }
}
