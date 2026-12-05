import ActivityKit
import Foundation

/// Owns the standby one-tap pill on the Lock Screen and in the Dynamic Island.
///
/// Local only, for the same reason as the run pill: the system will not let a
/// suspended app update its own Live Activity. Rather than leaving a count that
/// silently drifts out of date, the pill is parked with wording that says so and
/// brought back up to date the moment the app is open again.
/// Whether the standby pill can be raised, and if not, why.
///
/// Pulled out of the view model as plain data so the wording is decided in one
/// place and can be checked without standing up the app. Two different switches
/// govern this pill and they live in two different places, so a refusal has to name
/// the one that has to change.
nonisolated enum StandbyPillAvailability {
    static func blockedReason(appSwitchOn: Bool, systemAllows: Bool, workingCount: Int) -> String? {
        if !appSwitchOn { return "Turn on Live Activities in this app's Settings" }
        if !systemAllows { return "Live Activities are off in iOS Settings" }
        if workingCount == 0 { return "Nothing to show until a card passes" }
        return nil
    }
}

@MainActor
final class StandbyActivityController {
    static let shared = StandbyActivityController()

    /// How long a pushed count stays believable before the system should dim it.
    ///
    /// The background wake is asked for every 15 minutes, and iOS grants it when it
    /// feels like it rather than on the dot. Two missed wakes is the point at which
    /// a figure stops being worth trusting, so that is where the window sits — long
    /// enough that an ordinary granted wake keeps the pill bright, short enough that
    /// a phone which has stopped waking the app admits it.
    ///
    /// This is the piece that was missing. Every update went up with `staleDate: nil`,
    /// which tells the system the count is good forever; the pill then sat there
    /// looking authoritative hours after the last real recount.
    static let trustWindow: TimeInterval = 35 * 60

    private var activity: Activity<StandbyActivityAttributes>?

    /// Mirrors the master Live Activity setting; when off, nothing is requested.
    var isEnabled: Bool = true

    /// The per-pill switch, read straight from the App Group.
    private var isAllowed: Bool {
        isEnabled && NotchPreferencesStore.current.standbyPillEnabled
    }

    /// Log sink, wired to the view model so the console tells the same story.
    var onLog: ((String) -> Void)?

    private init() {}

    /// True when the pill is currently up.
    var isShowing: Bool { activity != nil }

    var isAuthorized: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// Raises the pill, or updates it if already up.
    ///
    /// Every state pushed from here carries `NotchLook.stored` — the look the user
    /// chose, read in the one process that owns it — so the pill draws itself
    /// without ever having to read shared storage from the other side.
    func show(workingCount: Int, newestLine: String, brand: String?) {
        guard isAllowed, isAuthorized else { return }
        guard workingCount > 0 else {
            hide()
            return
        }

        push(
            state: StandbyActivityAttributes.ContentState(
                workingCount: workingCount,
                newestLine: CardDigits.maskedPipeLine(newestLine),
                brand: brand,
                isLive: true,
                updatedAt: Date(),
                revision: NotchRedraw.token,
                look: .stored
            )
        )
    }

    /// Sends one state up, requesting the pill if it is not already there.
    ///
    /// Every route into ActivityKit goes through here so the staleness window is
    /// attached in exactly one place. It used to be spelled out at four separate
    /// call sites, all four passing `nil`, which is how the omission survived.
    private func push(state: StandbyActivityAttributes.ContentState) {
        let content = ActivityContent(
            state: state,
            staleDate: Date().addingTimeInterval(Self.trustWindow)
        )

        if let activity {
            Task {
                await activity.update(content)
            }
            return
        }

        do {
            activity = try Activity.request(
                attributes: StandbyActivityAttributes(title: "Working cards"),
                content: content,
                pushType: nil
            )
        } catch {
            // A refused activity must never interfere with the app itself.
            onLog?("Standby pill unavailable: \(error.localizedDescription)")
        }
    }

    /// Recounts from a background wake and pushes the new figure up.
    ///
    /// The pill stays marked live because this genuinely is a fresh count taken
    /// moments ago — the app was woken, it looked at the real cards, and the number
    /// on the Lock Screen is now correct. That is the difference between this and
    /// ``park(workingCount:newestLine:brand:)``, which reports a figure that has
    /// stopped moving.
    ///
    /// Does nothing when no pill is up: a background wake must never raise one the
    /// user did not ask for.
    func backgroundRefresh(workingCount: Int, newestLine: String, brand: String?) {
        guard activity != nil, isAllowed, isAuthorized else { return }
        guard workingCount > 0 else {
            hide()
            return
        }

        push(
            state: StandbyActivityAttributes.ContentState(
                workingCount: workingCount,
                newestLine: CardDigits.maskedPipeLine(newestLine),
                brand: brand,
                isLive: true,
                updatedAt: Date(),
                revision: NotchRedraw.token,
                look: .stored
            )
        )
    }

    /// Puts a pill the user had raised back up after a relaunch.
    ///
    /// Adopts whatever the previous process left on the Lock Screen rather than
    /// ending it and requesting another: a new activity appears the instant it is
    /// requested, while ending one is asynchronous, so clearing and re-raising showed
    /// two pills at once for as long as the teardown took. Any extras beyond the one
    /// adopted are ended before it is brought up to date, so exactly one is left.
    func restore(workingCount: Int, newestLine: String, brand: String?) async {
        let existing = Activity<StandbyActivityAttributes>.activities
        guard isAllowed, isAuthorized, workingCount > 0 else {
            for stale in existing {
                await stale.end(nil, dismissalPolicy: .immediate)
            }
            activity = nil
            return
        }

        if let adopted = existing.first {
            activity = adopted
            for extra in existing.dropFirst() {
                await extra.end(nil, dismissalPolicy: .immediate)
            }
        }
        show(workingCount: workingCount, newestLine: newestLine, brand: brand)
    }

    /// Pushes new figures only if the pill is already up.
    func refresh(workingCount: Int, newestLine: String, brand: String?) {
        guard activity != nil else { return }
        show(workingCount: workingCount, newestLine: newestLine, brand: brand)
    }

    /// Marks the pill as no longer live as the app leaves the foreground.
    func park(workingCount: Int, newestLine: String, brand: String?) {
        guard activity != nil else { return }
        push(
            state: StandbyActivityAttributes.ContentState(
                workingCount: workingCount,
                newestLine: CardDigits.maskedPipeLine(newestLine),
                brand: brand,
                isLive: false,
                updatedAt: Date(),
                revision: NotchRedraw.token,
                look: .stored
            )
        )
    }

    func hide() {
        guard let activity else { return }
        self.activity = nil
        Task {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Tears down any standby pill left over from a previous launch.
    func clearOrphans() {
        for existing in Activity<StandbyActivityAttributes>.activities {
            Task {
                await existing.end(nil, dismissalPolicy: .immediate)
            }
        }
        activity = nil
    }
}
