//
//  The resolver health store: what Test All remembers, and what it switches off.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

struct DNSResolverHealthStoreTests {
    private func makeStore() -> (DNSResolverHealthStore, UserDefaults, String) {
        let suite = "health-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let key = "resolver-health"
        return (DNSResolverHealthStore(defaults: defaults, key: key), defaults, suite)
    }

    /// The promise the list rests on: a resolver that failed is off, stays off,
    /// and comes back only when a test passes.
    @Test func aFailedResolverIsOffUntilATestPasses() {
        let (store, _, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let resolver = DNSResolverPresets.dnscryptSydney

        #expect(store.isEnabled(resolver))
        store.disable(resolver, reason: "no answer")
        #expect(!store.isEnabled(resolver))
        #expect(store.health(for: resolver).failureReason == "no answer")

        store.recordSuccess(resolver, latencyMs: 31)
        #expect(store.isEnabled(resolver))
        #expect(store.health(for: resolver).latencyMs == 31)
        #expect(store.health(for: resolver).failureReason == nil)
    }

    /// "Stays off across launches" means the record survives a new store built
    /// on the same defaults.
    @Test func healthSurvivesARelaunch() {
        let (store, defaults, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        store.disable(DNSResolverPresets.seby, reason: "no answer")
        store.recordSuccess(DNSResolverPresets.cloudflare, latencyMs: 12)

        let relaunched = DNSResolverHealthStore(defaults: defaults, key: "resolver-health")
        #expect(!relaunched.isEnabled(DNSResolverPresets.seby))
        #expect(relaunched.health(for: DNSResolverPresets.cloudflare).latencyMs == 12)
    }

    /// Green under 50, amber under 150, red above: the legend the list shows.
    @Test func gradesFollowTheLegend() {
        #expect(ResolverHealth(latencyMs: 49).grade == .fast)
        #expect(ResolverHealth(latencyMs: 50).grade == .fair)
        #expect(ResolverHealth(latencyMs: 149).grade == .fair)
        #expect(ResolverHealth(latencyMs: 150).grade == .slow)
        #expect(ResolverHealth().grade == nil)
    }

    /// A custom address is never switched off automatically: only built-ins
    /// are re-tested after a lookup failure.
    @Test func aCustomResolverIsNeverRetested() {
        let (store, _, suite) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let custom = DNSResolver(name: "Custom", url: "https://dns.example/dns-query", isBuiltIn: false)
        store.noteLookupFailure(custom)
        #expect(!store.isRetesting(custom))
        #expect(store.isEnabled(custom))
    }
}
