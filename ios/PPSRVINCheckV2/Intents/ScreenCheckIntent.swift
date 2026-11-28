import AppIntents
import Foundation
import UniformTypeIdentifiers

/// The action the Action Button runs: read the card on screen and check it.
///
/// Conforming to `LiveActivityStartingIntent` as well as `AppIntent` is what makes
/// the pill legal here. An ordinary background intent that tries to start a Live
/// Activity is refused with `ActivityAuthorizationError.visibility`, because the
/// system has no evidence the user asked for it; this protocol is that evidence.
///
/// The intent runs in the background and never opens the app — which is the whole
/// point, since the user is on someone else's page and must stay there. Every
/// piece of real work lives in `ScreenCheckCoordinator`, so the same chain serves
/// the Action Button, a back tap, and a screenshot shared in from elsewhere.
/// Main-actor isolated because it carries an `@Parameter`, and a mutable stored
/// property cannot be nonisolated. `perform()` already hops to the main actor to
/// raise the pill, so this costs nothing.
struct ScreenCheckIntent: AppIntent, LiveActivityStartingIntent {
    static let title: LocalizedStringResource = "Check Card On Screen"

    static let description = IntentDescription(
        """
        Reads the payment card details from a screenshot and immediately runs a \
        PPSR check with them. Progress and the result appear in the Dynamic Island. \
        Put a Take Screenshot action before this one.
        """,
        categoryName: "Checks",
        searchKeywords: ["card", "screenshot", "check", "ppsr", "scan"]
    )

    /// The captured screen, handed over by the Shortcuts Take Screenshot action.
    ///
    /// Optional on purpose. A required parameter would make Shortcuts stop and ask
    /// for a value when nothing is piped in, and a prompt in the middle of a
    /// one-press flow is exactly the interruption this feature exists to avoid.
    /// A missing screenshot is reported on the pill instead.
    @Parameter(title: "Screenshot", supportedContentTypes: [.image])
    var screenshot: IntentFile?

    static var parameterSummary: some ParameterSummary {
        Summary("Check the card in \(\.$screenshot)")
    }

    func perform() async throws -> some IntentResult {
        // Nothing at all while the cover screen is up. This is the loudest thing the
        // app can do with itself closed — it raises a Dynamic Island pill and spends
        // real money on a real check — so a press of the Action Button by someone
        // holding the phone must produce silence, not a progress pill announcing a
        // card check to the room. Checked before the pill rather than inside the
        // coordinator, so nothing is drawn and then withdrawn.
        guard AppLockState.isUnlocked else { return .result() }

        // The pill goes up before anything else happens, including reading the
        // image. Acknowledging the press immediately is what makes the chain feel
        // instant; waiting until there is something to report would put the whole
        // recognition pass in front of the user's first piece of feedback.
        await MainActor.run {
            ScreenCheckActivityController.shared.start(trigger: .actionButton)
        }

        let imageData: Data? = screenshot.flatMap { try? $0.data }

        await ScreenCheckCoordinator.shared.run(
            imageData: imageData,
            trigger: .actionButton
        )

        return .result()
    }
}
