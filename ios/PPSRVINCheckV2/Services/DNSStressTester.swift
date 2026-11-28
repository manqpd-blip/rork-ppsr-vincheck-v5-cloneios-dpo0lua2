import Foundation
import Observation

/// Runs the encrypted route over and over and reports what happened each time.
///
/// A route that works once has proven very little. The crash this exists to
/// disprove needed a particular arrival shape and a particular moment, so a
/// single green check was exactly the evidence that kept saying everything was
/// fine. This runs the whole path — DoH lookup, local proxy handshake, real
/// upstream connection — many times over, rotating deliberately awkward
/// delivery shapes through it, and reports every cycle individually.
@MainActor
@Observable
final class DNSStressTester {

    /// One complete pass: a name resolved, then a connection opened through
    /// the local proxy in one particular delivery shape.
    struct Cycle: Identifiable, Sendable {
        let id = UUID()
        let index: Int
        let pattern: SocksWritePattern
        let hostname: String
        let isPass: Bool
        let headline: String
        let detail: String?
        let resolveMs: Int?
        let handshakeMs: Int?

        var totalMs: Int { (resolveMs ?? 0) + (handshakeMs ?? 0) }
    }

    struct Verdict: Sendable {
        let passed: Int
        let total: Int
        let slowestMs: Int
        let medianMs: Int
        let wasStopped: Bool

        var isClean: Bool { total > 0 && passed == total }

        var headline: String {
            guard total > 0 else { return "Nothing ran" }
            if isClean {
                return "\(passed) of \(total) cycles passed"
            }
            return "\(total - passed) of \(total) cycles failed"
        }

        var advice: String {
            guard total > 0 else {
                return "The test did not complete a single cycle. Check that Encrypted DNS is the selected mode."
            }
            if isClean {
                let stopped = wasStopped ? " Stopped early, so this covers only the cycles shown." : ""
                return "Every delivery shape completed, including the split and byte-by-byte ones that caused the original crash. Slowest cycle \(slowestMs)ms, typical \(medianMs)ms. The route is safe to leave on.\(stopped)"
            }
            return "At least one cycle did not complete. The failures below name the step that stopped — a resolver that did not answer is a network problem, a handshake that did not finish is a routing problem."
        }
    }

    /// Hostnames rotated through the cycles.
    ///
    /// Deliberately more than one: asking for the same name repeatedly would be
    /// answered from a cache after the first cycle, which would prove the cache
    /// works rather than the route does.
    private static let targets: [String] = [
        PPSREndpoint.host,
        "www.payway.com.au",
        "api.payadvantage.com.au",
        "www.cloudflare.com",
    ]

    private(set) var cycles: [Cycle] = []
    private(set) var isRunning: Bool = false
    private(set) var plannedCount: Int = 0
    private(set) var verdict: Verdict?
    private(set) var blockedReason: String?

    private var task: Task<Void, Never>?
    private var wasStopped: Bool = false

    /// Which run is the current one.
    ///
    /// A cancelled task does not stop instantly — it is suspended inside a
    /// cycle and only notices when that cycle returns. Without this, the
    /// previous run would come back to life after the next one had started,
    /// append its stale cycle and score a run it was never part of.
    private var generation: Int = 0

    var completedCount: Int { cycles.count }

    var progress: Double {
        guard plannedCount > 0 else { return 0 }
        return min(1, Double(cycles.count) / Double(plannedCount))
    }

    var passedCount: Int { cycles.filter(\.isPass).count }
    var failedCount: Int { cycles.filter { !$0.isPass }.count }

    /// Starts a run. Safe to call while one is going: the existing run is
    /// cancelled first, so the screen can never show two runs interleaved.
    func start(cycles count: Int, network: NetworkController) {
        task?.cancel()
        generation &+= 1
        let thisRun = generation
        cycles = []
        verdict = nil
        blockedReason = nil
        wasStopped = false

        guard network.mode == .encryptedDNS else {
            blockedReason = "Switch the connection to Encrypted DNS first — this test measures that route and nothing else."
            return
        }
        let port = network.proxyPort
        guard port != 0 else {
            blockedReason = "The local DNS proxy is not listening yet. Close this, wait for the connection status to settle, then try again."
            return
        }

        plannedCount = count
        isRunning = true
        let resolver = network.dnsResolver
        let fallbacks = DNSResolverPresets.fallbacks(for: resolver)
        let rotating = network.dnsRotates

        task = Task { [weak self] in
            for index in 0..<count {
                if Task.isCancelled { break }
                let pattern = SocksWritePattern.allCases[index % SocksWritePattern.allCases.count]
                let hostname = Self.targets[index % Self.targets.count]
                let cycle = await Self.runCycle(
                    index: index + 1,
                    pattern: pattern,
                    hostname: hostname,
                    resolver: resolver,
                    fallbacks: fallbacks,
                    rotating: rotating,
                    port: port
                )
                guard let self, !Task.isCancelled, self.generation == thisRun else { break }
                self.cycles.append(cycle)
            }
            guard let self, self.generation == thisRun else { return }
            self.settle()
        }
    }

    /// The user asked to stop. Whatever ran already still counts and is scored.
    func stop() {
        guard isRunning else { return }
        wasStopped = true
        generation &+= 1
        task?.cancel()
        task = nil
        settle()
    }

    private func settle() {
        guard isRunning else { return }
        isRunning = false
        task = nil
        let durations = cycles.map(\.totalMs).sorted()
        verdict = Verdict(
            passed: passedCount,
            total: cycles.count,
            slowestMs: durations.last ?? 0,
            medianMs: durations.isEmpty ? 0 : durations[durations.count / 2],
            wasStopped: wasStopped
        )
    }

    /// One cycle, off the main actor: resolve the name, then open a real
    /// connection through the local proxy in the given delivery shape.
    private nonisolated static func runCycle(
        index: Int,
        pattern: SocksWritePattern,
        hostname: String,
        resolver: DNSResolver,
        fallbacks: [DNSResolver],
        rotating: Bool,
        port: UInt16
    ) async -> Cycle {
        // Resolved the way the live route resolves: a random pass through the
        // enabled pool under Rotate, the pinned resolver and its fallbacks
        // otherwise. Measuring anything else would test a route nobody is on.
        let resolution: DoHResolution?
        if rotating {
            resolution = await DoHWireResolver.resolveRotating(
                hostname: hostname,
                pool: DNSResolverPresets.rotationPool()
            )
        } else {
            resolution = await DoHWireResolver.resolveWithFallback(
                hostname: hostname,
                primary: resolver,
                fallbacks: fallbacks
            )
        }
        guard let resolution, let address = resolution.addresses.first else {
            return Cycle(
                index: index,
                pattern: pattern,
                hostname: hostname,
                isPass: false,
                headline: "No resolver answered for \(hostname)",
                detail: rotating
                    ? "None of the enabled resolvers returned an address. Nothing was wrong with the route — the lookup itself did not complete."
                    : "\(resolver.name) and every fallback failed to return an address. Nothing was wrong with the route — the lookup itself did not complete.",
                resolveMs: nil,
                handshakeMs: nil
            )
        }

        let handshake = await LoopbackHandshakeProbe.run(
            port: port,
            target: hostname,
            targetPort: 443,
            pattern: pattern
        )

        switch handshake {
        case .success(let proof):
            return Cycle(
                index: index,
                pattern: pattern,
                hostname: hostname,
                isPass: true,
                headline: "\(hostname) → \(address)",
                detail: "Resolved by \(resolution.resolverName ?? resolver.name) in \(resolution.latencyMs)ms, connected through the local proxy in \(proof.latencyMs)ms, delivered as \(pattern.title.lowercased()).",
                resolveMs: resolution.latencyMs,
                handshakeMs: proof.latencyMs
            )
        case .failure(let error):
            return Cycle(
                index: index,
                pattern: pattern,
                hostname: hostname,
                isPass: false,
                headline: "The handshake for \(hostname) did not finish",
                detail: "\(error.localizedDescription) — delivered as \(pattern.title.lowercased()). The name resolved in \(resolution.latencyMs)ms, so the lookup was fine and the local route was not.",
                resolveMs: resolution.latencyMs,
                handshakeMs: nil
            )
        }
    }

    /// The whole run as text, for sending on.
    func report() -> String {
        var lines: [String] = ["Encrypted DNS stress test"]
        if let verdict {
            lines.append(verdict.headline)
            lines.append(verdict.advice)
        }
        lines.append("")
        for cycle in cycles {
            lines.append("\(cycle.isPass ? "PASS" : "FAIL") · cycle \(cycle.index) · \(cycle.pattern.title) · \(cycle.headline)")
            if let detail = cycle.detail {
                lines.append("     \(detail)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
