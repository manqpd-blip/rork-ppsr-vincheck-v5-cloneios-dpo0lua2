import Foundation
import UIKit

/// The conditions a run happened under.
///
/// Attached to every run because a result without its conditions is not
/// evidence. "The session would not open" means one thing on Direct and
/// another on a SOCKS proxy that had silently fallen back, and nothing at all
/// without knowing which.
nonisolated struct PayWayRunConditions: Sendable, Codable, Equatable {
    let mode: String
    /// The route label as the app itself shows it, e.g. `SOCKS5 · 10.0.0.4`.
    let routeLabel: String
    let isStrict: Bool
    let isOnFallback: Bool
    let fallbackReason: String?
    let gate: String
    let dnsResolver: String
    let usesProxy: Bool
    let proxyPort: Int
    let appVersion: String
    let build: String
    let device: String
    let system: String
    /// The identity each pass presented, in pass order.
    let identities: [String]
    /// The identity the off-route comparison presented, when one was made.
    ///
    /// Named separately because it is a third fingerprint arriving at the
    /// payment endpoint from this device, and a report that lists two while
    /// three were used is not the record it claims to be.
    let comparisonIdentity: String?

    /// The conditions right now, for anything that has to stamp a run.
    ///
    /// Lives here rather than in the troubleshooter because a $Pay run needs
    /// exactly the same stamp: a payment report that cannot say which route
    /// carried it is an anecdote, not evidence.
    @MainActor
    static func current(identities: [String] = [], comparisonIdentity: String? = nil) -> PayWayRunConditions {
        let controller = NetworkController.shared
        let info = Bundle.main.infoDictionary
        return PayWayRunConditions(
            mode: controller.mode.displayName,
            routeLabel: controller.currentStamp.tag,
            isStrict: controller.isStrict,
            isOnFallback: controller.isOnFallback,
            fallbackReason: controller.fallbackReason,
            gate: controller.gate.detail,
            dnsResolver: controller.dnsResolver.name,
            usesProxy: !controller.webKitProxyConfigurations.isEmpty,
            proxyPort: Int(controller.proxyPort),
            appVersion: info?["CFBundleShortVersionString"] as? String ?? "unknown",
            build: info?["CFBundleVersion"] as? String ?? "unknown",
            device: deviceModel(),
            system: "iOS \(UIDevice.current.systemVersion)",
            identities: identities,
            comparisonIdentity: comparisonIdentity
        )
    }

    nonisolated static func deviceModel() -> String {
        var info = utsname()
        uname(&info)
        let model = withUnsafePointer(to: &info.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return model.isEmpty ? "unknown" : model
    }

    /// The conditions as export lines.
    var lines: [String] {
        var lines: [String] = [
            "mode: \(mode)",
            "route: \(routeLabel)",
            "strict: \(isStrict ? "on" : "off")",
            "fallen back: \(isOnFallback ? "yes" : "no")",
        ]
        if let fallbackReason, !fallbackReason.isEmpty {
            lines.append("fallback reason: \(fallbackReason)")
        }
        lines.append("gate: \(gate)")
        lines.append("dns resolver: \(dnsResolver)")
        lines.append("proxy: \(usesProxy ? "yes, 127.0.0.1:\(proxyPort)" : "no")")
        lines.append("app: \(appVersion) (\(build))")
        lines.append("device: \(device), \(system)")
        for (index, identity) in identities.enumerated() {
            lines.append("pass \(index + 1) identity: \(identity)")
        }
        if let comparisonIdentity, !comparisonIdentity.isEmpty {
            lines.append("off-route comparison identity: \(comparisonIdentity)")
        }
        return lines
    }
}

/// One finished troubleshooting run.
///
/// Kept so the next run can say "this was passing yesterday", which is often
/// the entire diagnosis. Only the newest run keeps its calls; the rest are
/// stripped to results and timings so the history cannot grow without bound.
nonisolated struct PayWayTroubleshootRun: Identifiable, Sendable, Codable, Equatable {
    let id: String
    let startedAt: Date
    let finishedAt: Date
    /// True when the user stopped the run before it finished.
    let didStop: Bool
    /// How many passes of the sequence actually ran.
    let passes: Int
    let conditions: PayWayRunConditions
    let checks: [PayWayCheck]

    /// Everything the run said, in order, before the passes were merged.
    ///
    /// Merging two passes into one answer is what makes the check list
    /// readable, and it is also what destroys the evidence that the two passes
    /// differed at all. This keeps the unmerged sequence beside the merged
    /// result. Optional in storage: a run filed before the trace existed
    /// genuinely has none, and must still load.
    let trace: [WayTraceLine]

    init(
        id: String = UUID().uuidString,
        startedAt: Date,
        finishedAt: Date,
        didStop: Bool,
        passes: Int,
        conditions: PayWayRunConditions,
        checks: [PayWayCheck],
        trace: [WayTraceLine] = []
    ) {
        self.id = id
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.didStop = didStop
        self.passes = passes
        self.conditions = conditions
        self.checks = checks
        self.trace = trace
    }

    private enum CodingKeys: String, CodingKey {
        case id, startedAt, finishedAt, didStop, passes, conditions, checks, trace
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        finishedAt = try container.decode(Date.self, forKey: .finishedAt)
        didStop = try container.decode(Bool.self, forKey: .didStop)
        passes = try container.decode(Int.self, forKey: .passes)
        conditions = try container.decode(PayWayRunConditions.self, forKey: .conditions)
        checks = try container.decode([PayWayCheck].self, forKey: .checks)
        trace = try container.decodeIfPresent([WayTraceLine].self, forKey: .trace) ?? []
    }

    func check(_ step: PayWayCheckStep) -> PayWayCheck? {
        checks.first { $0.step == step }
    }

    var passedCount: Int { checks.filter { $0.state.isPass }.count }
    var failedCount: Int { checks.filter { $0.state.isFailure }.count }
    var unreliableCount: Int { checks.filter { $0.state.isUnreliable }.count }

    /// A copy holding no calls, for the history beyond the newest run.
    ///
    /// The trace goes with them. It is prose rather than bodies, but it is a
    /// few hundred lines per run, and the question an older run is kept to
    /// answer — "was this passing yesterday?" — is answered by its results.
    func withoutEvidence() -> PayWayTroubleshootRun {
        PayWayTroubleshootRun(
            id: id,
            startedAt: startedAt,
            finishedAt: finishedAt,
            didStop: didStop,
            passes: passes,
            conditions: conditions,
            checks: checks.map { $0.withoutEvidence() },
            trace: []
        )
    }
}

/// The last few runs, kept on the device.
///
/// A `UserDefaults` store rather than a file for the same reason the launch
/// diary is one: it has to survive a crash mid-run without a write path of its
/// own, and it is small.
nonisolated enum PayWayTroubleshootHistory {
    private enum Keys {
        static let runs = "payway.troubleshoot.runs.v1"
    }

    /// The most runs kept. Older ones answer no question the newer ones do not.
    static let maximumRuns = 10

    /// The most the newest run's calls may take up on the device.
    ///
    /// The export is deliberately untruncated, but `UserDefaults` is not a
    /// place to put an unbounded number of response bodies. Past this the run
    /// is kept without its calls: the results, timings and comparisons —
    /// everything the *next* run needs to say "this was passing yesterday" —
    /// survive, and the full evidence is still in the report already in hand.
    static let maximumStoredBytes = 512 * 1024

    static func load(from defaults: UserDefaults = .standard) -> [PayWayTroubleshootRun] {
        guard let data = defaults.data(forKey: Keys.runs) else { return [] }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([PayWayTroubleshootRun].self, from: data)
        } catch {
            // A shape that has moved is not worth keeping, and must never stop
            // the screen from opening.
            defaults.removeObject(forKey: Keys.runs)
            return []
        }
    }

    /// Files a finished run, newest first, and prunes the rest.
    ///
    /// - Returns: the history as it now stands.
    @discardableResult
    static func record(
        _ run: PayWayTroubleshootRun,
        in defaults: UserDefaults = .standard
    ) -> [PayWayTroubleshootRun] {
        var runs = load(from: defaults)
        // The run that was newest keeps its results but loses its calls: two
        // full sets of bodies is the only part of this that could grow large.
        runs = runs.map { $0.withoutEvidence() }
        runs.insert(sizedForStorage(run), at: 0)
        if runs.count > maximumRuns {
            runs = Array(runs.prefix(maximumRuns))
        }
        save(runs, in: defaults)
        return runs
    }

    /// The run as it should be written down — whole if it fits, results-only if
    /// its bodies are too large to keep.
    private static func sizedForStorage(_ run: PayWayTroubleshootRun) -> PayWayTroubleshootRun {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let encoded = try? encoder.encode(run) else { return run.withoutEvidence() }
        return encoded.count <= maximumStoredBytes ? run : run.withoutEvidence()
    }

    /// Swaps a run already on file for an updated copy of itself.
    ///
    /// Used when a run gains its off-route comparison after it was first
    /// filed. Filing a second run for the same session would leave the history
    /// claiming the sequence was run twice as often as it was, and would make
    /// the next run's "this was passing yesterday" compare against a duplicate.
    ///
    /// - Returns: the history as it now stands.
    @discardableResult
    static func replace(
        _ id: String,
        with run: PayWayTroubleshootRun,
        in defaults: UserDefaults = .standard
    ) -> [PayWayTroubleshootRun] {
        var runs = load(from: defaults)
        guard let index = runs.firstIndex(where: { $0.id == id }) else {
            return record(run, in: defaults)
        }
        runs[index] = sizedForStorage(run)
        save(runs, in: defaults)
        return runs
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: Keys.runs)
    }

    private static func save(_ runs: [PayWayTroubleshootRun], in defaults: UserDefaults) {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            defaults.set(try encoder.encode(runs), forKey: Keys.runs)
        } catch {
            // Losing the history is a small loss; refusing to finish a run
            // because it could not be written down is a large one.
        }
    }

    /// How a step's fresh result compares with the runs already on file.
    ///
    /// - Parameters:
    ///   - step: the step being judged.
    ///   - state: what it said this time.
    ///   - history: the runs on file, newest first.
    static func change(
        for step: PayWayCheckStep,
        state: PayWayCheck.State,
        in history: [PayWayTroubleshootRun]
    ) -> PayWayCheckChange? {
        // A step that was never tested has not changed. Badging it would bury
        // the one step that actually moved under a column of marks for steps
        // nobody ran.
        guard !state.isSkip else { return nil }

        // Compared against the last run that actually *tested* this step, not
        // simply the last run. A step skipped because something earlier failed
        // says nothing about this step, and counting it as a previous result
        // makes a single recovery look like eleven separate changes.
        guard let previous = history.first(where: { $0.check(step)?.state.isSkip == false }),
              let previousCheck = previous.check(step) else { return nil }
        guard previousCheck.state != state else { return nil }

        let lastPassed = history.first {
            $0.check(step)?.state.isPass == true
        }
        return PayWayCheckChange(
            previousState: previousCheck.state,
            previousRunAt: previous.finishedAt,
            lastPassedAt: lastPassed?.finishedAt
        )
    }
}
