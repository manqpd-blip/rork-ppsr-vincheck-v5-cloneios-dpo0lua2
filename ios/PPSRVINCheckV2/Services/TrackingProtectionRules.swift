import Foundation
import WebKit

/// Builds Safari content-blocker JSON for a protection level.
///
/// First-party PPSR loads are never blocked. Lists are curated well-known
/// tracker, ad, and fingerprinting hosts — not a claim that this is Brave or
/// Firefox, and not a fake fingerprint.
nonisolated enum TrackingProtectionRuleBuilder {
    /// Hosts that must keep loading even when a list would otherwise match.
    static let firstPartyExceptions: [String] = ["*ppsr.gov.au"]

    static let trackerDomains: [String] = [
        "doubleclick.net",
        "googleadservices.com",
        "googlesyndication.com",
        "google-analytics.com",
        "googletagservices.com",
        "adservice.google.com",
        "pagead2.googlesyndication.com",
        "adsense.com",
        "facebook.net",
        "connect.facebook.net",
        "analytics.tiktok.com",
        "ads-twitter.com",
        "static.ads-twitter.com",
        "ads.twitter.com",
        "scorecardresearch.com",
        "quantserve.com",
        "criteo.com",
        "criteo.net",
        "adnxs.com",
        "rubiconproject.com",
        "pubmatic.com",
        "openx.net",
        "casalemedia.com",
        "indexww.com",
        "smartadserver.com",
        "taboola.com",
        "outbrain.com",
        "mgid.com",
        "revcontent.com",
        "33across.com",
        "adform.net",
        "adition.com",
        "advertising.com",
        "amazon-adsystem.com",
        "media.net",
        "yieldmo.com",
        "sharethrough.com",
        "teads.tv",
        "spotxchange.com",
        "contextweb.com",
        "bidswitch.net",
        "moatads.com",
        "serving-sys.com",
        "2mdn.net",
        "ads.yahoo.com",
        "analytics.yahoo.com",
        "adtechus.com",
        "bluekai.com",
        "krxd.net",
        "everesttech.net",
        "demdex.net",
        "omtrdc.net",
        "hotjar.com",
        "hotjar.io",
        "fullstory.com",
        "mouseflow.com",
        "crazyegg.com",
        "heapanalytics.com",
        "mixpanel.com",
        "amplitude.com",
        "segment.io",
        "segment.com",
        "clarity.ms",
        "bat.bing.com",
        "ads.linkedin.com",
        "snap.licdn.com",
        "sc-static.net",
        "tr.snapchat.com",
        "ct.pinterest.com",
        "alb.reddit.com",
        "newrelic.com",
        "nr-data.net",
        "chartbeat.com",
        "chartbeat.net",
        "parse.ly",
        "parsely.com",
        "outbrainimg.com",
    ]

    static let fingerprintDomains: [String] = [
        "fingerprintjs.com",
        "fingerprint.com",
        "fpjs.io",
        "openfpcdn.io",
        "clientjs.org",
        "iovation.com",
        "threatmetrix.com",
        "online-metrix.net",
        "siftscience.com",
        "sift.com",
        "perimeterx.net",
        "px-cdn.net",
        "px-client.net",
        "pxchk.net",
        "datadome.co",
        "datadome.net",
        "kasada.io",
        "k-cdn.net",
        "maxmind.com",
        "deviceinf.com",
        "creepjs.com",
        "cdn.justuno.com",
        "imp.control.kochava.com",
        "aa.online-metrix.net",
        "h.online-metrix.net",
        "scripts.simpleanalyticscdn.com",
        "api.ipify.org",
        "api64.ipify.org",
        "pro.ip-api.com",
        "ipapi.co",
        "ipinfo.io",
        "browserleaks.com",
        "amiunique.org",
        "coveryourtracks.eff.org",
    ]

    static func json(for level: TrackingProtectionLevel) throws -> String {
        var rules: [[String: Any]] = []
        if level.blocksTrackers {
            for domain in unique(trackerDomains) {
                rules.append(blockRule(domain: domain))
            }
        }
        if level.blocksFingerprints {
            for domain in unique(fingerprintDomains) {
                rules.append(blockRule(domain: domain))
            }
        }
        if level.blocksThirdPartyStorage {
            rules.append([
                "trigger": [
                    "url-filter": ".*",
                    "load-type": ["third-party"],
                    "unless-domain": firstPartyExceptions,
                ] as [String: Any],
                "action": ["type": "block-cookies"],
            ])
        }
        let data = try JSONSerialization.data(withJSONObject: rules, options: [])
        guard let json = String(data: data, encoding: .utf8) else {
            throw TrackingProtectionRuleError.encodingFailed
        }
        return json
    }

    static func blockRule(domain: String) -> [String: Any] {
        [
            "trigger": [
                "url-filter": regex(for: domain),
                "load-type": ["third-party"],
                "unless-domain": firstPartyExceptions,
            ] as [String: Any],
            "action": ["type": "block"],
        ]
    }

    static func regex(for domain: String) -> String {
        let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
        return escaped
    }

    private static func unique(_ domains: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for domain in domains where seen.insert(domain).inserted {
            result.append(domain)
        }
        return result
    }
}

nonisolated enum TrackingProtectionRuleError: Error {
    case encodingFailed
}

/// Compiles and caches content-blocker lists per protection level.
@MainActor
final class TrackingProtectionRuleStore {
    static let shared = TrackingProtectionRuleStore()

    private var cache: [TrackingProtectionLevel: WKContentRuleList] = [:]
    private var compileTask: Task<Void, Never>?

    private init() {}

    func startCompiling() {
        guard compileTask == nil else { return }
        compileTask = Task { await compileAll() }
    }

    func prepare() async {
        startCompiling()
        await compileTask?.value
    }

    func ruleList(for level: TrackingProtectionLevel) async -> WKContentRuleList? {
        await prepare()
        return cache[level]
    }

    func cachedList(for level: TrackingProtectionLevel) -> WKContentRuleList? {
        cache[level]
    }

    private func compileAll() async {
        for level in TrackingProtectionLevel.allCases where level != .standard {
            if let list = await compile(level) {
                cache[level] = list
            }
        }
    }

    private func compile(_ level: TrackingProtectionLevel) async -> WKContentRuleList? {
        let identifier = "ppsr.privacy.\(level.rawValue).v1"
        let json: String
        do {
            json = try TrackingProtectionRuleBuilder.json(for: level)
        } catch {
            return nil
        }
        guard json != "[]" else { return nil }

        return await withCheckedContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: json
            ) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }
}
