//
//  Pins down the promise "fresh session every report" makes about its default:
//  on for a genuinely new install, off for one that ran an earlier build —
//  and an explicit choice always survives a restart.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

/// The default is resolved once per install and remembered, so the interesting
/// cases are the two first-launch shapes (old data present or not) and the
/// round trip of an explicit choice.
///
/// Isolation note (E10): `PersistenceService.shared` hard-codes
/// `UserDefaults.standard`, so a unique suite cannot be injected without
/// production API changes. These cases preserve/restore the touched keys and
/// run `.serialized` so parallel tests do not race on `.standard`.
@Suite(.serialized)
@MainActor
struct FreshSessionPerReportTests {
    /// The literals the app stores under, repeated here because the storage
    /// layout *is* what this suite is testing.
    private static let settingsKey = "app_settings_v3"
    private static let cardsKey = "saved_cards_v2"
    private static let defaultKey = "run.freshsession.default.v1"

    /// Puts the real stored settings, the card marker, and the resolved default
    /// back after each test.
    private func withPreservedState(_ body: (UserDefaults) throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let previousSettings = defaults.dictionary(forKey: Self.settingsKey)
        let previousCards = defaults.data(forKey: Self.cardsKey)
        let previousDefault = defaults.object(forKey: Self.defaultKey)
        defer {
            if let previousSettings {
                defaults.set(previousSettings, forKey: Self.settingsKey)
            } else {
                defaults.removeObject(forKey: Self.settingsKey)
            }
            if let previousCards {
                defaults.set(previousCards, forKey: Self.cardsKey)
            } else {
                defaults.removeObject(forKey: Self.cardsKey)
            }
            if let previousDefault {
                defaults.set(previousDefault, forKey: Self.defaultKey)
            } else {
                defaults.removeObject(forKey: Self.defaultKey)
            }
        }
        try body(defaults)
    }

    /// The upgrade case: settings written by a build that never knew about the
    /// switch, on an install with cards already saved. An update must not change
    /// how existing runs behave — off.
    @Test func upgradeFromEarlierBuildReadsAsOff() throws {
        try withPreservedState { defaults in
            defaults.set(Data([0x01]), forKey: Self.cardsKey)
            defaults.removeObject(forKey: Self.defaultKey)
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
            #expect(!loaded.freshSessionPerReport)
        }
    }

    /// A saved choice is honoured across a restart either way — it is a
    /// preference, not a per-run question.
    @Test func explicitChoiceSurvivesSaveAndLoad() throws {
        try withPreservedState { _ in
            PersistenceService.shared.saveSettings(
                email: "someone@example.com",
                maxConcurrency: 4,
                debugMode: true,
                appearanceMode: "Dark",
                useEmailRotation: true,
                freshSessionPerReport: true
            )
            let saved = try #require(PersistenceService.shared.loadSettings())
            #expect(saved.freshSessionPerReport)

            PersistenceService.shared.saveSettings(
                email: "someone@example.com",
                maxConcurrency: 4,
                debugMode: true,
                appearanceMode: "Dark",
                useEmailRotation: true,
                freshSessionPerReport: false
            )
            let cleared = try #require(PersistenceService.shared.loadSettings())
            #expect(!cleared.freshSessionPerReport)
        }
    }

    /// The resolution is one-shot: once recorded, it answers instead of the
    /// install-data probe, so data arriving or leaving later never re-answers
    /// a question that was already settled.
    @Test func resolutionIsRememberedNotReasked() throws {
        try withPreservedState { defaults in
            defaults.set(true, forKey: Self.defaultKey)
            // Old-shape settings plus card data would read off by the probe;
            // the recorded default wins instead.
            defaults.set(Data([0x01]), forKey: Self.cardsKey)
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
            #expect(loaded.freshSessionPerReport)
        }
    }
}
