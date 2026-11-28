import Foundation
import os

/// What the phone last found out about one resolver.
nonisolated struct ResolverHealth: Codable, Sendable, Equatable {
    /// How long the last successful answer took, or `nil` when never measured.
    var latencyMs: Int?
    /// Switched off: left out of rotation and fallbacks until Try Again passes.
    var isDisabled: Bool = false
    /// Why it was switched off, in the words the list shows.
    var failureReason: String?
    /// When it was last tested, by Test All, Try Again or a quiet re-test.
    var lastTestedAt: Date?

    /// Green under 50ms, amber under 150ms, red above. Not a judgement about
    /// the resolver so much as about the distance to it, which is the point.
    enum Grade: Sendable {
        case fast, fair, slow
    }

    var grade: Grade? {
        guard let latencyMs else { return nil }
        if latencyMs < 50 { return .fast }
        if latencyMs < 150 { return .fair }
        return .slow
    }
}

/// Remembers how every built-in resolver has behaved, across launches.
///
/// Off the main actor on purpose: the loopback proxy resolves names on its own
/// queue and needs to ask "is this one switched on?" and say "this one did not
/// answer" without hopping anywhere. The main-actor `NetworkController` mirrors
/// the state for the screen and is told about changes through a notification.
///
/// Two ways in for a failure. Test All and Try Again switch a resolver off the
/// moment it fails, because the user asked for a verdict. A failure during a
/// real lookup is softer: it triggers one quiet re-test in the background, and
/// only a second failure switches the resolver off — a single dropped request
/// on a busy run is not evidence of much.
nonisolated final class DNSResolverHealthStore: @unchecked Sendable {

    static let shared = DNSResolverHealthStore()

    /// How long a resolver has to answer during a re-test before it is called
    /// down. Matches the wire resolver's own request timeout.
    static let retestTimeoutNote = "no answer for \(PPSREndpoint.host) within 6s"

    /// A resolver is re-tested at most this often from lookup failures, so a
    /// burst of failures on a run does not become a burst of re-tests.
    private static let retestInterval: TimeInterval = 60

    private struct State {
        var health: [String: ResolverHealth] = [:]
        var retesting: Set<String> = []
        var lastRetestAt: [String: Date] = [:]
    }

    private let state: OSAllocatedUnfairLock<State>
    private let defaults: UserDefaults
    private let key: String

    /// Posted on the main queue whenever a resolver's record changes.
    static let didChange = Notification.Name("PPSRDNSResolverHealthDidChange")

    init(defaults: UserDefaults = .standard, key: String = "network.dns.resolver-health.v1") {
        self.defaults = defaults
        self.key = key
        var loaded: [String: ResolverHealth] = [:]
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: ResolverHealth].self, from: data) {
            loaded = decoded
        }
        state = OSAllocatedUnfairLock(initialState: State(health: loaded))
    }

    // MARK: - Reading

    func health(for resolver: DNSResolver) -> ResolverHealth {
        state.withLock { $0.health[resolver.url] ?? ResolverHealth() }
    }

    func isEnabled(_ resolver: DNSResolver) -> Bool {
        !health(for: resolver).isDisabled
    }

    /// Every record, keyed by resolver address.
    var all: [String: ResolverHealth] {
        state.withLock { $0.health }
    }

    /// True while a quiet re-test of this resolver is in flight.
    func isRetesting(_ resolver: DNSResolver) -> Bool {
        state.withLock { $0.retesting.contains(resolver.url) }
    }

    // MARK: - Writing

    /// A test passed: the resolver is on, and this is how long it took.
    func recordSuccess(_ resolver: DNSResolver, latencyMs: Int) {
        mutate(resolver) { record in
            record.latencyMs = latencyMs
            record.isDisabled = false
            record.failureReason = nil
            record.lastTestedAt = Date()
        }
    }

    /// A test failed: the resolver is off until Try Again passes.
    func disable(_ resolver: DNSResolver, reason: String) {
        mutate(resolver) { record in
            record.isDisabled = true
            record.failureReason = reason
            record.lastTestedAt = Date()
        }
    }

    /// The user switched it off by hand.
    func switchOff(_ resolver: DNSResolver) {
        disable(resolver, reason: "switched off by you")
    }

    /// Back on without a test, for a hand switch-off being undone. A resolver
    /// that was switched off because it failed goes back on through Try Again.
    func switchOn(_ resolver: DNSResolver) {
        mutate(resolver) { record in
            record.isDisabled = false
            record.failureReason = nil
        }
    }

    /// Forgets every record.
    func reset() {
        state.withLock { $0.health = [:] }
        persistAndAnnounce()
    }

    // MARK: - Lookup failures

    /// A real lookup through `resolver` got no answer.
    ///
    /// Schedules one quiet re-test against the PPSR host unless one is already
    /// running or ran within the last minute. If the re-test fails too, the
    /// resolver is switched off exactly as a failed Test All would switch it off.
    func noteLookupFailure(_ resolver: DNSResolver) {
        guard resolver.isBuiltIn else { return }
        let shouldRetest: Bool = state.withLock { state in
            guard !state.retesting.contains(resolver.url) else { return false }
            if let last = state.lastRetestAt[resolver.url],
               Date().timeIntervalSince(last) < Self.retestInterval {
                return false
            }
            guard state.health[resolver.url]?.isDisabled != true else { return false }
            state.retesting.insert(resolver.url)
            state.lastRetestAt[resolver.url] = Date()
            return true
        }
        guard shouldRetest else { return }
        announce()

        Task.detached(priority: .utility) { [self] in
            let answer = await DoHWireResolver.resolve(hostname: PPSREndpoint.host, using: resolver)
            self.state.withLock { _ = $0.retesting.remove(resolver.url) }
            if let answer {
                self.recordSuccess(resolver, latencyMs: answer.latencyMs)
            } else {
                self.disable(resolver, reason: "did not answer during a run, then failed a re-test — \(Self.retestTimeoutNote)")
            }
        }
    }

    // MARK: - Plumbing

    private func mutate(_ resolver: DNSResolver, _ change: (inout ResolverHealth) -> Void) {
        state.withLock { state in
            var record = state.health[resolver.url] ?? ResolverHealth()
            change(&record)
            state.health[resolver.url] = record
        }
        persistAndAnnounce()
    }

    private func persistAndAnnounce() {
        let snapshot = all
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: key)
        }
        announce()
    }

    private func announce() {
        let name = Self.didChange
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: name, object: nil)
        }
    }
}
