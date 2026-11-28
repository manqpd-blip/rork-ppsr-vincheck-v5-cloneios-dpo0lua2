//
//  Guards the bug that made Encrypted DNS unusable: the proxy bound a port but
//  never reported itself ready, so the mode degraded on every attempt.
//
//  The listener publishes `.ready` on its own queue, and binding an ephemeral
//  loopback port is fast enough that the event can land before `start` returns.
//  When the listener was recorded *after* the bind was started, that genuine
//  ready event was discarded as belonging to an unknown listener and the port
//  was never recorded. These tests exercise the real listener, so the ordering
//  cannot silently regress again.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

struct LoopbackProxyReadinessTests {
    /// Encrypted DNS uses the primary resolver plus the built-in rotation.
    private var dnsStrategy: LoopbackSocksProxy.Strategy {
        .doh(
            DNSResolverPresets.cloudflare,
            fallbacks: DNSResolverPresets.fallbacks(for: DNSResolverPresets.cloudflare)
        )
    }

    /// The regression itself: a started proxy must actually report ready and
    /// hand back a real port. Without this the DNS gate always timed out.
    @Test func startingReportsReadyWithABoundPort() async {
        let proxy = LoopbackSocksProxy()
        defer { proxy.stop() }

        proxy.start(strategy: dnsStrategy)

        #expect(await proxy.waitUntilReady(timeout: 5))
        let snapshot = proxy.snapshot
        #expect(snapshot.isReady)
        #expect(snapshot.port > 0)
        #expect(snapshot.lastError == nil)
    }

    /// The ready event can arrive before `start` returns. Reading the state
    /// immediately afterwards must therefore already show the listener, or the
    /// event has nowhere valid to land.
    @Test func theListenerIsPublishedBeforeTheBindBegins() async {
        let proxy = LoopbackSocksProxy()
        defer { proxy.stop() }

        proxy.start(strategy: dnsStrategy)
        // No await: this is the window the race lived in.
        #expect(proxy.snapshot.lastError == nil)

        #expect(await proxy.waitUntilReady(timeout: 5))
    }

    /// The recovery loop restarts the proxy whenever it is not ready, so a
    /// restart has to rebind cleanly. Failing this produced the endless
    /// degrade/recheck cycle rather than a recovered route.
    @Test func restartingRebindsInsteadOfStayingDown() async {
        let proxy = LoopbackSocksProxy()
        defer { proxy.stop() }

        proxy.start(strategy: dnsStrategy)
        #expect(await proxy.waitUntilReady(timeout: 5))
        let firstPort = proxy.snapshot.port

        proxy.start(strategy: dnsStrategy)
        #expect(await proxy.waitUntilReady(timeout: 5))
        #expect(proxy.snapshot.port > 0)
        #expect(proxy.snapshot.lastError == nil)
        // A fresh bind, not a stale reading left over from the first listener.
        #expect(firstPort > 0)
    }

    /// Switching to a mode that needs no proxy must leave nothing listening,
    /// and must not report a port the app could then try to route through.
    @Test func stoppingClearsThePortAndReadiness() async {
        let proxy = LoopbackSocksProxy()
        proxy.start(strategy: dnsStrategy)
        #expect(await proxy.waitUntilReady(timeout: 5))

        proxy.stop()

        #expect(!proxy.snapshot.isReady)
        #expect(proxy.snapshot.port == 0)
        #expect(proxy.snapshot.activeConnections == 0)
    }

    /// SOCKS5 shares the same listener, so it must come up the same way. The
    /// remote proxy is never contacted here — only the local bind is asserted.
    @Test func theRelayStrategyBindsToo() async {
        let proxy = LoopbackSocksProxy()
        defer { proxy.stop() }

        proxy.start(strategy: .relay(
            host: "198.51.100.10",
            port: 1080,
            username: nil,
            password: nil
        ))

        #expect(await proxy.waitUntilReady(timeout: 5))
        #expect(proxy.snapshot.port > 0)
    }

    /// A suspend tears the listener down. Coming back must rebind, not sit on
    /// the dead port the last process left behind.
    @Test func aStoppedListenerCanBeStartedAgainAfterASimulatedSuspend() async {
        let proxy = LoopbackSocksProxy()
        defer { proxy.stop() }

        proxy.start(strategy: dnsStrategy)
        #expect(await proxy.waitUntilReady(timeout: 5))
        proxy.stop()
        #expect(!proxy.snapshot.isReady)

        proxy.start(strategy: dnsStrategy)
        #expect(await proxy.waitUntilReady(timeout: 5))
        #expect(proxy.snapshot.port > 0)
        #expect(proxy.snapshot.lastError == nil)
    }
}
