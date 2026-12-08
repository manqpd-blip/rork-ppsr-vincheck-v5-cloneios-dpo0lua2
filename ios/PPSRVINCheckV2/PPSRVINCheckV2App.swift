import SwiftUI
import BackgroundTasks

@main
struct PPSRVINCheckV2App: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            RootGateView()
        }
    }
}

/// Chooses between the register cover screen and the real app.
///
/// The two are swapped at the very root rather than one being presented over the
/// other, so while locked the real app is never built at all: no view model, no
/// card loading, no sessions — nothing behind the cover to be revealed by a
/// mis-swipe or by the app switcher's preview of the last screen.
struct RootGateView: View {
    @AppStorage(AppLockState.storageKey, store: AppLockState.store)
    private var isUnlocked: Bool = false

    private var shouldShowMainApp: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ScreenshotMode.isAppStoreScenario {
            return true
        }
        #endif
        return isUnlocked
    }

    private var isScreenshotScenario: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ScreenshotMode.isAppStoreScenario {
            return true
        }
        #endif
        return false
    }

    var body: some View {
        Group {
            if shouldShowMainApp {
                ContentView()
                    .environment(AppContainer.shared)
            } else {
                PPSRGatekeeperView()
            }
        }
        .overlay(alignment: .topLeading) {
            #if DEBUG && targetEnvironment(simulator)
            if ScreenshotMode.isAppStoreScenario {
                Color.clear
                    .frame(width: 2, height: 2)
                    .accessibilityElement()
                    .accessibilityIdentifier("rork.screenshot.ready.app-store")
            }
            #endif
        }
        .onAppear {
            Config.assertSecretsEmptyInSource()
            LaunchDiaryStore.note(.windowVisible)
            CrashRecorder.note("showing the first screen")
        }
        .task {
            guard !isScreenshotScenario else { return }
            // First frame is already committed by the time this runs, so a slow
            // Encrypted DNS bind can no longer freeze launch.
            AppContainer.shared.network.startAfterFirstFrame()
            // Compiling the blocker lists takes a moment, so it happens here
            // rather than inside the first report's budget.
            TrackingProtectionRuleStore.shared.startCompiling()
        }
        // Runs on launch and again on every change, which covers both directions:
        // locking takes the surfaces down, unlocking brings them back.
        // On lock, replace automation AFTER wiping surfaces so the next unlock
        // builds ContentView against a fresh empty graph (not cards left in RAM).
        .task(id: isUnlocked) {
            guard !isScreenshotScenario else { return }
            if isUnlocked {
                AppLockService.restoreEverySurface()
            } else {
                // Also catches a pill that outlived the app which raised it — a
                // force quit mid-run can leave one behind, and it would otherwise
                // sit on the Lock Screen reporting card counts while the app in
                // front of it pretends to be a vehicle register.
                // Halt in-flight runs and await their tasks before swapping the
                // automation graph, so a cancelled batch cannot keep mutating /
                // persisting against a replaced ViewModel.
                await AppContainer.shared.automation.haltForLock()
                await AppLockService.silenceEverySurface()
                AppContainer.shared.replaceAutomation()
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Must match `INFOPLIST_KEY_BGTaskSchedulerPermittedIdentifiers`.
    ///
    /// The two live in unrelated places — this file and the project's build settings
    /// — so nothing but a test connects them. Scheduling an identifier the bundle
    /// does not permit is rejected silently: the app simply never wakes again, with
    /// nothing in the build to say so. Not `private` so `BackgroundRefreshTests` can
    /// hold the two together.
    static let refreshTaskIdentifier = "app.rork.ppsr-carcheck-automation.refresh"

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTaskIdentifier, using: nil) { task in
            // Passing `using: nil` documents that the launch handler is delivered
            // on the main queue, so main-actor isolation can be asserted rather
            // than hopping through a `Task` (which `BGTask` cannot safely cross).
            MainActor.assumeIsolated {
                AppDelegate.handleRefresh(task)
            }
        }
        // The recorder goes first, before anything that could die. It only
        // allocates a few buffers and installs handlers, so it cannot itself be
        // the thing that fails.
        CrashRecorder.install()
        LaunchRecovery.shared.recoverPendingCrashReport()
        // Diary next, and nothing that binds a proxy. Route start waits for
        // the first frame so a hung Encrypted DNS setup cannot kill launch.
        LaunchDiaryStore.beginLaunch()
        CrashRecorder.note("launching")
        return true
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        // Nothing worth waking up for while the cover screen is showing.
        guard AppLockState.isUnlocked else { return }
        Self.scheduleBackgroundRefresh()
    }

    @MainActor
    private static func handleRefresh(_ task: BGTask) {
        // A wake granted while locked is handed straight back, and deliberately not
        // re-armed: recounting cards in the background is exactly the quiet activity
        // the cover screen exists to stop. Unlocking arms it again.
        guard AppLockState.isUnlocked else {
            task.setTaskCompleted(success: true)
            return
        }


        // A BGAppRefreshTask fires once and is then discarded. Without queuing the
        // next request here the app would refresh a single time after launch and
        // then never again, so re-arm before doing anything else.
        scheduleBackgroundRefresh()

        // Reported exactly once. The work finishing and the budget expiring can
        // land together, and calling `setTaskCompleted` twice on one task is a
        // fault the system raises rather than ignores.
        let didComplete = CompletionLatch()
        let finish: @MainActor @Sendable (Bool) -> Void = { success in
            guard didComplete.claim() else { return }
            task.setTaskCompleted(success: success)
        }

        // Actually use the wake. This handler used to call `setTaskCompleted`
        // immediately without doing anything, so every wake the system granted was
        // thrown away — the app never noticed a broken connection until it was
        // reopened.
        let work = Task { @MainActor in
            await BackgroundActivityService.shared.onPeriodicRefresh?()
            finish(true)
        }

        // The system reclaims the task if it overruns its budget. Cancelling the
        // work and reporting incomplete lets it be retried instead of dropped.
        task.expirationHandler = {
            work.cancel()
            Task { @MainActor in finish(false) }
        }
    }

    @MainActor
    private static func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Expected in the simulator and when the user has disabled Background
            // App Refresh; not actionable, and must not affect launch.
        }
    }
}

/// A one-shot claim, for work that has two ways to finish and may only report once.
///
/// A background wake ends either because the work finished or because the system
/// took its budget back, and the two can land together. Telling the scheduler
/// twice about one task is a fault it raises rather than ignores.
nonisolated final class CompletionLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var isClaimed = false

    /// True exactly once, for whichever caller gets there first.
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isClaimed { return false }
        isClaimed = true
        return true
    }
}
