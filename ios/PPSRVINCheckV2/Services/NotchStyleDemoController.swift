import ActivityKit
import Foundation
import Observation

/// Raises a short, self-cancelling run pill so a style can be judged on the phone.
///
/// A preview inside the app can get the palette and the lettering right, but it
/// cannot show what the system does with the pill: how the island actually sizes
/// it, how the Lock Screen tints behind it, or how a count reads at arm's length.
/// This puts a real one up for a few seconds and takes it away again.
///
/// It owns its own activity rather than borrowing `RunActivityController`'s, so a
/// demo can never overwrite or end the pill for a batch that is genuinely running.
/// Observable so the picker's button can follow the demo rather than keep its own
/// copy of whether one is running: leaving the screen and coming back reset that
/// copy to false, which left the button enabled while `show` quietly refused.
@Observable
@MainActor
final class NotchStyleDemoController {
    static let shared = NotchStyleDemoController()

    private var activity: Activity<RunActivityAttributes>?
    private var script: Task<Void, Never>?

    /// True while the demo pill is up.
    private(set) var isShowing: Bool = false

    private init() {}

    var isAuthorized: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// How long the whole demo lasts, including the landed state at the end.
    static let duration: TimeInterval = 13

    /// Puts a demo pill up and walks it through a few beats.
    ///
    /// The beats are the point: a still pill cannot show the counts rolling over or
    /// the moment a run lands, which are the only two places either style animates.
    func show(onLog: ((String) -> Void)? = nil) {
        guard isAuthorized else {
            onLog?("Live Activities are off in iOS Settings, so the demo pill cannot be shown")
            return
        }
        guard !isShowing else {
            onLog?("A demo pill is already up — swipe down from the top to see it")
            return
        }

        let attributes = RunActivityAttributes(runLabel: "Style demo", startedAt: Date())

        do {
            activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: Self.beat(0), staleDate: nil),
                pushType: nil
            )
            isShowing = true
        } catch {
            onLog?("Demo pill unavailable: \(error.localizedDescription)")
            return
        }

        script?.cancel()
        script = Task { [weak self] in
            for index in 1..<Self.beats.count {
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled { return }
                guard let self, let activity = self.activity else { return }
                await activity.update(ActivityContent(state: Self.beat(index), staleDate: nil))
            }

            try? await Task.sleep(for: .seconds(4))
            if Task.isCancelled { return }
            await self?.finish()
        }
    }

    /// Takes the demo pill down early.
    func stop() {
        script?.cancel()
        script = nil
        Task { await finish() }
    }

    private func finish() async {
        guard let activity else {
            isShowing = false
            return
        }
        self.activity = nil
        isShowing = false
        await activity.end(nil, dismissalPolicy: .immediate)
    }

    /// Clears any demo pill left behind by a previous launch.
    func clearOrphans() {
        for existing in Activity<RunActivityAttributes>.activities where existing.attributes.runLabel == "Style demo" {
            Task {
                await existing.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    // MARK: - Script

    /// Plainly invented figures, shaped so every part of both styles has something
    /// to draw: passes, dead cards and requeues all present, ending on a landing.
    private static let beats: [(completed: Int, passed: Int, dead: Int, requeued: Int, phase: RunActivityAttributes.Phase)] = [
        (12, 9, 2, 1, .running),
        (22, 17, 4, 1, .running),
        (33, 25, 6, 2, .running),
        (40, 30, 8, 2, .finished),
    ]

    private static func beat(_ index: Int) -> RunActivityAttributes.ContentState {
        let beat = beats[min(max(index, 0), beats.count - 1)]
        return RunActivityAttributes.ContentState(
            completed: beat.completed,
            total: 40,
            passed: beat.passed,
            dead: beat.dead,
            requeued: beat.requeued,
            phase: beat.phase,
            settledAt: beat.phase == .finished ? Date() : nil,
            // The demo exists to show the chosen look on the real notch, so every
            // beat carries it. Read at each beat rather than once, so a style
            // changed mid-demo reaches the next beat.
            look: .stored
        )
    }
}
