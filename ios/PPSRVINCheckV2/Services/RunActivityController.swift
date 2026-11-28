import ActivityKit
import Foundation

/// Owns the Dynamic Island / Lock Screen pill for a batch run.
///
/// Strictly local: the activity is started, updated and ended from the app process
/// with no push token and no server. That is a deliberate limit rather than an
/// omission — iOS only allows an app to update its own Live Activity while it is
/// running, and this app's queue does not execute in the background either, so
/// there would be nothing new to report once the app is suspended. Instead of
/// pretending to still be counting, the pill is frozen with honest wording.
@MainActor
final class RunActivityController {
    static let shared = RunActivityController()

    private var activity: Activity<RunActivityAttributes>?

    /// True once the pill has been parked because the app left the foreground.
    private(set) var isFrozen: Bool = false

    /// Mirrors the master Live Activity setting; when off, nothing is requested.
    var isEnabled: Bool = true

    /// The per-pill switch, read straight from the App Group.
    ///
    /// Asked here rather than folded into `isEnabled` so the answer is the same
    /// whether the run was started from the app or restored after a relaunch, with
    /// no view model in between to remember to pass it along.
    private var isAllowed: Bool {
        isEnabled && NotchPreferencesStore.current.runPillEnabled
    }

    /// Log sink, wired to the view model so the console tells the same story.
    var onLog: ((String) -> Void)?

    private init() {}

    /// True when the system will actually show an activity for this app.
    var isAuthorized: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    // MARK: - Lifecycle

    func start(total: Int, label: String) {
        // A style demo raised from Settings is a run pill too, so a real run
        // starting before it expired left two of them up at once, one reporting
        // invented figures.
        NotchStyleDemoController.shared.stop()

        guard isAllowed, isAuthorized, activity == nil, total > 0 else { return }

        let attributes = RunActivityAttributes(runLabel: label, startedAt: Date())
        let state = RunActivityAttributes.ContentState(
            completed: 0,
            total: total,
            passed: 0,
            dead: 0,
            requeued: 0,
            phase: .running,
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
            isFrozen = false
        } catch {
            // A refused activity must never interfere with the run itself.
            onLog?("Live Activity unavailable: \(error.localizedDescription)")
        }
    }

    /// Pushes the current figures and whatever the run is doing right now.
    ///
    /// The phase is passed in rather than assumed to be `.running`: a hand-paused or
    /// stopping queue used to keep reporting "checking 35 of 100" in the notch while
    /// nothing was actually being checked.
    /// - Parameter note: One line about what the run just did to a single card,
    ///   which takes over the pill's second line while it lasts. Passing `nil`
    ///   clears whatever the last note said, so an ordinary progress update is all
    ///   it takes for a rescue message to stop being shown.
    func send(
        phase: RunActivityAttributes.Phase,
        completed: Int,
        total: Int,
        passed: Int,
        dead: Int,
        requeued: Int,
        note: String? = nil
    ) {
        guard let activity, !isFrozen else { return }
        let state = RunActivityAttributes.ContentState(
            completed: completed,
            total: total,
            passed: passed,
            dead: dead,
            requeued: requeued,
            phase: phase,
            // A held run is not about to produce anything new, so marking it stale
            // after two minutes would only cross out a figure that is still correct.
            settledAt: nil,
            revision: NotchRedraw.token,
            note: note,
            look: .stored
        )
        let stale: Date? = phase == .running ? staleDate() : nil
        Task {
            await activity.update(ActivityContent(state: state, staleDate: stale))
        }
    }

    /// Parks the pill at the last known progress as the app leaves the foreground.
    func freeze(completed: Int, total: Int, passed: Int, dead: Int, requeued: Int) {
        guard let activity, !isFrozen else { return }
        isFrozen = true

        let state = RunActivityAttributes.ContentState(
            completed: completed,
            total: total,
            passed: passed,
            dead: dead,
            requeued: requeued,
            phase: .wounddown,
            settledAt: Date(),
            revision: NotchRedraw.token,
            look: .stored
        )
        Task {
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    /// Shows the final tally briefly, then lets the pill clear itself.
    func finish(completed: Int, total: Int, passed: Int, dead: Int, requeued: Int) {
        guard let activity else { return }
        self.activity = nil
        isFrozen = false

        let state = RunActivityAttributes.ContentState(
            completed: completed,
            total: total,
            passed: passed,
            dead: dead,
            requeued: requeued,
            phase: .finished,
            settledAt: Date(),
            revision: NotchRedraw.token,
            look: .stored
        )
        // How long the final tally sits there is the user's call now. "Until I
        // swipe it away" hands the decision back to the system rather than naming
        // an arbitrarily large number of seconds.
        let policy: ActivityUIDismissalPolicy
        if let seconds = NotchPreferencesStore.current.linger.runSeconds {
            policy = .after(Date().addingTimeInterval(seconds))
        } else {
            policy = .default
        }
        Task {
            await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: policy)
        }
    }

    /// Lets a frozen pill move again once the app is back in the foreground.
    ///
    /// Without this the flag latched: `send` is guarded on it, so a run that carried
    /// on after a trip to the background left "tap to resume" sitting on the Lock
    /// Screen for the rest of the batch while cards kept completing behind it.
    func thaw() {
        guard isFrozen else { return }
        isFrozen = false
    }

    /// Clears a frozen pill once the user is back in the app and can see the truth.
    func dismissFrozen() {
        guard let activity, isFrozen else { return }
        self.activity = nil
        isFrozen = false
        Task {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Tears down any activity left over from a previous launch.
    func clearOrphans() {
        for existing in Activity<RunActivityAttributes>.activities {
            Task {
                await existing.end(nil, dismissalPolicy: .immediate)
            }
        }
        activity = nil
        isFrozen = false
    }

    /// Marks the pill stale if updates stop unexpectedly, rather than leaving a
    /// confidently wrong count on the Lock Screen.
    private func staleDate() -> Date {
        Date().addingTimeInterval(120)
    }
}
