import Foundation
import Network
import os

/// A SOCKS5 server bound to 127.0.0.1 that all app traffic can be pointed at.
///
/// Two upstream strategies, both real:
/// - `.doh`: hostnames are resolved through a chosen DoH resolver, then the
///   connection is opened directly to the resolved address.
/// - `.relay`: the CONNECT request is forwarded to a remote SOCKS5 proxy
///   (with optional username/password auth) exactly as received.
///
/// This is what makes Encrypted DNS mode real on iOS. WKWebView has no
/// per-app DNS API, but it does have a per-app proxy API, so the browser's
/// names are resolved by this process over HTTPS. The same proxy carries
/// `URLSession` traffic, so one code path covers both.
///
/// State lives behind an `OSAllocatedUnfairLock` and every Network.framework
/// callback runs on the proxy's own serial queue, which is what lets this class
/// stay off the main actor.
///
/// `OSAllocatedUnfairLock` (iOS 16+) is used instead of `Synchronization.Mutex`
/// (Swift 6.0 / iOS 18+) because it has been available longer and is thoroughly
/// battle-tested in every runtime, including the Rork preview's guest
/// environment. The API is identical: `withLock { (inout State) in ... }`.
nonisolated final class LoopbackSocksProxy: @unchecked Sendable {

    enum Strategy: Sendable {
        /// The primary resolver plus all built-in fallbacks, so a DNS request
        /// that fails on one provider rotates to the next instead of failing.
        case doh(DNSResolver, fallbacks: [DNSResolver])
        /// Every lookup starts from a random enabled preset. The pool is read
        /// at lookup time from `DNSResolverPresets.rotationPool()`, so a
        /// resolver switched off mid-run leaves the pool at once.
        case dohRotating
        case relay(host: String, port: UInt16, username: String?, password: String?)
    }

    struct Snapshot: Sendable {
        var port: UInt16 = 0
        var activeConnections: Int = 0
        var lastError: String?
        var isReady: Bool = false
    }

    /// A parsed SOCKS5 CONNECT request, kept whole so a relay can forward it
    /// byte-for-byte without re-resolving anything.
    struct SocksRequest: Sendable {
        let host: String?
        let port: UInt16
        let atyp: UInt8
        /// The address exactly as received: 4/16 raw bytes, or the
        /// length-prefixed domain. Ready to be embedded in a forwarded request.
        let rawAddress: Data

        var isNumeric: Bool { atyp == 1 || atyp == 4 }
    }

    enum SocksError: Error, LocalizedError, Sendable {
        case upstreamUnreachable(String)
        case authRejected
        case connectionRejected(UInt8)
        case malformedReply
        case cancelled

        var errorDescription: String? {
            switch self {
            case .upstreamUnreachable(let detail): "Proxy unreachable — \(detail)"
            case .authRejected: "The proxy rejected the username and password"
            case .connectionRejected(let code): "The proxy refused the connection (SOCKS5 code \(code))"
            case .malformedReply: "The proxy answered in a way SOCKS5 does not allow"
            case .cancelled: "The proxy test was cancelled"
            }
        }
    }

    /// The result of a full probe: handshake, auth, remote DNS, and a CONNECT
    /// to the real PPSR host, which proves the proxy can carry relevant traffic.
    struct ProbeResult: Sendable {
        let latencyMs: Int
    }

    // MARK: - State

    private struct State {
        var listener: NWListener?
        var port: UInt16 = 0
        var activeConnections: Int = 0
        var lastError: String?
        var strategy: Strategy?
        var isReady: Bool = false
        var sessions: [UUID: ClientSession] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    let queue = DispatchQueue(label: "com.ppsr.loopback-proxy", qos: .userInitiated)

    /// How long a client may take to complete its SOCKS5 handshake.
    private static let handshakeTimeout: TimeInterval = 20

    var snapshot: Snapshot {
        state.withLock {
            Snapshot(
                port: $0.port,
                activeConnections: $0.activeConnections,
                lastError: $0.lastError,
                isReady: $0.isReady
            )
        }
    }

    // MARK: - Lifecycle

    /// (Re)starts the listener with a new strategy. Safe to call at any time:
    /// an existing listener is torn down first.
    func start(strategy: Strategy) {
        stop()

        let parameters = NWParameters.tcp
        // `NWListener(using:on:)` listens on every interface. Requiring loopback
        // and asking the kernel for an available port avoids both LAN exposure and
        // races over a guessed fixed port.
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        // A restart can land while the previous socket is still winding down.
        // Without this the rebind fails and the mode stays down until something
        // else happens to force another attempt.
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else {
            state.withLock { state in
                state.strategy = strategy
                state.lastError = "Could not create the local routing proxy"
            }
            return
        }

        listener.stateUpdateHandler = { [weak self, weak listener] listenerState in
            guard let listener else { return }
            self?.queue.async { self?.listenerDidChange(listenerState, listener: listener) }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handleIncoming(connection)
        }

        // Published *before* the bind is started, not after.
        //
        // `listener.start(queue:)` delivers `.ready` on `queue`, and binding an
        // ephemeral loopback port is fast enough that it routinely lands before
        // this method returns. `listenerDidChange` ignores any listener that is
        // not the published one, so assigning this afterwards meant the genuine
        // ready event was thrown away and the bound port was never recorded —
        // leaving the mode looking like it had failed to start every single time,
        // which then drove an endless degrade/recheck cycle.
        state.withLock { state in
            state.strategy = strategy
            state.lastError = nil
            state.listener = listener
            state.port = 0
            state.isReady = false
        }

        listener.start(queue: queue)
    }

    func stop() {
        let stopped = state.withLock { state -> (NWListener?, [ClientSession]) in
            let existing = state.listener
            let sessions = Array(state.sessions.values)
            state.listener = nil
            state.port = 0
            state.isReady = false
            state.sessions.removeAll()
            state.activeConnections = 0
            return (existing, sessions)
        }
        stopped.0?.cancel()
        for session in stopped.1 { session.cancel() }
    }

    /// Waits for the asynchronous bind to finish. A constructed `NWListener`
    /// is not proof that its port is actually available.
    func waitUntilReady(timeout: TimeInterval) async -> Bool {
        // Monotonic: a clock correction arriving mid-wait must not end the wait
        // early, nor extend it into a hang.
        let started = ContinuousClock.now
        while ContinuousClock.now - started < .seconds(timeout) {
            if Task.isCancelled { return false }
            if snapshot.isReady { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return snapshot.isReady
    }

    private func listenerDidChange(_ listenerState: NWListener.State, listener: NWListener) {
        switch listenerState {
        case .failed(let error):
            state.withLock { state in
                state.lastError = error.localizedDescription
                state.port = 0
                state.isReady = false
            }
        case .ready:
            guard let boundPort = listener.port?.rawValue else {
                state.withLock { state in
                    state.lastError = "The local routing proxy did not receive a port"
                    state.port = 0
                    state.isReady = false
                }
                listener.cancel()
                return
            }
            state.withLock { state in
                guard state.listener === listener else { return }
                state.port = boundPort
                state.isReady = true
                state.lastError = nil
            }
        case .cancelled:
            break
        default:
            break
        }
    }

    // MARK: - Incoming connections

    private func handleIncoming(_ client: NWConnection) {
        let strategy = state.withLock { $0.strategy }
        guard let strategy else {
            client.cancel()
            return
        }
        let session = ClientSession(proxy: self, client: client, strategy: strategy)
        state.withLock { state in
            state.activeConnections += 1
            state.sessions[session.id] = session
        }
        session.begin()
    }

    /// Runs a real end-to-end probe against a remote SOCKS5 server: TCP
    /// connect, method/auth negotiation, remote DNS, and a CONNECT to PPSR.
    ///
    /// This is the "actually opens a socket" test the sheet's Test button and
    /// the route gate both rely on. The gate uses it to decide whether the chosen
    /// route is carrying traffic or whether work should continue on a labelled
    /// fallback while this proxy is re-established.
    static func probe(
        host: String,
        port: UInt16,
        username: String?,
        password: String?
    ) async -> Result<ProbeResult, SocksError> {
        let queue = DispatchQueue(label: "com.ppsr.socks-probe", qos: .userInitiated)
        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 1080,
            using: .tcp
        )

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let stopwatch = Stopwatch()
            let target = PPSREndpoint.host
            let targetBytes = Data(target.utf8)
            var rawAddress = Data([UInt8(targetBytes.count)])
            rawAddress.append(targetBytes)
            let request = SocksRequest(
                host: target,
                port: 443,
                atyp: 3,
                rawAddress: rawAddress
            )
            let connector = SocksRelayConnector(
                queue: queue,
                connection: connection,
                request: request,
                username: username,
                password: password
            ) { result in
                let latency = stopwatch.elapsedMs
                connection.cancel()
                continuation.resume(returning: result.map { ProbeResult(latencyMs: latency) })
            }
                connector.begin()
            }
        } onCancel: {
            connection.cancel()
        }
    }

    // MARK: - Per-client session

    private enum Stage {
        case greeting
        case request
        /// The CONNECT has been parsed and the upstream is being opened. Anything
        /// the client sends now is pipelined payload, not another request, and is
        /// held until there is somewhere to put it.
        case awaitingUpstream
        case connected
    }

    /// The most unrouted data a session will hold before it is treated as abuse.
    ///
    /// Reached only by a client that never completes its handshake or that
    /// pipelines megabytes ahead of the CONNECT reply. Once relaying starts,
    /// nothing is buffered here at all — each chunk is handed straight to the
    /// far end and the next read waits for it.
    private static let maximumHeldBytes = 256 * 1024

    private final class ClientSession: @unchecked Sendable {
        let id = UUID()
        private let proxy: LoopbackSocksProxy
        private let client: NWConnection
        private let strategy: Strategy
        private let queue: DispatchQueue

        private var stage: Stage = .greeting
        private var buffer = SocksByteBuffer()
        private var pendingRequest: SocksRequest?
        private var upstream: NWConnection?
        private var hasFinished = false
        private var deadlineWorkItem: DispatchWorkItem?

        init(proxy: LoopbackSocksProxy, client: NWConnection, strategy: Strategy) {
            self.proxy = proxy
            self.client = client
            self.strategy = strategy
            self.queue = proxy.queue
        }

        func begin() {
            client.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled:
                    self?.finish()
                default:
                    break
                }
            }
            client.start(queue: queue)
            armDeadline()
            receiveFromClient()
        }

        /// Whether this session still owns the single outstanding client read.
        ///
        /// `NWConnection` hands each delivery to exactly one waiting `receive`,
        /// so two overlapping reads on the same connection split the stream
        /// between them. That is what used to happen here: the handshake loop
        /// kept re-arming while `upstreamReady()` started a second loop for
        /// relaying, so alternate chunks were delivered to the handshake reader,
        /// appended to a buffer nothing drained, and silently dropped. Exactly
        /// one read is outstanding for the life of the connection now, and this
        /// flag is what guarantees it.
        private var hasOutstandingClientRead = false

        func cancel() {
            queue.async { [weak self] in self?.finish() }
        }

        private func armDeadline() {
            let work = DispatchWorkItem { [weak self] in
                self?.fail(replyCode: 1)
            }
            deadlineWorkItem = work
            queue.asyncAfter(deadline: .now() + LoopbackSocksProxy.handshakeTimeout, execute: work)
        }

        private func receiveFromClient() {
            guard !hasFinished, !hasOutstandingClientRead else { return }
            hasOutstandingClientRead = true
            client.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
                guard let self else { return }
                self.hasOutstandingClientRead = false
                guard !self.hasFinished else { return }

                // Relaying: hand the chunk straight to the far end and only ask
                // for the next one once it has been taken, so a fast page cannot
                // queue unbounded data in this process.
                if self.stage == .connected {
                    guard let upstream = self.upstream else {
                        self.finish()
                        return
                    }
                    let isEnding = isComplete || error != nil
                    guard let data, !data.isEmpty else {
                        if isEnding { self.closeWriteToUpstream() } else { self.receiveFromClient() }
                        return
                    }
                    upstream.send(content: data, completion: .contentProcessed { [weak self] sendError in
                        guard let self, !self.hasFinished else { return }
                        if isEnding || sendError != nil {
                            self.closeWriteToUpstream()
                        } else {
                            self.receiveFromClient()
                        }
                    })
                    return
                }

                if let data, !data.isEmpty {
                    self.buffer.append(data)
                    guard self.buffer.count <= LoopbackSocksProxy.maximumHeldBytes else {
                        self.fail(replyCode: 1)
                        return
                    }
                    self.processBuffer()
                }
                if isComplete || error != nil {
                    self.finish()
                } else {
                    self.receiveFromClient()
                }
            }
        }

        /// The client is done sending. Half-closes upstream so the far end sees
        /// the end of the request, then waits for the reply still coming back.
        private func closeWriteToUpstream() {
            guard let upstream else {
                finish()
                return
            }
            upstream.send(content: nil, isComplete: true, completion: .contentProcessed { _ in })
        }

        private func processBuffer() {
            switch stage {
            case .greeting:
                parseGreeting()
            case .request:
                parseRequest()
            case .awaitingUpstream, .connected:
                // Held until the upstream exists, then flushed by `upstreamReady`.
                break
            }
        }

        // MARK: SOCKS5 server side

        private func parseGreeting() {
            // Every read is optional: `nil` means the rest of the greeting has
            // not been delivered yet, so the parser waits instead of guessing.
            guard let version = buffer.byte(at: 0), let advertised = buffer.byte(at: 1) else { return }
            let methodCount = Int(advertised)
            guard let methods = buffer.bytes(in: 2..<(2 + methodCount)) else { return }

            guard version == 5 else {
                finish()
                return
            }
            guard methods.contains(0) else {
                // No acceptable auth method: the only supported method is none.
                fail(replyCode: 0xFF, isGreetingRejection: true)
                return
            }

            buffer.removeFirst(2 + methodCount)
            sendToClient(Data([5, 0]))
            stage = .request
            processBuffer()
        }

        private func parseRequest() {
            guard let version = buffer.byte(at: 0),
                  let command = buffer.byte(at: 1),
                  let atyp = buffer.byte(at: 3) else { return }
            guard version == 5 else {
                finish()
                return
            }
            guard command == 1 else {
                sendReply(code: 7, andFinish: true)
                return
            }

            var needed = 4
            var host: String?
            switch atyp {
            case 1:
                needed += 4
            case 4:
                needed += 16
            case 3:
                guard let labelLength = buffer.byte(at: 4) else { return }
                needed += 1 + Int(labelLength)
            default:
                sendReply(code: 8, andFinish: true)
                return
            }
            needed += 2

            guard let rawAddress = buffer.data(in: 4..<(needed - 2)),
                  let portHigh = buffer.byte(at: needed - 2),
                  let portLow = buffer.byte(at: needed - 1) else { return }
            switch atyp {
            case 1:
                host = rawAddress.map(String.init).joined(separator: ".")
            case 4:
                host = IPv6Formatter.string(from: [UInt8](rawAddress))
            case 3:
                host = String(data: rawAddress.dropFirst(), encoding: .utf8)
            default:
                break
            }
            let port = UInt16(portHigh) << 8 | UInt16(portLow)
            buffer.removeFirst(needed)

            let request = SocksRequest(host: host, port: port, atyp: atyp, rawAddress: rawAddress)
            pendingRequest = request
            // Moved on before the upstream is opened: anything that arrives in
            // the meantime is payload the client pipelined behind its CONNECT,
            // and parsing it as a second request would corrupt the stream.
            stage = .awaitingUpstream
            beginUpstream(request)
        }

        private func beginUpstream(_ request: SocksRequest) {
            switch strategy {
            case .relay(let host, let port, let username, let password):
                guard let upstreamPort = NWEndpoint.Port(rawValue: port) else {
                    sendReply(code: 1, andFinish: true)
                    return
                }
                let connection = NWConnection(host: NWEndpoint.Host(host), port: upstreamPort, using: .tcp)
                upstream = connection
                connection.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.performRelayHandshake(request, username: username, password: password)
                    case .failed:
                        self.sendReply(code: 5, andFinish: true)
                    case .cancelled:
                        self.finish()
                    default:
                        break
                    }
                }
                connection.start(queue: queue)

            case .doh(let resolver, let fallbacks):
                if request.isNumeric, let host = request.host {
                    openUpstream(to: NWEndpoint.Host(host), port: request.port)
                    return
                }
                guard let hostname = request.host, !hostname.isEmpty else {
                    sendReply(code: 1, andFinish: true)
                    return
                }
                // Resolve off this queue: DoH is async I/O and must not stall
                // other sessions' handshakes. Try the primary resolver first,
                // then rotate through fallbacks if it does not answer.
                Task { [weak self] in
                    let resolution = await DoHWireResolver.resolveWithFallback(
                        hostname: hostname, primary: resolver, fallbacks: fallbacks
                    )
                    self?.finishResolving(resolution, port: request.port)
                }

            case .dohRotating:
                if request.isNumeric, let host = request.host {
                    openUpstream(to: NWEndpoint.Host(host), port: request.port)
                    return
                }
                guard let hostname = request.host, !hostname.isEmpty else {
                    sendReply(code: 1, andFinish: true)
                    return
                }
                // The pool is read now, not when the route started, so a
                // resolver switched off a moment ago is already out of it.
                let pool = DNSResolverPresets.rotationPool()
                Task { [weak self] in
                    let resolution = await DoHWireResolver.resolveRotating(hostname: hostname, pool: pool)
                    self?.finishResolving(resolution, port: request.port)
                }
            }
        }

        /// Back on the proxy queue with an answer, or without one.
        private func finishResolving(_ resolution: DoHResolution?, port: UInt16) {
            queue.async { [weak self] in
                guard let self, !self.hasFinished else { return }
                if let resolution, let ip = resolution.addresses.first {
                    self.openUpstream(to: NWEndpoint.Host(ip), port: port)
                } else {
                    // Host unreachable: no resolver could answer.
                    self.sendReply(code: 4, andFinish: true)
                }
            }
        }

        private func openUpstream(to host: NWEndpoint.Host, port: UInt16) {
            guard let upstreamPort = NWEndpoint.Port(rawValue: port) else {
                sendReply(code: 1, andFinish: true)
                return
            }
            let connection = NWConnection(host: host, port: upstreamPort, using: .tcp)
            upstream = connection
            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.upstreamReady()
                case .failed:
                    self.sendReply(code: 5, andFinish: true)
                case .cancelled:
                    self.finish()
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }

        /// The upstream is carrying traffic: answer the client and pipe.
        ///
        /// Only the upstream→client direction starts a reader here. The other
        /// direction is already served by the single client read armed in
        /// `begin()`, which switches from parsing to relaying the moment the
        /// stage becomes `.connected`.
        private func upstreamReady() {
            guard !hasFinished, stage != .connected else { return }
            deadlineWorkItem?.cancel()
            sendToClient(Data([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]))
            stage = .connected
            guard let upstream else { return }
            if !buffer.isEmpty {
                let pipelinedPayload = buffer.drain()
                upstream.send(content: pipelinedPayload, completion: .contentProcessed { _ in })
            }
            // Re-armed in case the client read completed while the upstream was
            // still connecting: the loop above stops when a read returns, and
            // nothing else would start it again.
            receiveFromClient()
            pipe(from: upstream, to: client)
        }

        // MARK: SOCKS5 client side (relay strategy)

        private func performRelayHandshake(_ request: SocksRequest, username: String?, password: String?) {
            guard let upstream else { return }
            let connector = SocksRelayConnector(
                queue: queue,
                connection: upstream,
                request: request,
                username: username,
                password: password
            ) { [weak self] result in
                guard let self, !self.hasFinished else { return }
                switch result {
                case .success:
                    self.upstreamReady()
                case .failure:
                    self.sendReply(code: 5, andFinish: true)
                }
            }
            connector.begin()
        }

        // MARK: Plumbing

        private func sendToClient(_ data: Data) {
            client.send(content: data, completion: .contentProcessed { _ in })
        }

        private func sendReply(code: UInt8, andFinish: Bool) {
            sendToClient(Data([5, code, 0, 1, 0, 0, 0, 0, 0, 0]))
            if andFinish { finish() }
        }

        private func fail(replyCode: UInt8, isGreetingRejection: Bool = false) {
            guard !hasFinished else { return }
            if isGreetingRejection {
                // Method negotiation failed: the reply is version + 0xFF.
                sendToClient(Data([5, 0xFF]))
            } else {
                sendReply(code: replyCode, andFinish: false)
            }
            finish()
        }

        private func pipe(from source: NWConnection, to destination: NWConnection) {
            source.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
                guard let self, !self.hasFinished else { return }

                let continueOrFinish: @Sendable (NWError?) -> Void = { [weak self] sendError in
                    guard let self, !self.hasFinished else { return }
                    if isComplete || error != nil || sendError != nil {
                        destination.send(content: nil, completion: .contentProcessed { _ in
                            destination.cancel()
                            source.cancel()
                            self.finish()
                        })
                    } else {
                        self.pipe(from: source, to: destination)
                    }
                }

                if let data, !data.isEmpty {
                    // Wait for the destination to consume this chunk before reading
                    // another one. Without this backpressure a large page could queue
                    // unbounded data in memory.
                    destination.send(content: data, completion: .contentProcessed(continueOrFinish))
                } else {
                    continueOrFinish(nil)
                }
            }
        }

        private func finish() {
            guard !hasFinished else { return }
            hasFinished = true
            deadlineWorkItem?.cancel()
            client.cancel()
            upstream?.cancel()
            proxy.state.withLock { state in
                state.sessions.removeValue(forKey: id)
                state.activeConnections = max(0, state.activeConnections - 1)
            }
        }
    }
}

/// The SOCKS5 client side of a relay or probe: method negotiation, optional
/// username/password auth, and one CONNECT request.
///
/// Written as its own class so the relay strategy and the standalone proxy
/// test share one implementation — two handshakes would drift.
nonisolated final class SocksRelayConnector: @unchecked Sendable {
    private enum RelayStage {
        case method
        case auth
        case connect
    }

    private let queue: DispatchQueue
    private let connection: NWConnection
    private let request: LoopbackSocksProxy.SocksRequest
    private let username: String?
    private let password: String?
    private let completion: (Result<Void, LoopbackSocksProxy.SocksError>) -> Void

    private var stage: RelayStage = .method
    private var buffer = SocksByteBuffer()
    private var hasFinished = false
    private var timeoutWorkItem: DispatchWorkItem?
    private static let timeout: TimeInterval = 12

    /// Keeps the handshake alive while it is in progress.
    ///
    /// Every callback below captures `self` weakly, deliberately, so a finished
    /// handshake cannot keep anything alive. That left nothing owning the
    /// connector at all: both callers build one, call `begin()`, and let the
    /// local go out of scope, so it could be released before the first reply
    /// came back — and a released connector never calls its completion. The
    /// probe's continuation would then wait forever. It owns itself from
    /// `begin()` until `finish(_:)`, which is the only place the claim is
    /// dropped, so the object lives exactly as long as the handshake does.
    private var activeHandshakeClaim: SocksRelayConnector?

    init(
        queue: DispatchQueue,
        connection: NWConnection,
        request: LoopbackSocksProxy.SocksRequest,
        username: String?,
        password: String?,
        completion: @escaping (Result<Void, LoopbackSocksProxy.SocksError>) -> Void
    ) {
        self.queue = queue
        self.connection = connection
        self.request = request
        self.username = username
        self.password = password
        self.completion = completion
    }

    func begin() {
        activeHandshakeClaim = self
        let timeout = DispatchWorkItem { [weak self] in
            self?.finish(.failure(.upstreamUnreachable("Timed out waiting for the proxy")))
        }
        timeoutWorkItem = timeout
        queue.asyncAfter(deadline: .now() + Self.timeout, execute: timeout)

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.sendGreeting()
            case .failed(let error):
                self.finish(.failure(.upstreamUnreachable(error.localizedDescription)))
            case .cancelled:
                self.finish(.failure(.cancelled))
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func sendGreeting() {
        var methods: [UInt8] = [0x00]
        if username?.isEmpty == false, password?.isEmpty == false {
            methods.append(0x02)
        }
        var greeting = Data([5, UInt8(methods.count)])
        greeting.append(contentsOf: methods)
        connection.send(content: greeting, completion: .contentProcessed { _ in })
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, !self.hasFinished else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.processBuffer()
            }
            if isComplete || error != nil {
                self.finish(.failure(.upstreamUnreachable("The proxy closed the connection")))
            } else if !self.hasFinished {
                self.receive()
            }
        }
    }

    private func processBuffer() {
        switch stage {
        case .method:
            guard let version = buffer.byte(at: 0), let method = buffer.byte(at: 1) else { return }
            guard version == 5 else {
                finish(.failure(.malformedReply))
                return
            }
            buffer.removeFirst(2)
            if method == 0x00 {
                stage = .connect
                sendConnectRequest()
            } else if method == 0x02 {
                stage = .auth
                sendAuth()
            } else if method == 0xFF {
                finish(.failure(.authRejected))
            } else {
                finish(.failure(.malformedReply))
            }

        case .auth:
            guard let replyVersion = buffer.byte(at: 0), let status = buffer.byte(at: 1) else { return }
            guard replyVersion == 1 else {
                finish(.failure(.malformedReply))
                return
            }
            buffer.removeFirst(2)
            guard status == 0 else {
                finish(.failure(.authRejected))
                return
            }
            stage = .connect
            sendConnectRequest()

        case .connect:
            guard let version = buffer.byte(at: 0),
                  let reply = buffer.byte(at: 1),
                  let atyp = buffer.byte(at: 3) else { return }
            guard version == 5 else {
                finish(.failure(.malformedReply))
                return
            }
            var needed = 4
            switch atyp {
            case 1: needed += 4
            case 4: needed += 16
            case 3:
                guard let labelLength = buffer.byte(at: 4) else { return }
                needed += 1 + Int(labelLength)
            default:
                finish(.failure(.malformedReply))
                return
            }
            needed += 2
            guard buffer.count >= needed else { return }
            buffer.removeFirst(needed)
            if reply == 0 {
                finish(.success(()))
            } else {
                finish(.failure(.connectionRejected(reply)))
            }
        }
    }

    private func sendAuth() {
        guard let username, let password else {
            finish(.failure(.authRejected))
            return
        }
        guard let usernameBytes = username.data(using: .utf8),
              let passwordBytes = password.data(using: .utf8) else {
            finish(.failure(.authRejected))
            return
        }
        let limitedUsername = usernameBytes.prefix(255)
        let limitedPassword = passwordBytes.prefix(255)
        var packet = Data([1, UInt8(limitedUsername.count)])
        packet.append(limitedUsername)
        packet.append(UInt8(limitedPassword.count))
        packet.append(limitedPassword)
        connection.send(content: packet, completion: .contentProcessed { _ in })
    }

    private func sendConnectRequest() {
        var packet = Data([5, 1, 0, request.atyp])
        packet.append(request.rawAddress)
        packet.append(UInt8((request.port >> 8) & 0xFF))
        packet.append(UInt8(request.port & 0xFF))
        connection.send(content: packet, completion: .contentProcessed { _ in })
    }

    private func finish(_ result: Result<Void, LoopbackSocksProxy.SocksError>) {
        guard !hasFinished else { return }
        hasFinished = true
        timeoutWorkItem?.cancel()
        completion(result)
        // Released last, and only here: the handshake is over, so nothing should
        // outlive this call.
        activeHandshakeClaim = nil
    }
}

/// Formats 16 raw bytes as an IPv6 string, compressing the longest zero run.
nonisolated enum IPv6Formatter {
    static func string(from bytes: [UInt8]) -> String? {
        guard bytes.count == 16 else { return nil }
        var groups: [UInt16] = []
        for index in stride(from: 0, to: 16, by: 2) {
            groups.append(UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1]))
        }

        var bestStart = -1
        var bestLength = 0
        var index = 0
        while index < 8 {
            if groups[index] == 0 {
                var end = index
                while end < 8 && groups[end] == 0 { end += 1 }
                let length = end - index
                if length > bestLength, length >= 2 {
                    bestLength = length
                    bestStart = index
                }
                index = end
            } else {
                index += 1
            }
        }

        if bestLength >= 2 {
            let left = groups[0..<bestStart].map { String(format: "%x", $0) }.joined(separator: ":")
            let rightStart = bestStart + bestLength
            let right = groups[rightStart...].map { String(format: "%x", $0) }.joined(separator: ":")
            return left + "::" + right
        }
        return groups.map { String(format: "%x", $0) }.joined(separator: ":")
    }
}
