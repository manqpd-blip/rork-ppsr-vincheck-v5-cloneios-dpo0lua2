import ActivityKit
import Foundation

/// Owns the Dynamic Island / Lock Screen pill for a one-press screen check.
///
/// Separate from `RunActivityController` on purpose: a screen check can be fired
/// while a batch run is already showing its own pill, and neither may overwrite
/// the other. Two activities of different types coexist happily.
///
/// Unlike the batch pill, this one is genuinely updated while the app is not on
/// screen — the whole chain runs in the background — so the stages it reports are
/// live rather than frozen.
@MainActor
final class ScreenCheckActivityController {
    static let shared = ScreenCheckActivityController()

    private var activity: Activity<ScreenCheckActivityAttributes>?

    /// Mirrors the master Live Activity setting; when off, nothing is requested.
    var isEnabled: Bool = true

    /// The per-pill switch, read straight from the App Group.
    ///
    /// Read here rather than passed in because this pill is usually raised from a
    /// background intent with no view model anywhere in the process.
    private var isAllowed: Bool {
        isEnabled && NotchPreferencesStore.current.screenCheckPillEnabled
    }

    private init() {}

    var isAuthorized: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    // MARK: - Lifecycle

    /// Raises the pill before any work begins.
    ///
    /// Called first thing in the intent, deliberately. The press has to be
    /// acknowledged at the moment it happens rather than once the screen has been
    /// read, or the feature feels broken on any screen that takes a beat to
    /// process. This is the single biggest contributor to the chain feeling instant.
    func start(trigger: ScreenCheckActivityAttributes.Trigger) {
        guard isAllowed, isAuthorized else { return }

        // A previous check's pill must never be mistaken for this one's progress.
        if activity != nil { endImmediately() }

        let attributes = ScreenCheckActivityAttributes(trigger: trigger, startedAt: Date())
        let state = ScreenCheckActivityAttributes.ContentState(
            stage: .reading,
            tier: .pending,
            cardLabel: "",
            detail: "",
            settledAt: nil,
            revision: NotchRedraw.token,
            look: .stored
        )

        do {
            activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: staleDate()),
                pushType: nil
            )
        } catch {
            // The check itself must still run with no pill rather than not at all.
            ScreenCheckLog.warning("Screen check pill unavailable: \(error.localizedDescription)")
        }
    }

    /// Reports that the reader has escalated to a slower, smarter tier.
    func escalate(to tier: ScreenCheckActivityAttributes.ReadTier) {
        push(
            stage: .escalating,
            tier: tier,
            cardLabel: currentCardLabel,
            detail: tier.leftTheDevice
                ? "Sending the image for a closer look"
                : "Asking the on-device model"
        )
    }

    /// Reports the card that was found, named in full.
    func cardFound(label: String, tier: ScreenCheckActivityAttributes.ReadTier, repaired: Bool) {
        push(
            stage: .cardFound,
            tier: tier,
            cardLabel: label,
            detail: repaired ? "Corrected a misread digit" : ""
        )
    }

    /// Moves the pill along the chain without changing what it knows about the card.
    func advance(to stage: ScreenCheckActivityAttributes.Stage, detail: String = "") {
        push(stage: stage, tier: currentTier, cardLabel: currentCardLabel, detail: detail)
    }

    /// Shows the final outcome and lets the pill clear itself.
    ///
    /// A verdict lingers longer than a non-result: a pass or fail is the thing the
    /// user pressed the button for and they may not be looking at the phone the
    /// moment it lands, whereas "no card here" is understood at a glance.
    func settle(
        stage: ScreenCheckActivityAttributes.Stage,
        detail: String,
        cardLabel: String? = nil
    ) {
        // Recorded before the guard on purpose. A check still ran and still
        // reached a verdict even when no pill was up — the user may have the
        // screen-check pill switched off, or Live Activities disabled system-wide.
        // Tying the record to the pill's existence would make the setup screen go
        // blank for exactly the people with the least other feedback.
        ScreenCheckLastRunStore.record(
            ScreenCheckLastRun(
                outcome: stage.word,
                detail: detail,
                cardLabel: cardLabel ?? currentCardLabel,
                tierLabel: currentTier.label,
                finishedAt: Date(),
                isVerdict: stage.isVerdict
            )
        )

        guard let activity else { return }
        let state = ScreenCheckActivityAttributes.ContentState(
            stage: stage,
            tier: currentTier,
            cardLabel: cardLabel ?? currentCardLabel,
            detail: detail,
            settledAt: Date(),
            revision: NotchRedraw.token,
            look: .stored
        )
        self.activity = nil

        let choice = NotchPreferencesStore.current.linger
        let seconds = stage.isVerdict ? choice.verdictSeconds : choice.plainSeconds
        let policy: ActivityUIDismissalPolicy = seconds.map { .after(Date().addingTimeInterval($0)) } ?? .default
        Task {
            await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: policy)
        }
    }

    /// Tears down anything left over from a previous launch.
    func clearOrphans() {
        for existing in Activity<ScreenCheckActivityAttributes>.activities {
            Task { await existing.end(nil, dismissalPolicy: .immediate) }
        }
        activity = nil
    }

    // MARK: - Internals

    private var currentTier: ScreenCheckActivityAttributes.ReadTier {
        activity?.content.state.tier ?? .pending
    }

    private var currentCardLabel: String {
        activity?.content.state.cardLabel ?? ""
    }

    private func push(
        stage: ScreenCheckActivityAttributes.Stage,
        tier: ScreenCheckActivityAttributes.ReadTier,
        cardLabel: String,
        detail: String
    ) {
        guard let activity else { return }
        let state = ScreenCheckActivityAttributes.ContentState(
            stage: stage,
            tier: tier,
            cardLabel: cardLabel,
            detail: detail,
            settledAt: nil,
            revision: NotchRedraw.token,
            look: .stored
        )
        Task {
            await activity.update(ActivityContent(state: state, staleDate: staleDate()))
        }
    }

    private func endImmediately() {
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// Crosses the pill out if updates stop unexpectedly, rather than leaving a
    /// confidently wrong stage on the Lock Screen.
    private func staleDate() -> Date {
        Date().addingTimeInterval(150)
    }
}
