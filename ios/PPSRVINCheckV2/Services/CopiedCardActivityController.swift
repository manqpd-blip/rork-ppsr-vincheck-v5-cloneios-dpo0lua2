import ActivityKit
import Foundation
import UIKit

/// Owns the pill that shows the card currently on the clipboard.
///
/// Thin on purpose: the raising itself lives in ``CopiedCardActivity`` because the
/// Action Button route needs it from a process this class does not exist in. What
/// is left here is the part that genuinely needs a running app — the five-minute
/// timer, and noticing that the clipboard has moved on to something else.
@MainActor
final class CopiedCardActivityController {
    static let shared = CopiedCardActivityController()

    /// Mirrors the master Live Activity setting; when off, nothing is requested.
    var isEnabled: Bool = true

    /// Log sink, wired to the view model so the console tells the same story.
    var onLog: ((String) -> Void)?

    /// Counts down the five minutes while the app is alive.
    private var expiryTask: Task<Void, Never>?

    /// Advances Ticker, Flip and Quads while the app is in the foreground.
    ///
    /// A Live Activity cannot animate itself: the widget process is woken to draw
    /// one frame and suspended again, and `TimelineView` does not run there. The
    /// only honest way to make a moving fit move is for a running app to push a new
    /// frame number, which is what this does — and why the picker says plainly that
    /// the motion stops when the app is closed.
    private var frameTask: Task<Void, Never>?

    private init() {}

    // MARK: - Copying

    /// A single card has been copied.
    ///
    /// The one entry point every copy site calls. Handing it something that is not
    /// a single card — a bulk export, a console dump, a block of notes — takes the
    /// pill down rather than leaving the previous card sitting there: a pill that
    /// disagrees with the clipboard is worse than no pill, because it is the thing
    /// the user is about to paste.
    func copied(_ text: String) {
        guard isEnabled else { return }

        guard CopiedCardActivity.isAllowed, CopiedCardLine.parts(in: text) != nil else {
            dismiss()
            return
        }

        // Recorded before the raise so the check on the way back into the app has
        // something to compare against even if the raise itself is refused.
        ClipboardWatch.record(UIPasteboard.general.changeCount)

        Task { [weak self] in
            let raised = await CopiedCardActivity.raise(line: text)
            guard raised else {
                self?.onLog?("Copied card pill unavailable")
                return
            }
            self?.startExpiryCountdown()
            self?.startFrames(for: NotchPreferencesStore.current.cardFit)
        }
    }

    /// Something that is not a single card was copied.
    ///
    /// Its own name so the call sites read honestly. `copied(exportText)` would
    /// work — the parser refuses multi-line text — but a bulk export calling a
    /// method called `copied` and meaning "take the pill down" is the kind of
    /// thing that gets 'tidied' into the wrong behaviour a year later.
    func copiedSomethingElse() {
        dismiss()
    }

    // MARK: - Lifecycle

    /// Takes the pill down now and stops the timers.
    func dismiss() {
        expiryTask?.cancel()
        expiryTask = nil
        frameTask?.cancel()
        frameTask = nil
        ClipboardWatch.clear()
        Task {
            await CopiedCardActivity.lower()
        }
    }

    /// Runs on launch and on every return to the foreground.
    ///
    /// Two jobs, both of which exist because a suspended app is not a running one.
    /// Its timer does not fire on schedule, so anything past its five minutes is
    /// swept here instead; and any copying done elsewhere in the meantime is
    /// invisible until now.
    func onForeground() async {
        await CopiedCardActivity.pruneExpired()

        // `changeCount` is a number, not the contents — reading it does not raise
        // the system's paste prompt, which is the whole reason this is checked
        // rather than comparing the clipboard's text against the pill's card.
        if ClipboardWatch.hasMovedOn(current: UIPasteboard.general.changeCount) {
            dismiss()
            return
        }

        // Pick the countdown back up for whatever survived the sweep.
        if Activity<CopiedCardActivityAttributes>.activities.isEmpty {
            expiryTask?.cancel()
            expiryTask = nil
            frameTask?.cancel()
            frameTask = nil
        } else {
            startExpiryCountdown()
            startFrames(for: NotchPreferencesStore.current.cardFit)
        }
    }

    /// Stops driving the moving fits.
    ///
    /// Called when the app leaves the foreground. Pushing activity updates from a
    /// backgrounded app is both refused and wasteful, and a fit left mid-loop is
    /// exactly what the picker warns about.
    func onBackground() {
        frameTask?.cancel()
        frameTask = nil
    }

    /// Ends anything left over from a previous launch.
    func clearOrphans() {
        expiryTask?.cancel()
        expiryTask = nil
        frameTask?.cancel()
        frameTask = nil
        ClipboardWatch.clear()
        Task {
            await CopiedCardActivity.lower()
        }
    }

    // MARK: - Moving fits

    /// Restarts the frame driver after the user changes fit or effects.
    func restartFrames(for fit: NotchCardFit) {
        frameTask?.cancel()
        frameTask = nil
        startFrames(for: fit)
    }

    /// Pushes a new frame at the combination's own cadence, while a pill is up.
    ///
    /// The cadence is asked of the planner rather than of the fit, because a still
    /// fit with the Motion effect switched on does move and something has to drive
    /// it. A still fit with motion off still costs exactly one comparison and no
    /// timer.
    private func startFrames(for fit: NotchCardFit) {
        let interval = NotchCardFitPlanner.frameInterval(
            fit: fit,
            styling: NotchPreferencesStore.current.cardStyling
        )
        guard interval > 0 else { return }
        frameTask?.cancel()

        frameTask = Task { [weak self] in
            var frame = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                guard !Activity<CopiedCardActivityAttributes>.activities.isEmpty else {
                    self?.frameTask = nil
                    return
                }
                frame &+= 1
                await CopiedCardActivity.advance(to: frame)
            }
        }
    }

    // MARK: - Expiry

    /// Sleeps until the earliest expiry on screen, then sweeps.
    ///
    /// Driven off the activity's own `expiresAt` rather than a fresh five minutes,
    /// so restarting the countdown after a return to the foreground does not
    /// silently extend a card that has been up for four of its five minutes.
    private func startExpiryCountdown() {
        expiryTask?.cancel()

        let deadlines = Activity<CopiedCardActivityAttributes>.activities.map(\.content.state.expiresAt)
        guard let earliest = deadlines.min() else { return }

        expiryTask = Task { [weak self] in
            let remaining = earliest.timeIntervalSinceNow
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled else { return }
            await CopiedCardActivity.pruneExpired()
            self?.expiryTask = nil
        }
    }
}
