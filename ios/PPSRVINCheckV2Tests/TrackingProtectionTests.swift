import Foundation
import Testing
@testable import PPSRVINCheckV2

struct TrackingProtectionTests {
    private func rules(for level: TrackingProtectionLevel) throws -> [[String: Any]] {
        let json = try TrackingProtectionRuleBuilder.json(for: level)
        let data = Data(json.utf8)
        let parsed = try JSONSerialization.jsonObject(with: data)
        return parsed as? [[String: Any]] ?? []
    }

    private func triggers(in rules: [[String: Any]]) -> [[String: Any]] {
        rules.compactMap { $0["trigger"] as? [String: Any] }
    }

    private func actionTypes(in rules: [[String: Any]]) -> [String] {
        rules.compactMap { ($0["action"] as? [String: Any])?["type"] as? String }
    }

    // MARK: - Levels

    @Test func theLevelsEscalateInOrder() {
        #expect(!TrackingProtectionLevel.standard.blocksTrackers)
        #expect(TrackingProtectionLevel.trackers.blocksTrackers)
        #expect(!TrackingProtectionLevel.trackers.blocksFingerprints)
        #expect(TrackingProtectionLevel.fingerprints.blocksFingerprints)
        #expect(!TrackingProtectionLevel.fingerprints.stripsReferrers)
        #expect(TrackingProtectionLevel.maximum.stripsReferrers)
        #expect(TrackingProtectionLevel.maximum.blocksThirdPartyStorage)
    }

    @Test func maximumDropsBackOneStepAtATime() {
        #expect(TrackingProtectionLevel.maximum.droppedBack == .fingerprints)
        #expect(TrackingProtectionLevel.fingerprints.droppedBack == .trackers)
        #expect(TrackingProtectionLevel.trackers.droppedBack == .standard)
        #expect(TrackingProtectionLevel.standard.droppedBack == nil)
    }

    @Test func savedRawValuesStillDecode() {
        #expect(TrackingProtectionLevel(rawValue: "standard") == .standard)
        #expect(TrackingProtectionLevel(rawValue: "maximum") == .maximum)
        #expect(TrackingProtectionLevel(rawValue: "nonsense") == nil)
    }

    // MARK: - Rule JSON

    @Test func standardShipsNoBlockingRules() throws {
        #expect(try rules(for: .standard).isEmpty)
        #expect(try TrackingProtectionRuleBuilder.json(for: .standard) == "[]")
    }

    @Test func trackersBlocksTrackerHostsOnly() throws {
        let built = try rules(for: .trackers)
        #expect(built.count == Set(TrackingProtectionRuleBuilder.trackerDomains).count)
        #expect(Set(actionTypes(in: built)) == ["block"])
    }

    @Test func fingerprintsAddsTheFingerprintHosts() throws {
        let trackerCount = try rules(for: .trackers).count
        let built = try rules(for: .fingerprints)
        #expect(built.count > trackerCount)
        let filters = triggers(in: built).compactMap { $0["url-filter"] as? String }
        #expect(filters.contains(TrackingProtectionRuleBuilder.regex(for: "fingerprintjs.com")))
    }

    @Test func maximumAlsoBlocksThirdPartyStorage() throws {
        let built = try rules(for: .maximum)
        #expect(actionTypes(in: built).contains("block-cookies"))
    }

    @Test func everyRuleExemptsTheFirstPartyPPSRHost() throws {
        for level in TrackingProtectionLevel.allCases {
            for trigger in triggers(in: try rules(for: level)) {
                let unless = trigger["unless-domain"] as? [String] ?? []
                #expect(unless == TrackingProtectionRuleBuilder.firstPartyExceptions,
                        "\(level.rawValue) must never block the PPSR host itself")
            }
        }
    }

    @Test func everyRuleTargetsThirdPartyLoadsOnly() throws {
        for level in TrackingProtectionLevel.allCases {
            for trigger in triggers(in: try rules(for: level)) {
                let loadType = trigger["load-type"] as? [String] ?? []
                #expect(loadType == ["third-party"], "\(level.rawValue) must leave first-party loads alone")
            }
        }
    }

    @Test func domainDotsAreEscapedForTheFilterRegex() {
        #expect(TrackingProtectionRuleBuilder.regex(for: "google-analytics.com") == "google-analytics\\.com")
    }

    @Test func theRuleListsCarryNoDuplicateHosts() {
        let trackers = TrackingProtectionRuleBuilder.trackerDomains
        let fingerprints = TrackingProtectionRuleBuilder.fingerprintDomains
        #expect(Set(fingerprints).count == fingerprints.count, "fingerprint hosts should be listed once each")
        #expect(Set(trackers).intersection(Set(fingerprints)).isEmpty, "a host belongs to one list")
    }
}
