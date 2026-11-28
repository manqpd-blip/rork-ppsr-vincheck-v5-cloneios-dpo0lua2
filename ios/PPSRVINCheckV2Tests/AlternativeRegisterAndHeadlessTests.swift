//
//  Pins down the alternative-register verify routing and the BoatFacts
//  headless preference.
//
//  A card one register failed while the bank accepted the tokenise test is
//  never re-tested on the register that failed it. The other register gets
//  its say first, and the model-level rules here are what the routing rests
//  on: which register is "the other one", what a verify card's failed
//  register reads as, and what a second verdict on a verify-waiting card may
//  and may not do.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

@MainActor
struct AlternativeRegisterAndHeadlessTests {
    // MARK: - The other register

    @Test func theOtherRegisterIsAlwaysTheOneThatDidNotFail() {
        #expect(RegisterTest.ppsr.alternative == .boatFacts)
        #expect(RegisterTest.boatFacts.alternative == .ppsr)
        // And the mapping is its own inverse, so routing a card through two
        // hops lands where it started.
        #expect(RegisterTest.ppsr.alternative.alternative == .ppsr)
        #expect(RegisterTest.boatFacts.alternative.alternative == .boatFacts)
    }

    // MARK: - Which register failed a verify card

    private func ppsrFailedCard() -> TestCard {
        let card = TestCard(
            number: "4200000000000000",
            expiryMonth: "12",
            expiryYear: "29",
            cvv: "123"
        )
        card.recordResult(success: false, vin: "VIN", duration: 1, error: "Financial institution found")
        card.markNeedsPayWayVerify()
        return card
    }

    private func boatFactsDeclinedCard() -> TestCard {
        let card = TestCard(
            number: "4200000000000000",
            expiryMonth: "12",
            expiryYear: "29",
            cvv: "123"
        )
        let record = BoatFactsRecord(
            cardID: card.id,
            number: card.number,
            brand: card.brand.rawValue,
            hin: "AU-ABC12345A626",
            reference: BoatFactsRunner.makeReference(),
            outcome: .declined,
            detail: "The bank refused the charge.",
            milliseconds: 900
        )
        card.applyBoatFacts(record)
        card.markNeedsPayWayVerify()
        return card
    }

    @Test func aPPSRFailedVerifyCardReadsAsPPSRFailed() {
        let card = ppsrFailedCard()
        #expect(card.needsPayWayVerify)
        #expect(card.verifyFailedRegister == .ppsr)
        #expect(card.verifyFailedRegister?.alternative == .boatFacts)
    }

    @Test func aBoatFactsDeclinedVerifyCardReadsAsBoatFactsFailed() {
        let card = boatFactsDeclinedCard()
        #expect(card.needsPayWayVerify)
        #expect(card.verifyFailedRegister == .boatFacts)
        #expect(card.verifyFailedRegister?.alternative == .ppsr)
    }

    // MARK: - What a second verdict may do to a verify-waiting card

    /// A pass from the alternative register clears the verify question —
    /// `recordResult` does that itself — and the card is Working.
    @Test func aPPSRPassOnABoatFactsDeclinedVerifyCardReturnsItToWorking() {
        let card = boatFactsDeclinedCard()

        card.recordResult(success: true, vin: "VIN", duration: 1)

        #expect(card.status == .working)
        #expect(!card.needsPayWayVerify, "the pass is the same evidence a paid payment is")
    }

    /// The mirror: a paid BoatFacts report on a PPSR-failed verify card
    /// returns it to Working — `applyBoatFacts` writes that.
    @Test func aPaidBoatFactsReportOnAPPSRFailedVerifyCardReturnsItToWorking() {
        let card = ppsrFailedCard()

        let record = BoatFactsRecord(
            cardID: card.id,
            number: card.number,
            brand: card.brand.rawValue,
            hin: "AU-ABC12345A626",
            reference: BoatFactsRunner.makeReference(),
            outcome: .paid,
            detail: nil,
            milliseconds: 900
        )
        card.applyBoatFacts(record)

        #expect(card.status == .working)
        #expect(!card.needsPayWayVerify)
    }

    /// A fail from the alternative register is never the second register
    /// agreeing — the bank accepted this card at zero dollars, so the card is
    /// not written off here: it keeps its verify flag and stays in the list
    /// for the $20 payment.
    @Test func aSecondFailOnAVerifyCardNeverCertifiesItDead() {
        let card = boatFactsDeclinedCard()

        card.recordResult(success: false, vin: "VIN", duration: 1, error: "Financial institution found")

        #expect(card.needsPayWayVerify, "a contradicted card is only ever settled by the payment or the user")
        #expect(card.failSettlement == nil, "no fail settlement: the bank's acceptance is still the newest word")
    }

    // MARK: - The headless preference

    /// The literal the app stores settings under, repeated for the same
    /// reason `StartTestingOnImportTests` repeats it: the storage layout is
    /// what these tests are about.
    private static let settingsKey = "app_settings_v3"

    private func withPreservedSettings(_ body: (UserDefaults) throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let previousSettings = defaults.dictionary(forKey: Self.settingsKey)
        defer {
            if let previousSettings {
                defaults.set(previousSettings, forKey: Self.settingsKey)
            } else {
                defaults.removeObject(forKey: Self.settingsKey)
            }
        }
        try body(defaults)
    }

    /// Headful is the default: settings written before the switch existed
    /// read as visible runs, never as invisible ones.
    @Test func settingsWrittenBeforeHeadlessExistedReadAsHeadful() throws {
        try withPreservedSettings { defaults in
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
            #expect(!loaded.boatFactsHeadless)
        }
    }

    /// And the preference survives a save and a load — it is a choice about
    /// every future run, not a per-run question.
    @Test func theHeadlessSwitchSurvivesBeingSavedAndLoaded() throws {
        try withPreservedSettings { _ in
            PersistenceService.shared.saveSettings(
                email: "someone@example.com",
                maxConcurrency: 4,
                debugMode: true,
                appearanceMode: "Dark",
                useEmailRotation: true,
                boatFactsHeadless: true
            )

            let loaded = try #require(PersistenceService.shared.loadSettings())
            #expect(loaded.boatFactsHeadless)

            PersistenceService.shared.saveSettings(
                email: "someone@example.com",
                maxConcurrency: 4,
                debugMode: true,
                appearanceMode: "Dark",
                useEmailRotation: true,
                boatFactsHeadless: false
            )
            let cleared = try #require(PersistenceService.shared.loadSettings())
            #expect(!cleared.boatFactsHeadless)
        }
    }

    // MARK: - The page's email rule

    /// The sanitization the BoatFacts runner applies before every fill: no
    /// plus-addressing (the live page rejects it client-side), nothing
    /// outside the page's own pattern, and a fallback when nothing usable
    /// survives.
    @Test func sanitizedEmailStripsSubaddressTagsAndInvalidCharacters() {
        #expect(
            BoatFactsRunner.sanitizedEmail("someone+tag@example.com")
                == "someone@example.com"
        )
        #expect(
            BoatFactsRunner.sanitizedEmail("someone+tag@sub.example.com")
                == "someone@example.com",
            "the subaddress tag goes, the rest of the address stands"
        )
        #expect(
            BoatFactsRunner.sanitizedEmail("Someone Example")
                == BoatFactsRunner.fallbackEmail,
            "no @ at all: the fallback runs the report instead"
        )
        #expect(
            BoatFactsRunner.sanitizedEmail("someone@example.com")
                == "someone@example.com",
            "an already-clean address is left alone"
        )
    }
}
