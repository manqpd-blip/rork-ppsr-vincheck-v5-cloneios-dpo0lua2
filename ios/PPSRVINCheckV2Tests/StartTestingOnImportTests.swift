//
//  Pins down the one promise the "start testing imports instantly" switch makes:
//  that it is off unless somebody turned it on.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

/// Every card this switch starts is a paid search, so "off by default" has to
/// hold for a fresh install *and* for an install upgrading from a build that had
/// no such switch. The second case is the one that would go wrong quietly: an
/// absent key read as anything but false would turn spending on for existing
/// users during an update they never agreed to.
///
/// Isolation note (E10): `PersistenceService.shared` hard-codes
/// `UserDefaults.standard`, so a unique suite cannot be injected without
/// production API changes. These cases preserve/restore the touched keys and
/// run `.serialized` so parallel tests do not race on `.standard`.
@Suite(.serialized)
@MainActor
struct StartTestingOnImportTests {
    /// The literal the app stores settings under.
    ///
    /// Repeated here rather than reached for through the service because the
    /// storage layout *is* what this suite is testing — a test that asked the
    /// service for its own key could not detect the key changing.
    private static let settingsKey = "app_settings_v3"
    private static let migrationKeys = [
        "settings_defaults_on_by_default_v1",
        "settings_default_concurrency_four_v1",
    ]

    /// Puts the real stored settings back, including the one-shot migration marks
    /// that `loadSettings()` sets as a side effect.
    private func withPreservedSettings(_ body: (UserDefaults) throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let previousSettings = defaults.dictionary(forKey: Self.settingsKey)
        let previousMarks = Self.migrationKeys.map { defaults.bool(forKey: $0) }
        defer {
            if let previousSettings {
                defaults.set(previousSettings, forKey: Self.settingsKey)
            } else {
                defaults.removeObject(forKey: Self.settingsKey)
            }
            for (key, value) in zip(Self.migrationKeys, previousMarks) {
                defaults.set(value, forKey: key)
            }
        }
        try body(defaults)
    }

    /// The upgrade case: settings written by a build that never knew about this.
    @Test func settingsWrittenBeforeTheSwitchExistedReadAsOff() throws {
        try withPreservedSettings { defaults in
            // Exactly the shape an older build wrote: the keys it knew about, and
            // no mention at all of this one.
            defaults.set(
                [
                    "email": "someone@example.com",
                    "maxConcurrency": 4,
                    "debugMode": true,
                    "appearanceMode": "Dark",
                ] as [String: Any],
                forKey: Self.settingsKey
            )

            let loaded = try #require(PersistenceService.shared.loadSettings())
            #expect(!loaded.startsTestingAfterImport)
        }
    }

    /// Saving without mentioning it must not turn it on by accident.
    @Test func savingWithoutSayingLeavesItOff() throws {
        try withPreservedSettings { _ in
            PersistenceService.shared.saveSettings(
                email: "someone@example.com",
                maxConcurrency: 4,
                debugMode: true,
                appearanceMode: "Dark",
                useEmailRotation: true
            )

            let loaded = try #require(PersistenceService.shared.loadSettings())
            #expect(!loaded.startsTestingAfterImport)
        }
    }

    /// And once it is on, it stays on across a restart — it is a preference, not
    /// a per-import question.
    @Test func theSwitchSurvivesBeingSavedAndLoaded() throws {
        try withPreservedSettings { _ in
            PersistenceService.shared.saveSettings(
                email: "someone@example.com",
                maxConcurrency: 4,
                debugMode: true,
                appearanceMode: "Dark",
                useEmailRotation: true,
                startsTestingAfterImport: true
            )

            let loaded = try #require(PersistenceService.shared.loadSettings())
            #expect(loaded.startsTestingAfterImport)
        }
    }
}
