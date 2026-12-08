//
//  Where the app's traffic leaves from, and how that answer is folded together.
//
//  The warning built on this is deliberately generous: it must not cry wolf when
//  one lookup is slow, and it must not go quiet when the location changes. Both
//  of those are decided by pure functions, which is what these tests pin down.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

// MARK: - Reading one source

struct ExitCountryProbeTests {
    private func data(_ object: [String: Any]) -> Data {
        // swiftlint:disable:next force_try
        try! JSONSerialization.data(withJSONObject: object)
    }

    /// Mullvad's check spells the country out and sends no code.
    @Test func mullvadAnswerIsRead() {
        let answer = ExitCountryGuard.Probe.mullvad.read(
            data(["ip": "203.0.113.9", "country": "Australia", "city": "Sydney"])
        )
        #expect(answer?.countryName == "Australia")
        #expect(answer?.ip == "203.0.113.9")
        #expect(answer?.isAustralia == true)
    }

    /// The other one sends a bare two-letter code and nothing else.
    @Test func countryCodeAnswerIsRead() {
        let answer = ExitCountryGuard.Probe.countryIs.read(
            data(["ip": "203.0.113.9", "country": "AU"])
        )
        #expect(answer?.countryCode == "AU")
        #expect(answer?.countryName.isEmpty == true)
        #expect(answer?.isAustralia == true)
    }

    /// A body that parses but names nowhere is not an answer.
    ///
    /// Reporting "leaving from ''" would be worse than admitting nothing came
    /// back, because the popup would then state a fact it does not have.
    @Test func anAnswerWithNoCountryIsRefused() {
        #expect(ExitCountryGuard.Probe.countryIs.read(data(["ip": "203.0.113.9"])) == nil)
        #expect(ExitCountryGuard.Probe.mullvad.read(Data("not json".utf8)) == nil)
    }

    @Test func lowercaseAndMixedCaseStillReadAsAustralia() {
        let byCode = ExitCountryAnswer(source: "x", countryName: "", countryCode: "au", ip: "1.1.1.1")
        let byName = ExitCountryAnswer(source: "x", countryName: "AUSTRALIA", countryCode: "", ip: "1.1.1.1")
        #expect(byCode.isAustralia)
        #expect(byName.isAustralia)
    }

    @Test func somewhereElseIsNotAustralia() {
        let answer = ExitCountryAnswer(source: "x", countryName: "Germany", countryCode: "DE", ip: "1.1.1.1")
        #expect(answer.isAustralia == false)
    }
}

// MARK: - Folding several sources into one verdict

struct ExitCountryReadingTests {
    private func answer(_ name: String, _ code: String, ip: String = "203.0.113.9", source: String = "a") -> ExitCountryAnswer {
        ExitCountryAnswer(source: source, countryName: name, countryCode: code, ip: ip)
    }

    @Test func nothingAnsweringIsUnknownRatherThanElsewhere() {
        let reading = ExitCountryReading.combine([])
        #expect(reading.verdict == .unknown)
        #expect(reading.isAustralia == false)
        #expect(reading.sources.isEmpty)
    }

    @Test func bothAgreeingOnAustraliaPasses() {
        let reading = ExitCountryReading.combine([
            answer("Australia", "", source: "am.i.mullvad.net"),
            answer("", "AU", source: "api.country.is")
        ])
        #expect(reading.verdict == .australia)
        #expect(reading.country == "Australia")
        #expect(reading.countryCode == "AU")
    }

    /// One source being down must not turn a good connection into an unknown.
    ///
    /// This is the whole reason there are two of them. A warning that fired
    /// every time one lookup was slow would be trained away within a day, and
    /// then it would not be there on the day it mattered.
    @Test func oneSourceAnsweringAustraliaIsEnough() {
        let reading = ExitCountryReading.combine([answer("Australia", "")])
        #expect(reading.verdict == .australia)
        #expect(reading.sources == ["a"])
    }

    /// Deliberately generous where they disagree, for the same reason.
    @Test func australiaWinsADisagreement() {
        let reading = ExitCountryReading.combine([
            answer("Germany", "DE", source: "one"),
            answer("Australia", "AU", source: "two")
        ])
        #expect(reading.verdict == .australia)
    }

    @Test func everyoneAnsweringElsewhereIsElsewhere() {
        let reading = ExitCountryReading.combine([
            answer("Germany", "DE", ip: "198.51.100.4", source: "one"),
            answer("", "DE", ip: "198.51.100.4", source: "two")
        ])
        #expect(reading.verdict == .elsewhere)
        #expect(reading.country == "Germany", "a spelled-out name is preferred over a bare code")
        #expect(reading.ip == "198.51.100.4")
    }

    /// The bare code is shown only when nobody sent a name.
    @Test func aBareCodeIsUsedWhenNoNameCameBack() {
        let reading = ExitCountryReading.combine([answer("", "SG")])
        #expect(reading.country == "SG")
        #expect(reading.locationLine.contains("SG"))
    }

    // MARK: What the user is told

    @Test func theWarningAlwaysCarriesTheHeadline() {
        let elsewhere = ExitCountryReading.combine([answer("Germany", "DE")])
        let unknown = ExitCountryReading.combine([])
        #expect(elsewhere.warningMessage.contains("PPSR reports FAIL with non Australian IPs"))
        #expect(unknown.warningMessage.contains("PPSR reports FAIL with non Australian IPs"))
    }

    /// "Somewhere else" and "could not tell" lead to the same warning but are
    /// never described as the same thing.
    @Test func unknownIsWordedAsUnknownNotAsAForeignCountry() {
        let unknown = ExitCountryReading.combine([])
        #expect(unknown.warningMessage.contains("could not work out"))
        #expect(unknown.sheetLine == "Could not tell")
        #expect(unknown.locationLine == "an unknown address")
    }

    @Test func theElsewhereWarningNamesWhereItActuallyIs() {
        let reading = ExitCountryReading.combine([answer("Germany", "DE", ip: "198.51.100.4")])
        #expect(reading.warningMessage.contains("Germany"))
        #expect(reading.warningMessage.contains("198.51.100.4"))
    }

    @Test func theLogLineExplainsAnOddRunLater() {
        let elsewhere = ExitCountryReading.combine([answer("Germany", "DE")])
        let unknown = ExitCountryReading.combine([])
        #expect(elsewhere.logLine.contains("non-Australian"))
        #expect(unknown.logLine.contains("no location check answered"))
    }

    // MARK: Silencing the warning

    /// Accepting one location must not silence the warning about another.
    ///
    /// Without the address in the signature, waving through a German exit would
    /// go on covering a Singaporean one for the rest of the two minutes.
    @Test func eachLocationHasItsOwnSignature() {
        let germany = ExitCountryReading.combine([answer("Germany", "DE", ip: "198.51.100.4")])
        let singapore = ExitCountryReading.combine([answer("Singapore", "SG", ip: "198.51.100.7")])
        let germanyAgain = ExitCountryReading.combine([answer("Germany", "DE", ip: "198.51.100.4")])
        #expect(germany.signature != singapore.signature)
        #expect(germany.signature == germanyAgain.signature)
    }

    /// A country that stays put but moves address counts as a new location.
    @Test func adifferentAddressInTheSameCountryIsANewSignature() {
        let first = ExitCountryReading.combine([answer("Germany", "DE", ip: "198.51.100.4")])
        let second = ExitCountryReading.combine([answer("Germany", "DE", ip: "198.51.100.9")])
        #expect(first.signature != second.signature)
    }

    /// Unknown and elsewhere never share a signature, so accepting one blank
    /// answer cannot silence a real foreign exit.
    @Test func unknownAndElsewhereNeverShareASignature() {
        let unknown = ExitCountryReading.combine([])
        let elsewhere = ExitCountryReading.combine([answer("Germany", "DE")])
        #expect(unknown.signature != elsewhere.signature)
    }
}

// MARK: - Whether the popup is shown

/// Isolation note (E10): `ExitCountryGuard` has no injectable store — acceptance
/// lives only in the `.shared` singleton's in-memory fields. A unique
/// `UserDefaults` suite cannot help. These cases clear acceptance at the start
/// of each test and run `.serialized` so parallel siblings cannot clobber the
/// signature under test.
@Suite(.serialized)
@MainActor
struct ExitCountryGuardWarningTests {
    private func reading(_ verdict: ExitCountryVerdict, ip: String = "198.51.100.4") -> ExitCountryReading {
        ExitCountryReading(
            verdict: verdict,
            country: verdict == .australia ? "Australia" : "Germany",
            countryCode: verdict == .australia ? "AU" : "DE",
            ip: ip,
            sources: ["a"],
            timestamp: Date()
        )
    }

    /// An Australian exit is never warned about, accepted or not.
    @Test func australiaIsNeverWarnedAbout() {
        let service = ExitCountryGuard.shared
        service.clearAcceptance()
        #expect(service.needsWarning(reading(.australia)) == false)
    }

    @Test func aForeignExitIsWarnedAboutUntilItIsAccepted() {
        let service = ExitCountryGuard.shared
        service.clearAcceptance()

        let germany = reading(.elsewhere)
        #expect(service.needsWarning(germany))

        service.accept(germany)
        #expect(service.needsWarning(germany) == false, "Continue Anyway is remembered")

        // Moving somewhere else asks again, because the user only agreed to the
        // place they were actually shown.
        let singapore = reading(.elsewhere, ip: "198.51.100.9")
        #expect(service.needsWarning(singapore))

        service.clearAcceptance()
        #expect(service.needsWarning(germany), "clearing puts the warning back")
    }

    /// An unknown location is warned about exactly like a foreign one.
    @Test func unknownIsWarnedAboutTheSameWay() {
        let service = ExitCountryGuard.shared
        service.clearAcceptance()
        #expect(service.needsWarning(reading(.unknown, ip: "")))
    }
}
