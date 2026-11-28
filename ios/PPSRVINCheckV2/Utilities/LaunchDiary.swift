import Foundation

/// How far a launch got, written in order so a killed process leaves a trail.
nonisolated enum LaunchStage: String, Sendable, CaseIterable {
    case processStarted
    case windowVisible
    case routeStartBegan
    case routeStartFinished

    var diaryLabel: String {
        switch self {
        case .processStarted: "process started"
        case .windowVisible: "window visible"
        case .routeStartBegan: "route start began"
        case .routeStartFinished: "route start finished"
        }
    }
}

/// Pure decisions for safe-start and the Encrypted DNS experimental tag.
///
/// Kept off `UserDefaults` and off the network controller so the crash-recovery
/// rules can be tested without constructing either.
nonisolated enum LaunchDiaryPolicy {
    /// The previous process was still marked in-flight and never published a
    /// finished route start. That is a start-up death, not a later suspend.
    static func diedDuringRouteSetup(wasInFlight: Bool, lastStage: LaunchStage?) -> Bool {
        guard wasInFlight else { return false }
        switch lastStage {
        case .none, .processStarted, .windowVisible, .routeStartBegan:
            return true
        case .routeStartFinished:
            return false
        }
    }

    /// Only modes that bind the local proxy do real work at start. Direct and
    /// Mullvad must not be forced off their stored choice by a crash elsewhere.
    static func shouldSafeStart(diedDuringRouteSetup: Bool, preferredMode: NetworkMode) -> Bool {
        diedDuringRouteSetup && preferredMode.usesLoopbackProxy
    }

    static func countsAsCleanEncryptedDNSLaunch(
        preferredMode: NetworkMode,
        usedSafeStart: Bool,
        reachedRouteStartFinished: Bool
    ) -> Bool {
        preferredMode == .encryptedDNS && !usedSafeStart && reachedRouteStartFinished
    }

    static func isEncryptedDNSExperimental(cleanLaunchCount: Int) -> Bool {
        cleanLaunchCount < 3
    }

    /// How many setup deaths on Encrypted DNS are tolerated before the app opens
    /// on Direct by itself.
    ///
    /// Two rather than one: a single death can be a one-off, and taking somebody
    /// off their chosen route for a one-off would be worse than the crash. Two in
    /// a row is a pattern, and a third identical crash helps nobody.
    static let encryptedDNSFailureLimit = 2

    static func setupFailureCountAfter(current: Int, diedOnEncryptedDNS: Bool) -> Int {
        guard diedOnEncryptedDNS else { return current }
        return min(current + 1, 99)
    }

    static func shouldPinToDirect(setupFailures: Int) -> Bool {
        setupFailures >= encryptedDNSFailureLimit
    }

    /// A start-up crash on Encrypted DNS resets the count so the tag stays
    /// until the phone actually proves three clean launches.
    static func cleanLaunchCountAfter(
        current: Int,
        countsThisLaunch: Bool,
        resetBecauseSetupCrash: Bool
    ) -> Int {
        if resetBecauseSetupCrash { return 0 }
        if countsThisLaunch { return min(current + 1, 99) }
        return current
    }

    /// Route start is never allowed to be the first recorded stage.
    static func routeStartFollowsWindow(windowVisibleIndex: Int, routeStartIndex: Int) -> Bool {
        windowVisibleIndex >= 0 && routeStartIndex > windowVisibleIndex
    }
}

/// Durable launch trail. Deliberately not an actor: `beginLaunch` runs from
/// `application(_:didFinishLaunchingWithOptions:)` on the main thread before
/// the first frame, and asserting main-actor isolation there is the same trap
/// that used to kill Encrypted DNS.
nonisolated enum LaunchDiaryStore {
    private enum Keys {
        static let inflight = "launch.diary.inflight.v1"
        static let lastStage = "launch.diary.lastStage.v1"
        static let lastPreferredMode = "launch.diary.lastPreferredMode.v1"
        static let log = "launch.diary.log.v1"
        static let crashTrail = "launch.diary.crashTrail.v1"
        static let dnsCleanCount = "launch.diary.dnsCleanCount.v1"
        static let pendingSafeStart = "launch.diary.pendingSafeStart.v1"
        static let previousDied = "launch.diary.previousDied.v1"
        static let dnsSetupFailures = "launch.diary.dnsSetupFailures.v1"
        static let autoPinnedFrom = "launch.diary.autoPinnedFrom.v1"
    }

    /// Same key `NetworkController` persists. Read here so the diary can decide
    /// safe-start before the controller is constructed.
    static let storedModeKey = "network.mode.v1"

    private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func storedMode(in defaults: UserDefaults = .standard) -> NetworkMode {
        defaults.string(forKey: storedModeKey).flatMap(NetworkMode.init(rawValue:)) ?? .direct
    }

    static var isEncryptedDNSExperimental: Bool {
        LaunchDiaryPolicy.isEncryptedDNSExperimental(
            cleanLaunchCount: UserDefaults.standard.integer(forKey: Keys.dnsCleanCount)
        )
    }

    static var encryptedDNSCleanLaunchCount: Int {
        UserDefaults.standard.integer(forKey: Keys.dnsCleanCount)
    }

    static var lastCrashTrail: String {
        UserDefaults.standard.string(forKey: Keys.crashTrail) ?? ""
    }

    static var currentLog: String {
        UserDefaults.standard.string(forKey: Keys.log) ?? ""
    }

    static var lastLaunchDiedDuringSetup: Bool {
        UserDefaults.standard.bool(forKey: Keys.previousDied)
    }

    static func encryptedDNSSetupFailures(in defaults: UserDefaults = .standard) -> Int {
        defaults.integer(forKey: Keys.dnsSetupFailures)
    }

    /// The mode the app took itself off after repeated deaths, if it did.
    ///
    /// Deliberately durable rather than a one-shot notice: the app changed a
    /// setting the user chose, so it says so until the user answers it.
    static func autoPinnedAwayFrom(in defaults: UserDefaults = .standard) -> NetworkMode? {
        defaults.string(forKey: Keys.autoPinnedFrom).flatMap(NetworkMode.init(rawValue:))
    }

    static func clearAutoPinNotice(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: Keys.autoPinnedFrom)
        defaults.set(0, forKey: Keys.dnsSetupFailures)
    }

    /// Called once at process start, before any route work.
    static func beginLaunch(defaults: UserDefaults = .standard) {
        let wasInFlight = defaults.bool(forKey: Keys.inflight)
        let lastStage = defaults.string(forKey: Keys.lastStage).flatMap(LaunchStage.init(rawValue:))
        let preferred = storedMode(in: defaults)
        let died = LaunchDiaryPolicy.diedDuringRouteSetup(wasInFlight: wasInFlight, lastStage: lastStage)

        defaults.set(died, forKey: Keys.previousDied)
        if died {
            defaults.set(defaults.string(forKey: Keys.log) ?? "", forKey: Keys.crashTrail)
            var shouldSafe = LaunchDiaryPolicy.shouldSafeStart(
                diedDuringRouteSetup: true,
                preferredMode: preferred
            )
            if preferred == .encryptedDNS {
                defaults.set(0, forKey: Keys.dnsCleanCount)
                let failures = LaunchDiaryPolicy.setupFailureCountAfter(
                    current: defaults.integer(forKey: Keys.dnsSetupFailures),
                    diedOnEncryptedDNS: true
                )
                defaults.set(failures, forKey: Keys.dnsSetupFailures)
                if LaunchDiaryPolicy.shouldPinToDirect(setupFailures: failures) {
                    // Safe start keeps the chosen mode and merely opens on Direct
                    // once. This is the stronger step: the stored mode itself is
                    // moved, because the same crash has now happened twice and a
                    // third would too. `autoPinnedFrom` is what makes the app own
                    // up to it rather than leave the user wondering.
                    defaults.set(NetworkMode.direct.rawValue, forKey: storedModeKey)
                    defaults.set(preferred.rawValue, forKey: Keys.autoPinnedFrom)
                    shouldSafe = false
                }
            }
            defaults.set(shouldSafe, forKey: Keys.pendingSafeStart)
        } else {
            defaults.set(false, forKey: Keys.pendingSafeStart)
        }

        defaults.set(true, forKey: Keys.inflight)
        defaults.set("", forKey: Keys.log)
        // Re-read: a pin above rewrote the stored mode, and the diary should
        // record the mode this launch will actually use.
        note(.processStarted, preferredMode: storedMode(in: defaults), defaults: defaults)
    }

    /// Marks the start of a deliberate route change.
    ///
    /// Changing mode does the same risky work a launch does — binding the local
    /// proxy, resolving over HTTPS, probing — but it used to happen with the
    /// launch already ticked off as finished, so a crash caused by flipping the
    /// switch left no trace and triggered no safe start. This puts the change
    /// back under the same net.
    static func beginRouteChange(to mode: NetworkMode, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: Keys.inflight)
        note(.routeStartBegan, preferredMode: mode, defaults: defaults)
    }

    /// The route change survived. Clears the in-flight mark without touching the
    /// clean-launch count, which counts launches and not switches.
    static func markRouteChangeFinished(preferredMode: NetworkMode, defaults: UserDefaults = .standard) {
        note(.routeStartFinished, preferredMode: preferredMode, defaults: defaults)
        if preferredMode == .encryptedDNS {
            defaults.set(0, forKey: Keys.dnsSetupFailures)
        }
        defaults.set(false, forKey: Keys.inflight)
    }

    static func note(
        _ stage: LaunchStage,
        preferredMode: NetworkMode? = nil,
        defaults: UserDefaults = .standard
    ) {
        let mode = preferredMode ?? storedMode(in: defaults)
        let line = "\(iso.string(from: Date()))  \(stage.diaryLabel)  mode=\(mode.rawValue)"
        let existing = defaults.string(forKey: Keys.log) ?? ""
        let next = existing.isEmpty ? line : existing + "\n" + line
        defaults.set(next, forKey: Keys.log)
        defaults.set(stage.rawValue, forKey: Keys.lastStage)
        defaults.set(mode.rawValue, forKey: Keys.lastPreferredMode)
    }

    /// Returns whether this launch should apply Direct instead of the stored mode.
    static func consumePendingSafeStart(defaults: UserDefaults = .standard) -> Bool {
        let pending = defaults.bool(forKey: Keys.pendingSafeStart)
        defaults.set(false, forKey: Keys.pendingSafeStart)
        return pending
    }

    static func markRouteStartFinished(
        preferredMode: NetworkMode,
        usedSafeStart: Bool,
        defaults: UserDefaults = .standard
    ) {
        note(.routeStartFinished, preferredMode: preferredMode, defaults: defaults)
        let counts = LaunchDiaryPolicy.countsAsCleanEncryptedDNSLaunch(
            preferredMode: preferredMode,
            usedSafeStart: usedSafeStart,
            reachedRouteStartFinished: true
        )
        let next = LaunchDiaryPolicy.cleanLaunchCountAfter(
            current: defaults.integer(forKey: Keys.dnsCleanCount),
            countsThisLaunch: counts,
            resetBecauseSetupCrash: false
        )
        defaults.set(next, forKey: Keys.dnsCleanCount)
        if counts {
            // Encrypted DNS got all the way through. Whatever it failed at before
            // is no longer a run of failures.
            defaults.set(0, forKey: Keys.dnsSetupFailures)
        }
        defaults.set(false, forKey: Keys.inflight)
    }

    /// Readable text for the Settings share sheet. Never includes secrets.
    static func diagnosticText(
        build: String,
        extras: [String: String] = [:],
        defaults: UserDefaults = .standard
    ) -> String {
        var lines: [String] = [
            "PPSR VINCheck launch diary",
            "Build \(build)",
            "Encrypted DNS clean launches: \(defaults.integer(forKey: Keys.dnsCleanCount))",
            "Encrypted DNS experimental: \(LaunchDiaryPolicy.isEncryptedDNSExperimental(cleanLaunchCount: defaults.integer(forKey: Keys.dnsCleanCount)) ? "yes" : "no")",
            "Stored mode: \(storedMode(in: defaults).rawValue)",
            "Encrypted DNS setup failures: \(defaults.integer(forKey: Keys.dnsSetupFailures))",
            "Auto-pinned away from: \(autoPinnedAwayFrom(in: defaults)?.rawValue ?? "none")",
        ]
        for (key, value) in extras.sorted(by: { $0.key < $1.key }) {
            lines.append("\(key): \(value)")
        }
        lines.append("")
        lines.append("This launch:")
        let current = defaults.string(forKey: Keys.log) ?? ""
        lines.append(current.isEmpty ? "(empty)" : current)
        let trail = defaults.string(forKey: Keys.crashTrail) ?? ""
        if !trail.isEmpty {
            lines.append("")
            lines.append("Previous unfinished launch:")
            lines.append(trail)
        }
        lines.append("")
        lines.append(CrashRecorder.diagnosticText(defaults: defaults))
        return lines.joined(separator: "\n")
    }
}
