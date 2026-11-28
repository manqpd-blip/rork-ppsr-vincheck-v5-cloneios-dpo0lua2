import Foundation
import Testing
@testable import PPSRVINCheckV2

struct LaunchDiaryTests {
    @Test func aKillDuringRouteStartIsAStartupDeath() {
        #expect(LaunchDiaryPolicy.diedDuringRouteSetup(wasInFlight: true, lastStage: .routeStartBegan))
        #expect(LaunchDiaryPolicy.diedDuringRouteSetup(wasInFlight: true, lastStage: .windowVisible))
        #expect(LaunchDiaryPolicy.diedDuringRouteSetup(wasInFlight: true, lastStage: .processStarted))
        #expect(LaunchDiaryPolicy.diedDuringRouteSetup(wasInFlight: true, lastStage: nil))
    }

    @Test func aFinishedLaunchIsNotACrashWhenTheAppIsSuspended() {
        #expect(!LaunchDiaryPolicy.diedDuringRouteSetup(wasInFlight: false, lastStage: .routeStartFinished))
        #expect(!LaunchDiaryPolicy.shouldSafeStart(diedDuringRouteSetup: false, preferredMode: .encryptedDNS))
    }

    @Test func safeStartOnlyFiresForModesThatBindTheLocalProxy() {
        #expect(LaunchDiaryPolicy.shouldSafeStart(diedDuringRouteSetup: true, preferredMode: .encryptedDNS))
        #expect(LaunchDiaryPolicy.shouldSafeStart(diedDuringRouteSetup: true, preferredMode: .socks5))
        #expect(!LaunchDiaryPolicy.shouldSafeStart(diedDuringRouteSetup: true, preferredMode: .direct))
        #expect(!LaunchDiaryPolicy.shouldSafeStart(diedDuringRouteSetup: true, preferredMode: .mullvad))
        #expect(!LaunchDiaryPolicy.shouldSafeStart(diedDuringRouteSetup: false, preferredMode: .encryptedDNS))
    }

    @Test func encryptedDNSStaysExperimentalUntilThreeCleanLaunches() {
        #expect(LaunchDiaryPolicy.isEncryptedDNSExperimental(cleanLaunchCount: 0))
        #expect(LaunchDiaryPolicy.isEncryptedDNSExperimental(cleanLaunchCount: 2))
        #expect(!LaunchDiaryPolicy.isEncryptedDNSExperimental(cleanLaunchCount: 3))
    }

    @Test func aSafeStartDoesNotCountAsACleanEncryptedDNSLaunch() {
        #expect(
            !LaunchDiaryPolicy.countsAsCleanEncryptedDNSLaunch(
                preferredMode: .encryptedDNS,
                usedSafeStart: true,
                reachedRouteStartFinished: true
            )
        )
        #expect(
            LaunchDiaryPolicy.countsAsCleanEncryptedDNSLaunch(
                preferredMode: .encryptedDNS,
                usedSafeStart: false,
                reachedRouteStartFinished: true
            )
        )
        #expect(
            !LaunchDiaryPolicy.countsAsCleanEncryptedDNSLaunch(
                preferredMode: .direct,
                usedSafeStart: false,
                reachedRouteStartFinished: true
            )
        )
    }

    @Test func aStartupCrashOnEncryptedDNSResetsTheCleanCount() {
        #expect(
            LaunchDiaryPolicy.cleanLaunchCountAfter(
                current: 2,
                countsThisLaunch: false,
                resetBecauseSetupCrash: true
            ) == 0
        )
        #expect(
            LaunchDiaryPolicy.cleanLaunchCountAfter(
                current: 2,
                countsThisLaunch: true,
                resetBecauseSetupCrash: false
            ) == 3
        )
    }

    @Test func routeStartIsNeverAllowedToBeTheFirstStage() {
        #expect(LaunchDiaryPolicy.routeStartFollowsWindow(windowVisibleIndex: 1, routeStartIndex: 2))
        #expect(!LaunchDiaryPolicy.routeStartFollowsWindow(windowVisibleIndex: 2, routeStartIndex: 1))
        #expect(!LaunchDiaryPolicy.routeStartFollowsWindow(windowVisibleIndex: -1, routeStartIndex: 0))
    }

    @Test func diaryRoundTripMarksACrashThenSafeStart() {
        let defaults = UserDefaults(suiteName: "launch-diary-tests-\(UUID().uuidString)")!
        defaults.set(NetworkMode.encryptedDNS.rawValue, forKey: LaunchDiaryStore.storedModeKey)

        LaunchDiaryStore.beginLaunch(defaults: defaults)
        LaunchDiaryStore.note(.windowVisible, preferredMode: .encryptedDNS, defaults: defaults)
        LaunchDiaryStore.note(.routeStartBegan, preferredMode: .encryptedDNS, defaults: defaults)
        // No markRouteStartFinished — the process died here.

        LaunchDiaryStore.beginLaunch(defaults: defaults)
        #expect(defaults.bool(forKey: "launch.diary.previousDied.v1"))
        #expect(LaunchDiaryStore.consumePendingSafeStart(defaults: defaults))
        #expect(defaults.integer(forKey: "launch.diary.dnsCleanCount.v1") == 0)
        #expect(!(defaults.string(forKey: "launch.diary.crashTrail.v1") ?? "").isEmpty)
    }

    @Test func aCleanEncryptedDNSLaunchClearsTheInFlightFlag() {
        let defaults = UserDefaults(suiteName: "launch-diary-clean-\(UUID().uuidString)")!
        defaults.set(NetworkMode.encryptedDNS.rawValue, forKey: LaunchDiaryStore.storedModeKey)

        LaunchDiaryStore.beginLaunch(defaults: defaults)
        LaunchDiaryStore.note(.windowVisible, preferredMode: .encryptedDNS, defaults: defaults)
        LaunchDiaryStore.note(.routeStartBegan, preferredMode: .encryptedDNS, defaults: defaults)
        LaunchDiaryStore.markRouteStartFinished(
            preferredMode: .encryptedDNS,
            usedSafeStart: false,
            defaults: defaults
        )

        #expect(!defaults.bool(forKey: "launch.diary.inflight.v1"))
        #expect(defaults.integer(forKey: "launch.diary.dnsCleanCount.v1") == 1)

        LaunchDiaryStore.beginLaunch(defaults: defaults)
        #expect(!LaunchDiaryStore.consumePendingSafeStart(defaults: defaults))
    }

    @Test func diagnosticsNeverIncludeAPassword() {
        let text = LaunchDiaryStore.diagnosticText(
            build: "8",
            extras: ["socks host": "proxy.example.com", "mode": "socks5"]
        )
        #expect(text.contains("PPSR VINCheck launch diary"))
        #expect(text.contains("Build 8"))
        #expect(!text.localizedCaseInsensitiveContains("password"))
        #expect(!text.localizedCaseInsensitiveContains("cvv"))
    }

    @Test func storedModeKeyMatchesTheNetworkController() {
        #expect(LaunchDiaryStore.storedModeKey == "network.mode.v1")
    }
}
