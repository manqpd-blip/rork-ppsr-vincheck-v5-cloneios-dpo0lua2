import Foundation
import Testing
@testable import PPSRVINCheckV2

struct ExitIPFailureStoreTests {
    @Test func looksLikeIPBanAfterTotalFailures() {
        let suite = "exit-ip-failure-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        ExitIPFailureStore.recordWave(
            ip: "1.2.3.4",
            countryCode: "SG",
            attempts: 5,
            failures: 5,
            defaults: defaults
        )
        let snap = ExitIPFailureStore.snapshot(for: "1.2.3.4", defaults: defaults)
        #expect(snap?.looksLikeIPBan == true)
        #expect(ExitIPFailureStore.banSuggestion(defaults: defaults)?.ip == "1.2.3.4")
    }

    @Test func partialFailuresDoNotLookLikeBan() {
        let suite = "exit-ip-failure-partial-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        ExitIPFailureStore.recordWave(
            ip: "5.6.7.8",
            countryCode: "AU",
            attempts: 10,
            failures: 9,
            defaults: defaults
        )
        #expect(ExitIPFailureStore.snapshot(for: "5.6.7.8", defaults: defaults)?.looksLikeIPBan == false)
        #expect(ExitIPFailureStore.banSuggestion(defaults: defaults) == nil)
    }

    @Test func australianTotalFailIsNotSuggestedAsBan() {
        let suite = "exit-ip-failure-au-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        ExitIPFailureStore.recordWave(
            ip: "9.9.9.9",
            countryCode: "AU",
            attempts: 5,
            failures: 5,
            defaults: defaults
        )
        #expect(ExitIPFailureStore.snapshot(for: "9.9.9.9", defaults: defaults)?.looksLikeIPBan == true)
        #expect(ExitIPFailureStore.banSuggestion(defaults: defaults) == nil)
    }
}
