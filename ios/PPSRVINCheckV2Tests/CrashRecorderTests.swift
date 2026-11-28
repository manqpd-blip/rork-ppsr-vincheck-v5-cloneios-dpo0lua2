import Foundation
import Testing
@testable import PPSRVINCheckV2

struct CrashRecorderTests {

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "crash-recorder-tests-\(UUID().uuidString)")!
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crash-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Surviving the restart

    /// The whole point: a report written by a dying process must still be there
    /// when the next one starts.
    @Test func aReportWrittenByADyingProcessIsFoundOnTheNextLaunch() throws {
        let directory = try makeDirectory()
        let defaults = makeDefaults()
        let pending = CrashRecorder.pendingURL(directory: directory)

        // Exactly what the signal handler writes.
        try "kind=SIGSEGV\ndetail=SIGSEGV\nwhere=starting route encryptedDNS\n"
            .write(to: pending, atomically: true, encoding: .utf8)

        let recovered = CrashRecorder.recoverPendingReport(directory: directory, defaults: defaults)
        let report = try #require(recovered)
        #expect(report.kind == "SIGSEGV")
        #expect(report.breadcrumb == "starting route encryptedDNS")
        #expect(report.headline == "SIGSEGV while starting route encryptedDNS")

        // Stored for Settings, and the pending file is consumed so one crash is
        // never reported twice.
        #expect(CrashRecorder.reports(defaults: defaults).count == 1)
        #expect(!FileManager.default.fileExists(atPath: pending.path))
        #expect(CrashRecorder.recoverPendingReport(directory: directory, defaults: defaults) == nil)
    }

    @Test func aCleanRunRecoversNothing() throws {
        let directory = try makeDirectory()
        let defaults = makeDefaults()
        #expect(CrashRecorder.recoverPendingReport(directory: directory, defaults: defaults) == nil)
        #expect(CrashRecorder.reports(defaults: defaults).isEmpty)
    }

    @Test func onlyTheMostRecentReportsAreKept() {
        let defaults = makeDefaults()
        let many = (0..<12).map { index in
            CrashReport(
                recordedAt: Date(timeIntervalSince1970: TimeInterval(index)),
                kind: "SIGABRT \(index)",
                detail: "SIGABRT \(index)",
                breadcrumb: "step \(index)"
            )
        }
        CrashRecorder.save(Array(many.prefix(CrashRecorder.maximumReports)), defaults: defaults)
        #expect(CrashRecorder.reports(defaults: defaults).count == CrashRecorder.maximumReports)
    }

    @Test func aTruncatedReportIsIgnoredRatherThanShownAsBlank() {
        // A process killed mid-write can leave anything behind.
        #expect(CrashRecorder.parse("", recordedAt: Date()) == nil)
        #expect(CrashRecorder.parse("where=only a breadcrumb", recordedAt: Date()) == nil)
        #expect(CrashRecorder.parse("kind=", recordedAt: Date()) == nil)

        let partial = CrashRecorder.parse("kind=SIGBUS", recordedAt: Date())
        #expect(partial?.kind == "SIGBUS")
        #expect(partial?.breadcrumb == "")
    }

    // MARK: - Nothing card-shaped ever reaches a report

    /// Reports are kept across launches and handed to other people, so the same
    /// rule the card history uses applies here.
    @Test func aCrashReportKeepsItsTextExactlyAsItArrived() {
        let recovered = CrashRecorder.parse(
            "kind=SIGABRT\ndetail=failed submitting 4111111111111111\nwhere=tokenising 5555555555554444\n",
            recordedAt: Date()
        )
        #expect(recovered?.detail == "failed submitting 4111111111111111")
        #expect(recovered?.breadcrumb == "tokenising 5555555555554444")
        #expect(recovered?.detail.contains("\u{2022}") == false)
        #expect(recovered?.breadcrumb.contains("\u{2022}") == false)
    }

    /// The rewriting used to mangle these too, which is why it is gone.
    @Test func portsCodesTimingsAndLongReferencesAllSurvive() {
        let recovered = CrashRecorder.parse(
            "kind=SIGSEGV\ndetail=bound port 49213, resolved in 84ms\nwhere=ref 900000123456789\n",
            recordedAt: Date()
        )
        #expect(recovered?.kind == "SIGSEGV")
        #expect(recovered?.detail == "bound port 49213, resolved in 84ms")
        #expect(recovered?.breadcrumb == "ref 900000123456789")
    }

    @Test func theDiagnosticBlockNamesEveryStoredCrash() {
        let defaults = makeDefaults()
        #expect(CrashRecorder.diagnosticText(defaults: defaults) == "Crash reports: none")

        CrashRecorder.save(
            [
                CrashReport(
                    recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    kind: "SIGSEGV",
                    detail: "SIGSEGV",
                    breadcrumb: "changing route to encryptedDNS"
                )
            ],
            defaults: defaults
        )
        let text = CrashRecorder.diagnosticText(defaults: defaults)
        #expect(text.contains("SIGSEGV"))
        #expect(text.contains("changing route to encryptedDNS"))
    }
}

/// The rules that decide when the app takes itself off a mode that keeps
/// killing it, and when a launch is allowed to be called clean.
struct EncryptedDNSRecoveryTests {

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "dns-recovery-tests-\(UUID().uuidString)")!
    }

    @Test func oneFailureIsAllowedButTwoIsAPattern() {
        #expect(!LaunchDiaryPolicy.shouldPinToDirect(setupFailures: 0))
        #expect(!LaunchDiaryPolicy.shouldPinToDirect(setupFailures: 1))
        #expect(LaunchDiaryPolicy.shouldPinToDirect(setupFailures: 2))
        #expect(LaunchDiaryPolicy.shouldPinToDirect(setupFailures: 7))
    }

    @Test func onlyEncryptedDNSDeathsCountTowardsThePin() {
        #expect(LaunchDiaryPolicy.setupFailureCountAfter(current: 1, diedOnEncryptedDNS: true) == 2)
        #expect(LaunchDiaryPolicy.setupFailureCountAfter(current: 1, diedOnEncryptedDNS: false) == 1)
    }

    /// The fault that made this crash survive every previous fix: the launch was
    /// ticked off as finished before the route work happened, so a death a
    /// second later looked like a healthy run and nothing ever recovered.
    @Test func aDeathDuringRouteSetupIsAFailureNotACleanLaunch() {
        let defaults = makeDefaults()
        defaults.set(NetworkMode.encryptedDNS.rawValue, forKey: LaunchDiaryStore.storedModeKey)

        LaunchDiaryStore.beginLaunch(defaults: defaults)
        LaunchDiaryStore.note(.windowVisible, preferredMode: .encryptedDNS, defaults: defaults)
        LaunchDiaryStore.note(.routeStartBegan, preferredMode: .encryptedDNS, defaults: defaults)
        // Died here — `markRouteStartFinished` is never reached.

        LaunchDiaryStore.beginLaunch(defaults: defaults)
        #expect(LaunchDiaryStore.consumePendingSafeStart(defaults: defaults))
        #expect(LaunchDiaryStore.encryptedDNSSetupFailures(in: defaults) == 1)
        #expect(LaunchDiaryStore.autoPinnedAwayFrom(in: defaults) == nil)
    }

    @Test func twoFailuresInARowMoveTheAppOntoDirectAndSaySo() {
        let defaults = makeDefaults()
        defaults.set(NetworkMode.encryptedDNS.rawValue, forKey: LaunchDiaryStore.storedModeKey)

        // First death.
        LaunchDiaryStore.beginLaunch(defaults: defaults)
        LaunchDiaryStore.note(.routeStartBegan, preferredMode: .encryptedDNS, defaults: defaults)

        // Second launch, safe-starts, dies again.
        LaunchDiaryStore.beginLaunch(defaults: defaults)
        LaunchDiaryStore.note(.routeStartBegan, preferredMode: .encryptedDNS, defaults: defaults)

        // Third launch opens on Direct, and owns up to it.
        LaunchDiaryStore.beginLaunch(defaults: defaults)
        #expect(LaunchDiaryStore.storedMode(in: defaults) == .direct)
        #expect(LaunchDiaryStore.autoPinnedAwayFrom(in: defaults) == .encryptedDNS)
        #expect(LaunchDiaryStore.encryptedDNSSetupFailures(in: defaults) == 2)
    }

    @Test func answeringTheNoticeClearsItAndTheFailureRun() {
        let defaults = makeDefaults()
        defaults.set(NetworkMode.encryptedDNS.rawValue, forKey: LaunchDiaryStore.storedModeKey)
        LaunchDiaryStore.beginLaunch(defaults: defaults)
        LaunchDiaryStore.note(.routeStartBegan, preferredMode: .encryptedDNS, defaults: defaults)
        LaunchDiaryStore.beginLaunch(defaults: defaults)
        LaunchDiaryStore.note(.routeStartBegan, preferredMode: .encryptedDNS, defaults: defaults)
        LaunchDiaryStore.beginLaunch(defaults: defaults)
        #expect(LaunchDiaryStore.autoPinnedAwayFrom(in: defaults) == .encryptedDNS)

        LaunchDiaryStore.clearAutoPinNotice(defaults: defaults)
        #expect(LaunchDiaryStore.autoPinnedAwayFrom(in: defaults) == nil)
        #expect(LaunchDiaryStore.encryptedDNSSetupFailures(in: defaults) == 0)
    }

    @Test func aLaunchThatGetsAllTheWayThroughClearsTheFailureRun() {
        let defaults = makeDefaults()
        defaults.set(NetworkMode.encryptedDNS.rawValue, forKey: LaunchDiaryStore.storedModeKey)

        LaunchDiaryStore.beginLaunch(defaults: defaults)
        LaunchDiaryStore.note(.routeStartBegan, preferredMode: .encryptedDNS, defaults: defaults)
        LaunchDiaryStore.beginLaunch(defaults: defaults)
        #expect(LaunchDiaryStore.encryptedDNSSetupFailures(in: defaults) == 1)

        LaunchDiaryStore.markRouteStartFinished(
            preferredMode: .encryptedDNS,
            usedSafeStart: false,
            defaults: defaults
        )
        #expect(LaunchDiaryStore.encryptedDNSSetupFailures(in: defaults) == 0)
        #expect(!defaults.bool(forKey: "launch.diary.inflight.v1"))
    }

    /// Dying because the user flipped the switch used to leave no trace at all:
    /// the launch was already marked finished, so nothing was in flight.
    @Test func aCrashWhileChangingModeTriggersTheSameRecovery() {
        let defaults = makeDefaults()
        defaults.set(NetworkMode.direct.rawValue, forKey: LaunchDiaryStore.storedModeKey)

        LaunchDiaryStore.beginLaunch(defaults: defaults)
        LaunchDiaryStore.markRouteStartFinished(
            preferredMode: .direct,
            usedSafeStart: false,
            defaults: defaults
        )
        #expect(!defaults.bool(forKey: "launch.diary.inflight.v1"))

        // The user picks Encrypted DNS. The controller persists the mode first.
        defaults.set(NetworkMode.encryptedDNS.rawValue, forKey: LaunchDiaryStore.storedModeKey)
        LaunchDiaryStore.beginRouteChange(to: .encryptedDNS, defaults: defaults)
        #expect(defaults.bool(forKey: "launch.diary.inflight.v1"))
        // Died here, a second after the switch.

        LaunchDiaryStore.beginLaunch(defaults: defaults)
        #expect(LaunchDiaryStore.consumePendingSafeStart(defaults: defaults))
        #expect(LaunchDiaryStore.encryptedDNSSetupFailures(in: defaults) == 1)
    }

    @Test func aRouteChangeThatSurvivesClearsTheInFlightMark() {
        let defaults = makeDefaults()
        defaults.set(NetworkMode.encryptedDNS.rawValue, forKey: LaunchDiaryStore.storedModeKey)
        LaunchDiaryStore.beginRouteChange(to: .encryptedDNS, defaults: defaults)
        LaunchDiaryStore.markRouteChangeFinished(preferredMode: .encryptedDNS, defaults: defaults)

        #expect(!defaults.bool(forKey: "launch.diary.inflight.v1"))
        LaunchDiaryStore.beginLaunch(defaults: defaults)
        #expect(!LaunchDiaryStore.consumePendingSafeStart(defaults: defaults))
    }

    /// A mode change is not a launch, so it must not shorten the experimental
    /// tag's three-clean-launch requirement.
    @Test func aRouteChangeDoesNotCountAsACleanLaunch() {
        let defaults = makeDefaults()
        defaults.set(NetworkMode.encryptedDNS.rawValue, forKey: LaunchDiaryStore.storedModeKey)
        LaunchDiaryStore.beginRouteChange(to: .encryptedDNS, defaults: defaults)
        LaunchDiaryStore.markRouteChangeFinished(preferredMode: .encryptedDNS, defaults: defaults)
        #expect(defaults.integer(forKey: "launch.diary.dnsCleanCount.v1") == 0)
    }
}
