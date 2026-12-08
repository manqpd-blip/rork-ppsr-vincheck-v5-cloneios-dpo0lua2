import Foundation
import Network
import WebKit
import UIKit
import Observation

/// The single source of truth for how outbound traffic is routed.
///
/// Owns the mode, the per-mode settings, the loopback proxy, the WebKit proxy
/// configuration and the URLSession the app's own calls use. Every outbound path
/// asks this class rather than deciding for itself.
///
/// The default is **continuity**: the chosen route is used while it is up, the
/// phone's own network carries work while it is not, and every result is stamped
/// with which of the two actually carried it. A drop therefore costs a label,
/// never a run. `isStrict` restores the fail-closed behaviour for anyone who
/// would rather lose the run than the route.
@MainActor
@Observable
final class NetworkController {

    static let shared = NetworkController()

    // MARK: - Stored configuration

    /// The active mode. Fresh installs start on Direct — the phone's own
    /// network. An install that predates this change keeps Mullvad, which
    /// `resolveInitialMode(defaults:)` pins for it.
    var mode: NetworkMode {
        didSet {
            guard mode != oldValue else { return }
            persist()
            routeConfigurationDidChange()
        }
    }

    /// The resolver used by Encrypted DNS mode when it is pinned to one.
    var dnsResolver: DNSResolver {
        didSet {
            let changed = dnsResolver != oldValue
            // Picking a resolver is picking *one*, so it turns Rotate off. Done
            // here rather than at every call site so no screen can leave the
            // two disagreeing — and done even when the pick is the resolver
            // already pinned, because tapping it while rotating still means
            // "this one, not the pool". Turning Rotate off restarts the route
            // by itself, so nothing restarts twice.
            if dnsRotates {
                if changed { persist() }
                dnsRotates = false
                return
            }
            guard changed else { return }
            persist()
            routeConfigurationDidChange()
        }
    }

    /// Rotate: every name lookup in Encrypted DNS mode starts from a random
    /// enabled preset instead of the pinned `dnsResolver`.
    var dnsRotates: Bool {
        didSet {
            guard dnsRotates != oldValue else { return }
            persist()
            routeConfigurationDidChange()
        }
    }

    /// What the phone knows about every built-in resolver, keyed by address.
    ///
    /// A mirror of `DNSResolverHealthStore` for the screen: the store lives off
    /// the main actor so the proxy can consult it mid-lookup, and this copy is
    /// what `@Observable` watches.
    private(set) var resolverHealth: [String: ResolverHealth] = [:]

    /// Resolvers currently being tested by Test All or Try Again, by address.
    private(set) var testingResolverURLs: Set<String> = []

    /// True while Test All is running.
    var isTestingAllResolvers: Bool { testAllTask != nil }

    private var testAllTask: Task<Void, Never>?

    /// The SOCKS5 endpoint. The password is Keychain-only and changed via
    /// `setSocksPassword(_:)`.
    var socks: SocksConfig {
        didSet {
            guard socks != oldValue else { return }
            persist()
            routeConfigurationDidChange()
        }
    }

    /// The chosen Australian relay hostname, or `nil` for automatic.
    var mullvadServer: String? {
        didSet {
            guard mullvadServer != oldValue else { return }
            persist()
        }
    }

    /// Refuse work the chosen route cannot carry, instead of falling back.
    ///
    /// Off by default. On, this is the old fail-closed behaviour: an unproven
    /// route blocks, a run will not start, and a Mullvad proof older than its
    /// lifetime counts as no proof at all.
    var isStrict: Bool {
        didSet {
            guard isStrict != oldValue else { return }
            UserDefaults.standard.set(isStrict, forKey: Keys.strict)
            if isStrict {
                // Strict must not inherit a fallback that was legitimate a moment
                // ago. Unconditional on purpose: if the chosen route cannot carry
                // traffic, Strict wants the gate to block, not a fallback to
                // quietly persist because the local proxy happens to be down.
                leaveFallback(announcing: "Strict is on — traffic is back on \(preferredLabel) only", force: true)
            }
            refreshGateInBackground()
        }
    }

    // MARK: - Live state

    /// Whether the *chosen* route can carry traffic right now.
    private(set) var gate: GateState = .checking

    /// True when the chosen route could not be established and work is going out
    /// on the phone's own network instead. Never true in Strict mode.
    private(set) var isOnFallback: Bool = false

    /// Why the app fell back, for the chip, the sheet and the run log.
    private(set) var fallbackReason: String?

    /// The loopback proxy's bound port, when it is running.
    private(set) var proxyPort: UInt16 = 0

    /// Open connections currently passing through the loopback proxy.
    private(set) var proxyActiveConnections: Int = 0

    /// The live Australian relay list, from Mullvad's own API.
    private(set) var relays: [MullvadRelay] = []
    private(set) var isLoadingRelays: Bool = false

    /// The last proof Mullvad's check gave us, if any.
    private(set) var lastProof: MullvadProof?

    /// The result line of the last user-requested DNS or SOCKS test.
    private(set) var probeResult: String?
    private(set) var isProbing: Bool = false

    /// Whether the system currently has any usable network path.
    private(set) var hasNetworkPath: Bool = true

    /// Whether a virtual (VPN-style) interface is present on the device.
    ///
    /// A hint only, and labelled as one wherever it is shown: iOS reports
    /// `utun` interfaces for Wi-Fi calling and device-to-device links too, so
    /// this is never treated as proof of anything. Mullvad's own check is.
    private(set) var hasTunnelInterface: Bool = false

    /// The URLSession app traffic goes through. Rebuilt whenever what carries
    /// traffic changes, so no request can keep an old proxy pinned.
    private var appSession: URLSession


    /// Changes on every route-affecting *edit*. A session or asynchronous check
    /// holding an older value is refused rather than allowed to publish stale state.
    private(set) var routeEpoch: UInt64 = 0

    /// Changes on every change to what actually carries traffic, including the
    /// health transitions that deliberately leave `routeEpoch` alone.
    ///
    /// A WebView captures its proxy configuration when it is built, so it needs
    /// to know that the live configuration has moved on. It must not learn that
    /// from `routeEpoch`: bumping the epoch aborts in-flight work, which is
    /// exactly what a health transition must never do.
    private(set) var routeGeneration: UInt64 = 0

    /// The proxy configuration WKWebView sessions must adopt.
    private(set) var webKitProxyConfigurations: [ProxyConfiguration] = []

    /// Whether the chosen route has been applied at least once this process.
    private(set) var hasStartedRoute: Bool = false

    /// True when this launch opened on Direct because the last one died mid-setup.
    private(set) var isSafeStartActive: Bool = false

    /// Set when the app moved itself off a mode that kept killing it.
    ///
    /// Stronger than safe start, which keeps the chosen mode and merely opens on
    /// Direct once. This means the stored mode was actually changed, so the app
    /// owes the user an explanation until they answer it.
    private(set) var autoPinnedAwayFrom: NetworkMode?

    /// Encrypted DNS stays tagged until three clean launches on it.
    private(set) var isEncryptedDNSExperimental: Bool = true

    // MARK: - Internals

    private let loopback = LoopbackSocksProxy()

    /// Whether the encrypted route has already proven a full handshake since
    /// the last deliberate configuration change.
    ///
    /// The check behind this flag is the launch self-check: one real SOCKS5
    /// handshake through the local proxy, delivered in the split shape that
    /// used to crash the app, before any of the app's own work needs the route.
    /// Running it once per configuration is the point — it is a proof that the
    /// route is sound, not a per-request tax.
    private var hasProvenLoopbackHandshake = false

    private var gateTask: Task<Void, Never>?
    private var loopbackPublishTask: Task<Void, Never>?
    private var hasMarkedRouteStartFinished = false
    private var probeTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private let pathQueue = DispatchQueue(label: "com.ppsr.path-monitor", qos: .utility)
    private var lastPathSignature: String?
    private var lastTroubleReport: Date?

    /// When the chosen route first reported blocked, for the fallback grace.
    ///
    /// A momentary reconnect should not flip every transport to Direct and back
    /// again: work already in flight keeps its route either way, so a brief
    /// wait before the flip costs nothing and avoids the label churn. Cleared
    /// the moment the route recovers.
    /// When the chosen route was first seen to be down.
    ///
    /// Monotonic rather than wall-clock: the grace period decides when the app
    /// gives up on the preferred route and labels results as fallback, and the
    /// phone correcting its own clock mid-outage must not shorten or extend it.
    private var preferredRouteDownSince: ContinuousClock.Instant?

    /// How long a degraded chosen route gets before work moves to Direct.
    static let fallbackGracePeriod: TimeInterval = 6

    private static let mullvadProofLifetime: TimeInterval = 30
    /// How often a degraded route is re-tried in the background.
    private static let recoveryInterval: Duration = .seconds(12)
    /// The shortest gap between two request-failure-triggered rechecks.
    private static let troubleReportInterval: TimeInterval = 4

    private enum Keys {
        static let mode = "network.mode.v1"
        static let dnsName = "network.dns.name.v1"
        static let dnsURL = "network.dns.url.v1"
        static let dnsRotate = "network.dns.rotate.v1"
        static let socksHost = "network.socks.host.v1"
        static let socksPort = "network.socks.port.v1"
        static let socksUsername = "network.socks.username.v1"
        static let mullvadServer = "network.mullvad.server.v1"
        static let strict = "network.strict.v1"
        /// Marks the install as having been through the Direct-default change.
        static let directDefaultApplied = "network.default.direct.v1"
    }

    private init() {
        let defaults = UserDefaults.standard

        mode = Self.resolveInitialMode(defaults: defaults)

        let storedResolverURL = defaults.string(forKey: Keys.dnsURL)
        if let url = storedResolverURL, !url.isEmpty {
            // Matched back to its preset by address so the location and
            // filtering come with it; only an unknown address is custom.
            if let preset = DNSResolverPresets.builtIn(url: url) {
                dnsResolver = preset
            } else {
                let name = defaults.string(forKey: Keys.dnsName) ?? "Custom"
                dnsResolver = DNSResolver(name: name, url: url, isBuiltIn: false)
            }
        } else {
            dnsResolver = DNSResolverPresets.defaultResolver
        }
        dnsRotates = defaults.bool(forKey: Keys.dnsRotate)
        resolverHealth = DNSResolverHealthStore.shared.all

        socks = SocksConfig(
            host: defaults.string(forKey: Keys.socksHost) ?? "",
            port: defaults.integer(forKey: Keys.socksPort) == 0 ? 1080 : defaults.integer(forKey: Keys.socksPort),
            username: defaults.string(forKey: Keys.socksUsername) ?? ""
        )
        mullvadServer = defaults.string(forKey: Keys.mullvadServer)
        // Absent reads as false: continuity is the default, and an update must
        // not silently start refusing work on anyone's phone.
        isStrict = defaults.bool(forKey: Keys.strict)

        let plain = URLSessionConfiguration.ephemeral
        plain.timeoutIntervalForRequest = 30
        appSession = URLSession(configuration: plain)

        isEncryptedDNSExperimental = LaunchDiaryStore.isEncryptedDNSExperimental
        autoPinnedAwayFrom = LaunchDiaryStore.autoPinnedAwayFrom()
        // Route start is deliberately not done here. Binding the local proxy
        // and probing Encrypted DNS during `static let shared` is what made
        // launch hang long enough for the watchdog to kill the process.
        // `startAfterFirstFrame()` runs once the window is on screen.

        // A resolver switched off by a quiet re-test mid-run has to reach the
        // screen, and the store cannot touch main-actor state itself.
        healthObserver = NotificationCenter.default.addObserver(
            forName: DNSResolverHealthStore.didChange,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                NetworkController.shared.refreshResolverHealth()
            }
        }
    }

    private var healthObserver: NSObjectProtocol?

    // MARK: - Resolver health

    /// Re-reads the store into the observable mirror.
    private func refreshResolverHealth() {
        let latest = DNSResolverHealthStore.shared.all
        guard latest != resolverHealth else { return }
        resolverHealth = latest
    }

    /// What the phone knows about one resolver.
    func health(for resolver: DNSResolver) -> ResolverHealth {
        resolverHealth[resolver.url] ?? ResolverHealth()
    }

    /// The presets Rotate would draw from right now.
    var enabledBuiltIns: [DNSResolver] {
        DNSResolverPresets.builtIns.filter { resolverHealth[$0.url]?.isDisabled != true }
    }

    /// Tests every preset against the PPSR host from this phone.
    ///
    /// Six at a time rather than all 26 at once: the point is each resolver's
    /// own response time, and a flood of simultaneous requests through one
    /// radio would measure the radio instead. A resolver that fails is
    /// switched off on the spot — Test All is the user asking for a verdict.
    func testAllResolvers() async {
        testAllTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            let store = DNSResolverHealthStore.shared
            let presets = DNSResolverPresets.builtIns
            self.testingResolverURLs = Set(presets.map(\.url))
            defer {
                self.testingResolverURLs = []
                self.refreshResolverHealth()
            }

            let lanes = 6
            var nextIndex = 0
            await withTaskGroup(of: (DNSResolver, DoHResolution?).self) { group in
                while nextIndex < min(lanes, presets.count) {
                    let resolver = presets[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let answer = await DoHWireResolver.resolve(hostname: PPSREndpoint.host, using: resolver)
                        return (resolver, answer)
                    }
                }
                while let (resolver, answer) = await group.next() {
                    if Task.isCancelled { break }
                    if let answer {
                        store.recordSuccess(resolver, latencyMs: answer.latencyMs)
                    } else {
                        store.disable(resolver, reason: DNSResolverHealthStore.retestTimeoutNote)
                    }
                    self.testingResolverURLs.remove(resolver.url)
                    self.refreshResolverHealth()
                    if nextIndex < presets.count {
                        let following = presets[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            let answer = await DoHWireResolver.resolve(hostname: PPSREndpoint.host, using: following)
                            return (following, answer)
                        }
                    }
                }
            }

            // A pool that just emptied, or just refilled, changes what the
            // route can do; the gate says so straight away.
            if self.mode == .encryptedDNS {
                self.refreshGateInBackground()
            }
        }
        testAllTask = task
        await task.value
        if testAllTask == task {
            testAllTask = nil
        }
    }

    /// Tests one resolver again. Passing switches it back on.
    func retestResolver(_ resolver: DNSResolver) async {
        guard !testingResolverURLs.contains(resolver.url) else { return }
        testingResolverURLs.insert(resolver.url)
        defer {
            testingResolverURLs.remove(resolver.url)
            refreshResolverHealth()
        }
        let store = DNSResolverHealthStore.shared
        if let answer = await DoHWireResolver.resolve(hostname: PPSREndpoint.host, using: resolver) {
            store.recordSuccess(resolver, latencyMs: answer.latencyMs)
        } else {
            store.disable(resolver, reason: DNSResolverHealthStore.retestTimeoutNote)
        }
        if mode == .encryptedDNS {
            refreshGateInBackground()
        }
    }

    /// Switches a resolver off by hand.
    func switchOffResolver(_ resolver: DNSResolver) {
        DNSResolverHealthStore.shared.switchOff(resolver)
        refreshResolverHealth()
        if mode == .encryptedDNS { refreshGateInBackground() }
    }

    /// Switches a hand-disabled resolver back on without a test.
    func switchOnResolver(_ resolver: DNSResolver) {
        DNSResolverHealthStore.shared.switchOn(resolver)
        refreshResolverHealth()
        if mode == .encryptedDNS { refreshGateInBackground() }
    }

    /// The resolver line for logs and diagnostics: the pinned name, or Rotating.
    var dnsResolverLabel: String {
        dnsRotates ? "Rotating (\(enabledBuiltIns.count) resolvers)" : dnsResolver.name
    }

    /// One lookup the way the live route would do it: the pinned resolver with
    /// its fallbacks, or a random pass through the enabled pool.
    func resolveAsRouteWould(hostname: String) async -> DoHResolution? {
        if dnsRotates {
            return await DoHWireResolver.resolveRotating(hostname: hostname, pool: DNSResolverPresets.rotationPool())
        }
        return await DoHWireResolver.resolveWithFallback(
            hostname: hostname,
            primary: dnsResolver,
            fallbacks: DNSResolverPresets.fallbacks(for: dnsResolver)
        )
    }

    // MARK: - Deferred start

    /// Applies the stored route after the first frame, or Direct after a crash.
    func startAfterFirstFrame() {
        guard !hasStartedRoute else { return }
        hasStartedRoute = true

        LaunchDiaryStore.note(.routeStartBegan, preferredMode: mode)
        CrashRecorder.note("starting route \(mode.rawValue)")
        let shouldSafe = LaunchDiaryStore.consumePendingSafeStart()
        if shouldSafe {
            isSafeStartActive = true
            applyDirectTransport()
        } else {
            applyRoute(cancelInFlight: false)
        }
        startPathMonitor()

        // The launch is *not* finished yet. It used to be marked here, before any
        // of the work below had happened, which is why a crash a second later
        // looked like a clean launch: nothing was in flight any more, so the next
        // launch had no reason to safe-start and repeated the same death forever.
        // The mark now waits for the first real route check to settle.
        gateTask?.cancel()
        let epoch = routeEpoch
        gateTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshGate(for: epoch)
            self.markRouteStartFinishedOnce()
        }

        // A route check that never answers must not leave the launch looking
        // unfinished forever, or the *next* launch would safe-start over a stall
        // that never crashed anything.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.routeStartMarkDeadline))
            self?.markRouteStartFinishedOnce()
        }
    }

    /// How long route setup gets before the launch is called finished anyway.
    private static let routeStartMarkDeadline: TimeInterval = 20

    private func markRouteStartFinishedOnce() {
        guard !hasMarkedRouteStartFinished else { return }
        hasMarkedRouteStartFinished = true
        LaunchDiaryStore.markRouteStartFinished(
            preferredMode: mode,
            usedSafeStart: isSafeStartActive
        )
        isEncryptedDNSExperimental = LaunchDiaryStore.isEncryptedDNSExperimental
        CrashRecorder.note("running on \(mode.rawValue)")
    }

    /// The user answered the auto-pin notice by asking for that mode again.
    func retryAutoPinnedMode() {
        guard let pinned = autoPinnedAwayFrom else { return }
        autoPinnedAwayFrom = nil
        LaunchDiaryStore.clearAutoPinNotice()
        guard mode != pinned else { return }
        mode = pinned
    }

    /// The user read the auto-pin notice and wants to stay on Direct.
    func dismissAutoPinNotice() {
        guard autoPinnedAwayFrom != nil else { return }
        autoPinnedAwayFrom = nil
        LaunchDiaryStore.clearAutoPinNotice()
    }

    /// The user asked to leave safe-start and try the stored route again.
    func retryPreferredRouteAfterSafeStart() {
        guard isSafeStartActive else { return }
        isSafeStartActive = false
        applyRoute(cancelInFlight: true)
        refreshGateInBackground()
    }

    /// Re-binds the local proxy after a suspend without repeating launch work.
    func handleBecameActive() {
        guard hasStartedRoute, !isSafeStartActive else { return }
        healLoopbackIfNeeded()
        refreshGateInBackground()
    }

    /// The segmented control label, including the self-clearing experimental tag.
    func pickerLabel(for mode: NetworkMode) -> String {
        if mode == .encryptedDNS && isEncryptedDNSExperimental {
            return "DNS · Exp"
        }
        return mode.shortName
    }

    private func applyDirectTransport() {
        loopback.stop()
        publishTransport(cancelInFlight: false)
    }

    /// The mode an install starts on.
    ///
    /// A stored mode is a decision somebody made and is returned untouched. An
    /// absent key used to read as `.mullvad`, so an install that predates this
    /// change and never opened the connection sheet would be moved onto a
    /// different route by an update. Those installs are recognised by the data
    /// an earlier build always left behind and are pinned to `.mullvad` once, so
    /// only a genuinely new install falls through to `.direct`.
    private static func resolveInitialMode(defaults: UserDefaults) -> NetworkMode {
        if let stored = defaults.string(forKey: Keys.mode).flatMap(NetworkMode.init(rawValue:)) {
            return stored
        }
        guard !defaults.bool(forKey: Keys.directDefaultApplied) else { return .direct }
        defaults.set(true, forKey: Keys.directDefaultApplied)

        guard PersistenceService.hasExistingInstallData else { return .direct }

        defaults.set(NetworkMode.mullvad.rawValue, forKey: Keys.mode)
        return .mullvad
    }

    // MARK: - Persistence

    private func persist() {
        let defaults = UserDefaults.standard
        defaults.set(mode.rawValue, forKey: Keys.mode)
        defaults.set(dnsResolver.name, forKey: Keys.dnsName)
        defaults.set(dnsResolver.url, forKey: Keys.dnsURL)
        defaults.set(dnsRotates, forKey: Keys.dnsRotate)
        defaults.set(socks.host, forKey: Keys.socksHost)
        defaults.set(socks.port, forKey: Keys.socksPort)
        defaults.set(socks.username, forKey: Keys.socksUsername)
        if let mullvadServer, !mullvadServer.isEmpty {
            defaults.set(mullvadServer, forKey: Keys.mullvadServer)
        } else {
            defaults.removeObject(forKey: Keys.mullvadServer)
        }
    }

    // MARK: - Secrets

    var socksPassword: String? { NetworkSecretStore.socksPassword }

    var hasSocksPassword: Bool { socksPassword?.isEmpty == false }

    @discardableResult
    func setSocksPassword(_ value: String) -> Bool {
        guard NetworkSecretStore.saveSocksPassword(value) else { return false }
        routeConfigurationDidChange()
        return true
    }

    /// Saves password first, then publishes the new endpoint once. This avoids a
    /// transient route check with the new host and the old password.
    @discardableResult
    func setSocksConfiguration(_ configuration: SocksConfig, password: String?) -> Bool {
        if let password, !NetworkSecretStore.saveSocksPassword(password) { return false }
        if socks != configuration {
            socks = configuration
        } else if password != nil {
            routeConfigurationDidChange()
        }
        return true
    }

    var mullvadAccountNumber: String? { NetworkSecretStore.mullvadAccountNumber }

    @discardableResult
    func setMullvadAccountNumber(_ value: String) -> Bool {
        NetworkSecretStore.saveMullvadAccountNumber(value)
    }

    // MARK: - Route application

    /// The user changed something about the route.
    ///
    /// This is the one transition that is allowed to interrupt work in flight: a
    /// deliberate edit is a boundary, and letting old requests finish on the
    /// route the user just left would be the leak this whole class exists to
    /// prevent. Connection *health* changes take the quiet path instead.
    private func routeConfigurationDidChange() {
        if isSafeStartActive {
            isSafeStartActive = false
        }
        // A deliberate change does the same risky work a launch does, so it is
        // covered by the same crash net. Without this, dying because the user
        // flipped a switch left no trace and triggered no recovery.
        LaunchDiaryStore.beginRouteChange(to: mode)
        CrashRecorder.note("changing route to \(mode.rawValue)")
        // A new resolver or a new mode is a new route, and an old proof says
        // nothing about it.
        hasProvenLoopbackHandshake = false
        routeEpoch &+= 1
        gateTask?.cancel()
        probeTask?.cancel()
        stopRecoveryLoop()
        isProbing = false
        gate = .checking
        lastProof = nil
        probeResult = nil
        isOnFallback = false
        fallbackReason = nil
        preferredRouteDownSince = nil
        NotificationCenter.default.post(name: .networkRouteDidChange, object: nil)
        applyRoute(cancelInFlight: true)

        gateTask?.cancel()
        let epoch = routeEpoch
        let changedTo = mode
        gateTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshGate(for: epoch)
            guard epoch == self.routeEpoch else { return }
            LaunchDiaryStore.markRouteChangeFinished(preferredMode: changedTo)
            self.isEncryptedDNSExperimental = LaunchDiaryStore.isEncryptedDNSExperimental
            CrashRecorder.note("running on \(changedTo.rawValue)")
        }

        // Same reasoning as launch: a check that never answers must not leave the
        // change marked in flight, or the next launch would recover from nothing.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.routeStartMarkDeadline))
            guard let self, epoch == self.routeEpoch else { return }
            LaunchDiaryStore.markRouteChangeFinished(preferredMode: changedTo)
        }
    }

    /// One place that turns the mode into a running route.
    ///
    /// The loopback proxy is started for the two modes that need it, stopped
    /// otherwise; WebKit and the app session are pointed at it while it runs and
    /// while the chosen route is actually healthy.
    private func applyRoute(cancelInFlight: Bool) {
        loopbackPublishTask?.cancel()
        loopbackPublishTask = nil

        switch mode {
        case .direct, .mullvad:
            // Direct is the phone's own network. Mullvad is the system tunnel
            // the Mullvad app owns — nothing for this process to configure.
            loopback.stop()

        case .encryptedDNS:
            loopback.start(strategy: dohStrategy)

        case .socks5:
            loopback.start(strategy: .relay(
                host: socks.trimmedHost,
                port: UInt16(clamping: socks.port),
                username: socks.username.isEmpty ? nil : socks.username,
                password: socksPassword
            ))
        }

        publishTransport(cancelInFlight: cancelInFlight)

        // Binding an ephemeral loopback port is asynchronous, so the publish
        // above routinely ran while the proxy had no address yet and produced an
        // empty configuration — meaning traffic quietly used the phone's own
        // network while the mode said otherwise. Publishing again the moment the
        // port exists closes that window instead of relying on the gate check to
        // notice, which it did not do when it gave up early.
        guard mode.usesLoopbackProxy else { return }
        let epoch = routeEpoch
        loopbackPublishTask = Task { [weak self] in
            guard let self else { return }
            let isReady = await self.loopback.waitUntilReady(timeout: Self.loopbackBindTimeout)
            guard !Task.isCancelled, epoch == self.routeEpoch, isReady else { return }
            guard self.webKitProxyConfigurations.isEmpty, !self.isOnFallback else { return }
            self.publishTransport(cancelInFlight: false)
        }
    }

    /// How long the local proxy gets to bind before the route is treated as down.
    private static let loopbackBindTimeout: TimeInterval = 5

    /// The loopback strategy Encrypted DNS runs with right now.
    private var dohStrategy: LoopbackSocksProxy.Strategy {
        dnsRotates
            ? .dohRotating
            : .doh(dnsResolver, fallbacks: DNSResolverPresets.fallbacks(for: dnsResolver))
    }

    /// Points WebKit and the app session at whatever should carry traffic now.
    ///
    /// Every lane reads `webKitProxyConfigurations` when it is created and
    /// configures its own data store directly. There is deliberately no global
    /// `WKWebsiteDataStore` update here: a "set every store" call made the app
    /// look like it had configured browsers it had never built, and a lane
    /// created later would miss it anyway.
    private func publishTransport(cancelInFlight: Bool) {
        webKitProxyConfigurations = isOnFallback ? [] : loopbackConfigurations()
        routeGeneration &+= 1
        refreshProxySnapshot()
        rebuildSessions(cancelInFlight: cancelInFlight)
    }

    /// The loopback endpoint for a bound port, or nothing at all.
    ///
    /// Pure and `static` so the rule that matters here can be tested directly: a
    /// proxy that has not bound yet reports port 0, and turning that into an
    /// endpoint would point every lane at a socket that does not exist.
    static func proxyEndpoint(forPort port: UInt16) -> NWEndpoint? {
        guard port > 0, let resolved = NWEndpoint.Port(rawValue: port) else { return nil }
        return .hostPort(host: "127.0.0.1", port: resolved)
    }

    private func loopbackConfigurations() -> [ProxyConfiguration] {
        guard let endpoint = Self.proxyEndpoint(forPort: loopback.snapshot.port) else { return [] }
        return [ProxyConfiguration(socksv5Proxy: endpoint)]
    }

    private func rebuildSessions(cancelInFlight: Bool) {
        let retired = appSession

        let work = URLSessionConfiguration.ephemeral
        work.timeoutIntervalForRequest = 30
        // A brief outage should delay a check, not fail it.
        work.waitsForConnectivity = true
        work.timeoutIntervalForResource = 120
        work.proxyConfigurations = webKitProxyConfigurations.map { $0 }
        appSession = URLSession(configuration: work)

        // The retired session is deliberately never invalidated.
        //
        // Callers are handed `appSession` and only *then* suspend:
        // `authorizedSession()` is an await, and the `data(for:)` that follows
        // it is another. Invalidating inside that window does not cancel their
        // work — it makes the next task they create raise an Objective-C
        // exception ("task created in a session that has been invalidated").
        // Swift cannot catch that, so a routine route change killed the app
        // instead of failing one request. Cancelling the tasks gets what a
        // route change actually needs — nothing left running on the old route
        // — while leaving the session able to refuse politely. There is no
        // delegate here, so nothing leaks: the session goes away once its
        // holders and tasks do.
        guard cancelInFlight else {
            // A health transition must not turn a request already on the wire
            // into a failed check. It finishes on the route it started on.
            return
        }
        Self.cancelTraffic(on: retired)
        // A caller that was already past the hand-out resumes and starts its
        // task just after the sweep above. One more pass on a later turn
        // catches that straggler, so a deliberate route change does not leave
        // a request running on the route the user just left.
        Task { @MainActor in
            Self.cancelTraffic(on: retired)
        }
    }

    /// Ends everything a retired session is carrying without closing it to new
    /// tasks — closing it is what used to crash the app.
    private static func cancelTraffic(on session: URLSession) {
        session.getAllTasks { tasks in
            for task in tasks { task.cancel() }
        }
    }

    /// A short-lived session pinned to the route the user *picked*.
    ///
    /// The gate has to measure the chosen route, not whatever is carrying traffic
    /// at this moment. While degraded those are two different things, and probing
    /// with the live session would let a working fallback report the broken route
    /// as healthy — which would make every route label meaningless. Impatient by
    /// design too: the check that decides whether a route is down must not wait
    /// for it to come back.
    private func makePreferredProbeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 15
        config.waitsForConnectivity = false
        config.proxyConfigurations = loopbackConfigurations().map { $0 }
        return URLSession(configuration: config)
    }

    private func refreshProxySnapshot() {
        let snapshot = loopback.snapshot
        proxyPort = snapshot.port
        proxyActiveConnections = snapshot.activeConnections
    }

    // MARK: - Authorization

    /// Authorizes app traffic at the transport boundary and reports which route
    /// will carry it.
    nonisolated static func authorizedSession() async throws -> URLSession {
        try await NetworkController.shared.authorizedSession()
    }

    func authorizedSession() async throws -> URLSession {
        _ = try await authorizeTraffic()
        return appSession
    }

    /// The live session, handed out for a read-only check of the route itself.
    ///
    /// Deliberately not `authorizedSession()`. This is for diagnostics that have
    /// to measure *the same connection a report would take* — on a proxy route
    /// the phone's own address and the address a report arrives from are two
    /// different things, and only the second one is worth asking about. Going
    /// through the authorising path instead would be wrong twice over: Strict
    /// could refuse the very check meant to explain why, and a diagnostic read
    /// would be recorded as work having been authorised.
    func currentRouteSession() -> URLSession { appSession }

    /// Bumped whenever what actually carries traffic changes.
    ///
    /// Exposed so a cached measurement of the route can tell that it is stale
    /// without having to re-measure to find out.
    var liveRouteGeneration: UInt64 { routeGeneration }

    /// Authorizes outbound work immediately before it starts.
    ///
    /// By default this does not refuse for connection reasons. The chosen route
    /// is used while it is up, the phone's own network carries the work while it
    /// is not, and the returned stamp records which happened so the result can
    /// be labelled truthfully. Strict mode refuses instead.
    ///
    /// `expectedEpoch` ties a WebView to the exact route it was configured with,
    /// and a mismatch still throws in both modes: that only happens when the
    /// user deliberately changed the route mid-request.
    @discardableResult
    func authorizeTraffic(expectedEpoch: UInt64? = nil) async throws -> RouteStamp {
        let epoch = routeEpoch
        if let expectedEpoch, expectedEpoch != epoch {
            throw NetworkAccessError.routeChanged
        }

        // A route that has not been checked yet is not a route that has failed.
        // Without this the first card of a session would take a fallback while
        // the app was still busy proving the route it was told to use.
        await awaitInitialCheck(timeout: isStrict ? 10 : 5)
        guard epoch == routeEpoch else { throw NetworkAccessError.routeChanged }

        if isStrict {
            if !isPreferredRouteUp {
                healLoopbackIfNeeded()
                await refreshGate(for: epoch)
            }
            guard epoch == routeEpoch else { throw NetworkAccessError.routeChanged }
            guard isPreferredRouteUp else {
                throw NetworkAccessError.blocked(blockReason ?? "The chosen route is not ready")
            }
            return stamp(isPreferred: true)
        }

        if isPreferredRouteUp {
            preferredRouteDownSince = nil
            leaveFallback(announcing: "Back on \(preferredLabel)")
            // A Mullvad proof past its life is refreshed in the background rather
            // than made to hold up a paid check. The path monitor is what catches
            // a tunnel actually dropping, and it does so within about a second.
            if mode == .mullvad, !hasFreshMullvadProof {
                refreshGateInBackground()
            }
            return stamp(isPreferred: true)
        }

        // The chosen route is not available. Work continues, labelled — after
        // one bounded recheck inside the grace window, so a momentary reconnect
        // is not paid for with an unnecessary flip to Direct.
        healLoopbackIfNeeded()
        if !isOnFallback {
            let downSince = preferredRouteDownSince ?? ContinuousClock.now
            if preferredRouteDownSince == nil {
                preferredRouteDownSince = downSince
            }
            if ContinuousClock.now - downSince < .seconds(Self.fallbackGracePeriod) {
                await refreshGate(for: epoch)
                guard epoch == routeEpoch else { throw NetworkAccessError.routeChanged }
                if isPreferredRouteUp {
                    preferredRouteDownSince = nil
                    return stamp(isPreferred: true)
                }
                // The in-window recheck failed but the grace has not run out:
                // wait out the remainder and check once more, matching the line
                // reconcileHealth holds, so one flapping probe cannot flip the
                // route to Direct ahead of schedule.
                let remaining = Self.fallbackGracePeriod - (ContinuousClock.now - downSince).inSeconds
                if remaining > 0 {
                    try await Task.sleep(for: .seconds(remaining))
                    try Task.checkCancellation()
                    guard epoch == routeEpoch else { throw NetworkAccessError.routeChanged }
                    await refreshGate(for: epoch)
                    guard epoch == routeEpoch else { throw NetworkAccessError.routeChanged }
                    if isPreferredRouteUp {
                        preferredRouteDownSince = nil
                        return stamp(isPreferred: true)
                    }
                }
            }
        }
        try Task.checkCancellation()
        // A route that has not answered yet is described as exactly that. Saying
        // it is "unavailable" would be a guess, and the recovery loop routinely
        // proves that guess wrong a few seconds later.
        let reason: String
        if case .checking = gate {
            reason = "it has not answered yet"
        } else {
            reason = blockReason ?? gate.detail
        }
        enterFallback(reason: reason)
        return stamp(isPreferred: false)
    }

    /// Whether the chosen route is carrying traffic.
    ///
    /// Strict demands a live Mullvad proof. The default accepts the last one and
    /// leans on `NWPathMonitor`, which sees the tunnel interface disappear the
    /// moment it does — a far tighter signal than a thirty-second timer.
    private var isPreferredRouteUp: Bool {
        guard gate.isOpen else { return false }
        guard mode == .mullvad, isStrict else { return true }
        return hasFreshMullvadProof
    }

    /// Waits briefly for a route check that is already running.
    private func awaitInitialCheck(timeout: TimeInterval) async {
        guard case .checking = gate else { return }
        let deadline = Date().addingTimeInterval(timeout)
        while case .checking = gate, Date() < deadline {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(80))
        }
    }

    /// The stamp to record on work authorized right now.
    func stamp(isPreferred: Bool) -> RouteStamp {
        RouteStamp(
            mode: mode,
            isPreferred: isPreferred || !mode.canFallBack,
            label: isPreferred || !mode.canFallBack ? preferredLabel : "Direct"
        )
    }

    /// The stamp for the route in use at this moment, without authorizing.
    var currentStamp: RouteStamp {
        stamp(isPreferred: !isOnFallback)
    }

    // MARK: - Fallback and recovery

    /// Moves work onto the phone's own network without disturbing anything in
    /// flight.
    private func enterFallback(reason: String) {
        guard !isStrict, mode.canFallBack, !isOnFallback else { return }
        isOnFallback = true
        fallbackReason = reason
        publishTransport(cancelInFlight: false)
        announce("\(mode.displayName) is unavailable (\(reason)) — continuing on the phone's network and re-establishing it in the background")
        startRecoveryLoop()
    }

    /// Returns work to the chosen route.
    private func leaveFallback(announcing message: String, force: Bool = false) {
        guard isOnFallback else { return }
        // Restoring a mode that routes through the local proxy is only real if
        // that proxy is actually listening — unless Strict is forcing it, where
        // an unusable route is meant to block rather than fall back.
        guard force || !mode.usesLoopbackProxy || loopback.snapshot.isReady else { return }
        isOnFallback = false
        fallbackReason = nil
        publishTransport(cancelInFlight: false)
        stopRecoveryLoop()
        announce(message)
    }

    /// Re-tries the chosen route in the background while it is degraded.
    private func startRecoveryLoop() {
        guard recoveryTask == nil else { return }
        recoveryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: NetworkController.recoveryInterval)
                guard let self, !Task.isCancelled else { return }
                guard self.isOnFallback || self.gate.isBlocked else {
                    self.stopRecoveryLoop()
                    return
                }
                self.healLoopbackIfNeeded()
                await self.refreshGate(for: self.routeEpoch)
            }
        }
    }

    private func stopRecoveryLoop() {
        recoveryTask?.cancel()
        recoveryTask = nil
    }

    /// Restarts the local proxy when it has stopped listening.
    ///
    /// The listener can be torn down by the system while the app is suspended.
    /// Without this, the mode it serves would stay unusable until the user
    /// changed a setting to force a restart.
    private func healLoopbackIfNeeded() {
        guard mode.usesLoopbackProxy, !loopback.snapshot.isReady else { return }
        // A restart binds a new port and a new listener, so the handshake proof
        // taken against the old one has expired. Keeping it would mean the one
        // check that exists to catch a broken route is skipped in exactly the
        // case where the route has just been rebuilt.
        hasProvenLoopbackHandshake = false
        switch mode {
        case .encryptedDNS:
            loopback.start(strategy: dohStrategy)
        case .socks5:
            guard socks.isComplete else { return }
            loopback.start(strategy: .relay(
                host: socks.trimmedHost,
                port: UInt16(clamping: socks.port),
                username: socks.username.isEmpty ? nil : socks.username,
                password: socksPassword
            ))
        case .direct, .mullvad:
            break
        }
    }

    /// Called when a routed request fails, so the route is re-checked at once
    /// rather than at the next scheduled tick.
    ///
    /// Rate-limited: a run at high concurrency can produce a burst of failures
    /// from one cause, and each of them asking for a fresh proof would be its
    /// own small denial of service.
    func noteRouteTrouble(_ detail: String) {
        guard mode.canFallBack, !isOnFallback else { return }
        let now = Date()
        guard now.timeIntervalSince(lastTroubleReport ?? .distantPast) > Self.troubleReportInterval else { return }
        lastTroubleReport = now
        refreshGateInBackground()
    }

    // MARK: - Path monitoring

    /// Watches the system's network path so a dropped tunnel is noticed
    /// immediately rather than at the next request.
    private func startPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            // Everything crossing into the actor here is a value type: NWPath
            // itself stays on the monitor's queue.
            let isSatisfied = path.status == .satisfied
            let usesTunnel = path.usesInterfaceType(.other)
            let interfaces = path.availableInterfaces.map(\.name).sorted().joined(separator: ",")
            let signature = "\(isSatisfied)|\(usesTunnel)|\(interfaces)"
            Task { @MainActor [weak self] in
                self?.pathDidChange(signature: signature, isSatisfied: isSatisfied, usesTunnel: usesTunnel)
            }
        }
        monitor.start(queue: pathQueue)
        pathMonitor = monitor
    }

    private func pathDidChange(signature: String, isSatisfied: Bool, usesTunnel: Bool) {
        hasNetworkPath = isSatisfied
        hasTunnelInterface = usesTunnel

        let previous = lastPathSignature
        lastPathSignature = signature
        // The first callback is the baseline, not a change.
        guard let previous, previous != signature else { return }
        guard mode.canFallBack else { return }

        announce(isSatisfied
            ? "The network path changed — rechecking \(mode.displayName)"
            : "The network went away — \(mode.displayName) will be rechecked as soon as it returns")
        guard isSatisfied else { return }
        refreshGateInBackground()
    }

    // MARK: - Gate

    /// Re-checks the chosen route. Results are tied to a route epoch so an old
    /// DNS or SOCKS response can never open a newer, unrelated route.
    func refreshGate() async {
        gateTask?.cancel()
        healLoopbackIfNeeded()
        await refreshGate(for: routeEpoch)
    }

    private func refreshGate(for epoch: UInt64) async {
        await evaluateGate(for: epoch)
        reconcileHealth(for: epoch)
    }

    /// Turns the gate's verdict into a health decision.
    private func reconcileHealth(for epoch: UInt64) {
        guard epoch == routeEpoch else { return }
        if isPreferredRouteUp {
            preferredRouteDownSince = nil
            leaveFallback(announcing: "Back on \(preferredLabel)")
            return
        }
        guard !isStrict, gate.isBlocked else { return }
        // A brief grace before flipping to Direct: a momentary reconnect then
        // costs nothing, while a real outage only delays the flip by seconds.
        if preferredRouteDownSince == nil {
            preferredRouteDownSince = ContinuousClock.now
        }
        let downFor = ContinuousClock.now - (preferredRouteDownSince ?? ContinuousClock.now)
        guard downFor >= .seconds(Self.fallbackGracePeriod) else {
            // Re-check when the grace ends, so the fallback still engages
            // without any traffic having to arrive first.
            scheduleGraceRecheck()
            return
        }
        enterFallback(reason: gate.detail)
    }

    private func scheduleGraceRecheck() {
        gateTask?.cancel()
        let epoch = routeEpoch
        gateTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.fallbackGracePeriod + 1))
            guard let self, !Task.isCancelled, epoch == self.routeEpoch else { return }
            await self.refreshGate(for: epoch)
        }
    }

    private func evaluateGate(for epoch: UInt64) async {
        guard epoch == routeEpoch, !Task.isCancelled else { return }
        gate = .checking
        let checkedMode = mode
        let checkedResolver = dnsResolver
        let checkedSocks = socks
        let checkedPassword = socksPassword

        switch checkedMode {
        case .direct:
            publish(.open(detail: "Direct — the phone's own network, nothing added"), for: epoch)

        case .encryptedDNS:
            let rotating = dnsRotates
            let pool = DNSResolverPresets.rotationPool()
            if rotating {
                // Nothing to rotate through is a blocked route, said plainly.
                // Strict refuses on it; otherwise work falls back with this
                // line attached, which is the whole bargain of a fallback.
                guard !pool.isEmpty else {
                    publish(.blocked(reason: "Every resolver is switched off — turn one back on in the resolver list, or pick one"), for: epoch)
                    return
                }
            } else {
                guard checkedResolver.isValid else {
                    publish(.blocked(reason: "Enter a valid HTTPS DNS resolver address"), for: epoch)
                    return
                }
            }
            guard await loopback.waitUntilReady(timeout: 3) else {
                publish(.blocked(reason: loopback.snapshot.lastError ?? "The local DNS proxy could not start"), for: epoch)
                return
            }
            guard activateReadyLoopback(for: epoch) else { return }
            let resolution: DoHResolution?
            if rotating {
                resolution = await DoHWireResolver.resolveRotating(hostname: PPSREndpoint.host, pool: pool)
            } else {
                resolution = await DoHWireResolver.resolveWithFallback(
                    hostname: PPSREndpoint.host,
                    primary: checkedResolver,
                    fallbacks: DNSResolverPresets.fallbacks(for: checkedResolver)
                )
            }
            if let resolution {
                let address = resolution.addresses.first ?? "?"
                // Order matters: the lookup is checked first so a resolver that
                // is simply not answering is named as that, rather than
                // surfacing as a mysterious refused connection from the proxy
                // that was only trying to resolve the same name.
                if let handshakeFailure = await proveLoopbackHandshake(for: epoch) {
                    publish(.blocked(reason: handshakeFailure), for: epoch)
                    return
                }
                guard let routeDetail = await probeConfiguredRoute(for: epoch) else {
                    publish(.blocked(reason: "The resolver answered, but HTTPS could not pass through the local DNS route"), for: epoch)
                    return
                }
                let answered = resolution.resolverName ?? checkedResolver.name
                if rotating {
                    let poolNote = pool.count == 1
                        ? "Rotating across 1 resolver — nothing to rotate until another is switched on"
                        : "Rotating across \(pool.count) resolvers"
                    publish(.open(detail: "\(poolNote) · \(answered) resolved \(PPSREndpoint.host) → \(address) in \(resolution.latencyMs)ms · \(routeDetail)"), for: epoch)
                } else {
                    publish(.open(detail: "\(answered) resolved \(PPSREndpoint.host) → \(address) in \(resolution.latencyMs)ms · \(routeDetail)"), for: epoch)
                }
            } else if rotating {
                publish(.blocked(reason: "None of the \(pool.count) enabled resolver\(pool.count == 1 ? "" : "s") answered for \(PPSREndpoint.host)"), for: epoch)
            } else {
                publish(.blocked(reason: "\(checkedResolver.name) and all fallbacks did not answer for \(PPSREndpoint.host)"), for: epoch)
            }

        case .socks5:
            guard checkedSocks.isComplete else {
                publish(.blocked(reason: "Enter a SOCKS5 host and port first"), for: epoch)
                return
            }
            guard await loopback.waitUntilReady(timeout: 3) else {
                publish(.blocked(reason: loopback.snapshot.lastError ?? "The local SOCKS5 relay could not start"), for: epoch)
                return
            }
            guard activateReadyLoopback(for: epoch) else { return }
            let result = await LoopbackSocksProxy.probe(
                host: checkedSocks.trimmedHost,
                port: UInt16(clamping: checkedSocks.port),
                username: checkedSocks.username.isEmpty ? nil : checkedSocks.username,
                password: checkedPassword
            )
            switch result {
            case .success(let probe):
                guard let routeDetail = await probeConfiguredRoute(for: epoch) else {
                    publish(.blocked(reason: "The proxy handshake passed, but HTTPS could not pass through the configured route"), for: epoch)
                    return
                }
                publish(.open(detail: "\(checkedSocks.trimmedHost):\(checkedSocks.port) answered in \(probe.latencyMs)ms · \(routeDetail)"), for: epoch)
            case .failure(let error):
                publish(.blocked(reason: "\(checkedSocks.trimmedHost):\(checkedSocks.port) — \(error.localizedDescription)"), for: epoch)
            }

        case .mullvad:
            guard let proof = await MullvadService.connectionProof() else {
                guard epoch == routeEpoch else { return }
                lastProof = nil
                publish(.blocked(reason: "Mullvad's connection check did not answer. Connect to Australia in Mullvad, then Recheck."), for: epoch)
                return
            }
            guard epoch == routeEpoch, mode == checkedMode, !Task.isCancelled else { return }
            lastProof = proof
            if proof.isMullvadExit && proof.isAustralia {
                publish(.open(detail: "Mullvad · \(proof.exitLine)"), for: epoch)
            } else if proof.isMullvadExit {
                publish(.blocked(reason: "On Mullvad but not on Australia — the exit is \(proof.exitLine.isEmpty ? proof.city : proof.exitLine), \(proof.country). Set Australia in Mullvad, then Recheck."), for: epoch)
            } else {
                let who = proof.organization.map { " (\($0))" } ?? ""
                publish(.blocked(reason: "Not on Mullvad — traffic is leaving from \(proof.ip)\(who). Connect in Mullvad, then Recheck."), for: epoch)
            }
        }
        refreshProxySnapshot()
    }

    /// The launch self-check: one full handshake through the local proxy,
    /// delivered as two separate pieces.
    ///
    /// That shape is deliberate. A greeting and a request arriving separately
    /// is what the DoH round-trip makes routine and what used to kill the
    /// process outright, so it is the shape worth proving before the route
    /// carries anything real. A failure here is reported as a blocked gate,
    /// which — outside Strict — moves work to the phone's own network with a
    /// reason attached, instead of letting the route take the app down with it.
    ///
    /// - Returns: `nil` when the route is sound, or a sentence naming what
    ///   went wrong.
    private func proveLoopbackHandshake(for epoch: UInt64) async -> String? {
        guard !hasProvenLoopbackHandshake else { return nil }
        let port = loopback.snapshot.port
        guard port != 0 else {
            return "The local DNS proxy is not listening on a port"
        }
        let result = await LoopbackHandshakeProbe.run(port: port, pattern: .staged, timeout: 12)
        guard epoch == routeEpoch, !Task.isCancelled else { return nil }
        switch result {
        case .success:
            hasProvenLoopbackHandshake = true
            return nil
        case .failure(let error):
            return "The encrypted route did not complete a connection — \(error.localizedDescription)"
        }
    }

    private func probeConfiguredRoute(for epoch: UInt64) async -> String? {
        guard epoch == routeEpoch, !Task.isCancelled else { return nil }
        var request = URLRequest(
            url: PPSREndpoint.origin,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: 10
        )
        request.httpMethod = "HEAD"
        let session = makePreferredProbeSession()
        defer { session.invalidateAndCancel() }
        let stopwatch = Stopwatch()
        do {
            let (_, response) = try await session.data(for: request)
            guard epoch == routeEpoch,
                  let http = response as? HTTPURLResponse,
                  (200..<500).contains(http.statusCode) else { return nil }
            return "routed HTTPS \(http.statusCode) in \(stopwatch.elapsedMs)ms"
        } catch {
            return nil
        }
    }

    private func publish(_ state: GateState, for epoch: UInt64) {
        guard epoch == routeEpoch, !Task.isCancelled else { return }
        gate = state
    }

    private func activateReadyLoopback(for epoch: UInt64) -> Bool {
        guard epoch == routeEpoch, loopback.snapshot.isReady else { return false }
        // While degraded, traffic deliberately does not go through the proxy —
        // but the proxy still has to be reachable for the probe that decides
        // whether the chosen route is back.
        guard !isOnFallback else { return true }
        publishTransport(cancelInFlight: false)
        return !webKitProxyConfigurations.isEmpty
    }

    private func refreshGateInBackground() {
        gateTask?.cancel()
        let epoch = routeEpoch
        gateTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshGate(for: epoch)
        }
    }

    // MARK: - What the app shows

    private var hasFreshMullvadProof: Bool {
        guard isMullvadProven else { return false }
        guard let proof = lastProof else { return false }
        return Date().timeIntervalSince(proof.timestamp) <= Self.mullvadProofLifetime
    }

    /// Whether Mullvad's own check last said this phone leaves via Australia.
    ///
    /// Deliberately separate from permission to send. With Strict off the app
    /// will happily send without this, so the seal in the sheet has to answer
    /// "is Mullvad actually carrying it" rather than "is anything allowed".
    var isMullvadProven: Bool {
        guard let proof = lastProof else { return false }
        return proof.isMullvadExit && proof.isAustralia
    }

    /// How the live route compares with the one that was picked.
    var routeHealth: RouteHealth {
        if !hasStartedRoute {
            return .recovering(reason: "Connecting…")
        }
        if isSafeStartActive {
            return .recovering(reason: "Opened on Direct after the last launch died while starting \(mode.displayName)")
        }
        if isOnFallback {
            return .fallback(reason: fallbackReason ?? gate.detail)
        }
        switch gate {
        case .open:
            return .preferred
        case .checking:
            return .recovering(reason: "Checking \(mode.displayName)…")
        case .blocked(let reason):
            return isStrict ? .blocked(reason: reason) : .recovering(reason: reason)
        }
    }

    /// Whether a run may start.
    ///
    /// Only Strict can refuse. The default keeps working and labels the result.
    var allowTraffic: Bool {
        guard isStrict else { return true }
        return isPreferredRouteUp
    }

    /// The reason to show when Strict refuses a run.
    var blockReason: String? {
        if isStrict, mode == .mullvad, gate.isOpen, !hasFreshMullvadProof {
            return "Mullvad proof expired — Recheck before sending anything"
        }
        return switch gate {
        case .blocked(let reason): reason
        case .checking: "The route is still being checked"
        case .open: nil
        }
    }

    /// The label for the chosen route when it is the one carrying traffic.
    var preferredLabel: String {
        switch mode {
        case .direct:
            return "Direct"
        case .encryptedDNS:
            return dnsRotates ? "DNS · Rotating" : "DNS · \(dnsResolver.name)"
        case .socks5:
            let host = socks.trimmedHost
            return host.isEmpty ? "SOCKS5" : "SOCKS5 · \(host)"
        case .mullvad:
            guard let proof = lastProof, proof.isMullvadExit, proof.isAustralia else { return "Mullvad · Australia" }
            return "Mullvad · \(proof.city.isEmpty ? "Australia" : proof.city)"
        }
    }

    /// The one-line status the chip shows.
    var chipText: String {
        if !hasStartedRoute {
            return "\(mode.shortName) · Connecting"
        }
        if isSafeStartActive {
            return "Direct · Safe start"
        }
        switch routeHealth {
        case .preferred:
            return preferredLabel
        case .recovering:
            return "\(mode.shortName) · Reconnecting"
        case .fallback:
            return "\(mode.shortName) → Direct"
        case .blocked:
            return "\(mode.shortName) · Blocked"
        }
    }

    /// What is carrying traffic at this moment, for the sheet's live line.
    var liveRouteLine: String {
        if !hasStartedRoute {
            return "Now: connecting \(mode.displayName)"
        }
        if isSafeStartActive {
            return "Now: Direct — last launch died starting \(mode.displayName)"
        }
        switch routeHealth {
        case .preferred:
            return "Now: \(preferredLabel)"
        case .recovering:
            return "Now: checking \(mode.displayName) — work continues meanwhile"
        case .fallback:
            return "Now: the phone's own network · picked: \(mode.displayName)"
        case .blocked:
            return "Now: nothing is sent · picked: \(mode.displayName)"
        }
    }

    // MARK: - Route events

    /// The last thing that happened to the route, for the run log.
    private(set) var lastRouteEvent: String?

    /// Publishes a one-line route event.
    ///
    /// Posted as a notification rather than written into the run log directly:
    /// this class knows nothing about runs, and a route that only explains
    /// itself while a run happens to be on screen explains nothing.
    private func announce(_ message: String) {
        guard message != lastRouteEvent else { return }
        lastRouteEvent = message
        NotificationCenter.default.post(
            name: .networkRouteEvent,
            object: nil,
            userInfo: [NetworkController.routeEventMessageKey: message]
        )
    }

    static let routeEventMessageKey = "message"

    // MARK: - Mullvad actions

    /// Opens Mullvad's official App Store page. Mullvad does not publish a
    /// supported iOS deep link for connect/open actions, so an invented scheme
    /// would be unreliable. The App Store page presents Open when installed.
    func openMullvadApp() {
        guard let storeURL = URL(string: "https://apps.apple.com/app/mullvad-vpn/id1488466513") else { return }
        UIApplication.shared.open(storeURL)
    }

    func recheck() async {
        await refreshGate()
    }

    /// Loads the live Australian relay list.
    func fetchRelays() async {
        isLoadingRelays = true
        relays = await MullvadService.fetchAustraliaRelays()
        if let mullvadServer, !relays.contains(where: { $0.hostname == mullvadServer }) {
            self.mullvadServer = nil
        }
        isLoadingRelays = false
    }

    /// The relay a handout should target: the chosen one, or the first active
    /// Australian relay as "automatic".
    var chosenRelay: MullvadRelay? {
        if let mullvadServer, let chosen = relays.first(where: { $0.hostname == mullvadServer }) {
            return chosen
        }
        return relays.first
    }

    /// Registers a device and writes a WireGuard config for the chosen relay.
    ///
    /// The returned file contains a private key, so it is only ever handed to
    /// the system share sheet — never written into the app's documents.
    func exportWireGuardConfig() async throws -> URL {
        guard let account = mullvadAccountNumber else {
            throw ConnectionError.missingAccount
        }
        guard let accessToken = await MullvadService.accessToken(for: account) else {
            throw ConnectionError.invalidAccount
        }
        guard let keys = MullvadService.generateKeyPair() else {
            throw ConnectionError.keyGeneration
        }
        guard let device = await MullvadService.createDevice(accessToken: accessToken, pubkey: keys.publicKey) else {
            throw ConnectionError.deviceRegistration
        }
        guard let relay = chosenRelay else {
            throw ConnectionError.noRelays
        }
        let config = MullvadService.wireGuardConfig(device: device, relay: relay, privateKey: keys.privateKey)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ppsr-\(relay.hostname).conf")
        try config.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: url.path
        )
        return url
    }

    enum NetworkAccessError: LocalizedError {
        case blocked(String)
        case routeChanged

        var errorDescription: String? {
            switch self {
            case .blocked(let reason): reason
            case .routeChanged: "The connection route changed before the request started"
            }
        }
    }

    enum ConnectionError: LocalizedError {
        case missingAccount
        case invalidAccount
        case keyGeneration
        case deviceRegistration
        case noRelays

        var errorDescription: String? {
            switch self {
            case .missingAccount: "Enter your Mullvad account number first"
            case .invalidAccount: "Mullvad rejected the account number"
            case .keyGeneration: "Could not generate a WireGuard key"
            case .deviceRegistration: "Mullvad could not register this device"
            case .noRelays: "No Australian relays loaded — refresh the list and try again"
            }
        }
    }

    // MARK: - User-requested tests

    /// Runs the DNS test shown in the sheet: the chosen resolver must answer
    /// for the PPSR host.
    func testDNS() async {
        probeTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            self.isProbing = true
            defer { self.isProbing = false }
            let epoch = self.routeEpoch
            let checkedResolver = self.dnsResolver
            if self.dnsRotates {
                let pool = DNSResolverPresets.rotationPool()
                if let resolution = await DoHWireResolver.resolveRotating(hostname: PPSREndpoint.host, pool: pool) {
                    guard !Task.isCancelled, epoch == self.routeEpoch else { return }
                    self.probeResult = "\(resolution.resolverName ?? "A rotated resolver") resolved \(PPSREndpoint.host) → \(resolution.addresses.first ?? "?") in \(resolution.latencyMs)ms"
                } else if !Task.isCancelled, epoch == self.routeEpoch {
                    self.probeResult = pool.isEmpty
                        ? "Every resolver is switched off — nothing to rotate through"
                        : "None of the \(pool.count) enabled resolvers answered — check the network"
                }
                return
            }
            if let resolution = await DoHWireResolver.resolve(hostname: PPSREndpoint.host, using: checkedResolver) {
                guard !Task.isCancelled, epoch == self.routeEpoch else { return }
                self.probeResult = "Resolved \(PPSREndpoint.host) → \(resolution.addresses.first ?? "?") in \(resolution.latencyMs)ms"
            } else if !Task.isCancelled, epoch == self.routeEpoch {
                self.probeResult = "\(checkedResolver.name) did not answer — check the address and network"
            }
        }
        probeTask = task
        await task.value
    }

    /// Runs the SOCKS5 test shown in the sheet: a real handshake plus a
    /// CONNECT through the configured proxy.
    func testSocks() async {
        probeTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            self.isProbing = true
            defer { self.isProbing = false }
            guard self.socks.isComplete else {
                self.probeResult = "Enter a host and port first"
                return
            }
            let epoch = self.routeEpoch
            let checkedSocks = self.socks
            let result = await LoopbackSocksProxy.probe(
                host: checkedSocks.trimmedHost,
                port: UInt16(clamping: checkedSocks.port),
                username: checkedSocks.username.isEmpty ? nil : checkedSocks.username,
                password: self.socksPassword
            )
            guard !Task.isCancelled, epoch == self.routeEpoch else { return }
            switch result {
            case .success(let probe):
                self.probeResult = "\(checkedSocks.trimmedHost):\(checkedSocks.port) accepted the connection in \(probe.latencyMs)ms"
            case .failure(let error):
                self.probeResult = error.localizedDescription
            }
        }
        probeTask = task
        await task.value
    }
}

extension Notification.Name {
    /// The user changed the route. In-flight work on the old route is abandoned.
    static let networkRouteDidChange = Notification.Name("PPSRNetworkRouteDidChange")

    /// Something happened to the route's health, for the run log. Never a reason
    /// to abandon work.
    static let networkRouteEvent = Notification.Name("PPSRNetworkRouteEvent")
}
