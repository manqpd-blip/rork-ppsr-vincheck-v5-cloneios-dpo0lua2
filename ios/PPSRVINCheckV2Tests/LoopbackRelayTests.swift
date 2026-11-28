import Foundation
import Network
import os
import Testing
@testable import PPSRVINCheckV2

/// A TCP server on 127.0.0.1 that sends back everything it is given.
///
/// Real sockets rather than a fake: the fault this file exists to catch was in
/// how `NWConnection` delivers reads, so anything that stands in for the network
/// would have hidden it.
private final class EchoServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.echo-server")
    private let isReady = OSAllocatedUnfairLock(initialState: false)
    private let connections = OSAllocatedUnfairLock(initialState: [NWConnection]())

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
    }

    var port: UInt16 { listener.port?.rawValue ?? 0 }

    func start() async -> Bool {
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state { self?.isReady.withLock { $0 = true } }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.connections.withLock { $0.append(connection) }
            connection.start(queue: self.queue)
            self.echo(on: connection)
        }
        listener.start(queue: queue)

        for _ in 0..<200 {
            if isReady.withLock({ $0 }), port > 0 { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }

    private func echo(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            if let data, !data.isEmpty {
                connection.send(content: data, completion: .contentProcessed { _ in })
            }
            if isComplete || error != nil {
                connection.cancel()
                return
            }
            self?.echo(on: connection)
        }
    }

    func stop() {
        listener.cancel()
        let open = connections.withLock { current -> [NWConnection] in
            let snapshot = current
            current.removeAll()
            return snapshot
        }
        for connection in open { connection.cancel() }
    }
}

/// A minimal SOCKS5 client, so the proxy is exercised the way a browser does.
private final class TestSocksClient: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "test.socks-client")

    init?(port: UInt16) {
        guard let resolved = NWEndpoint.Port(rawValue: port) else { return nil }
        connection = NWConnection(host: .ipv4(.loopback), port: resolved, using: .tcp)
    }

    func start() async -> Bool {
        let isReady = OSAllocatedUnfairLock(initialState: false)
        let hasFailed = OSAllocatedUnfairLock(initialState: false)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: isReady.withLock { $0 = true }
            case .failed, .cancelled: hasFailed.withLock { $0 = true }
            default: break
            }
        }
        connection.start(queue: queue)

        for _ in 0..<200 {
            if isReady.withLock({ $0 }) { return true }
            if hasFailed.withLock({ $0 }) { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }

    func send(_ data: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                continuation.resume(returning: error == nil)
            })
        }
    }

    /// Reads exactly `count` bytes, or gives up.
    func receive(exactly count: Int) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
    }

    func cancel() { connection.cancel() }
}

struct LoopbackRelayTests {

    /// The fault that made Encrypted DNS useless.
    ///
    /// The handshake read loop kept re-arming after the CONNECT was answered
    /// while `upstreamReady()` started a second loop for relaying. An
    /// `NWConnection` hands each delivery to exactly one waiting `receive`, so
    /// the two loops split the stream between them — and everything the
    /// handshake loop got was appended to a buffer nothing drained. Half the
    /// conversation vanished, and the discarded half grew without limit.
    @Test func theRelayCarriesAWholeConversationWithoutDroppingHalfOfIt() async throws {
        let echo = try EchoServer()
        let echoStarted = await echo.start()
        #expect(echoStarted)
        defer { echo.stop() }

        let proxy = LoopbackSocksProxy()
        proxy.start(strategy: .doh(DNSResolverPresets.defaultResolver, fallbacks: []))
        defer { proxy.stop() }

        let proxyReady = await proxy.waitUntilReady(timeout: 5)
        #expect(proxyReady)
        let proxyPort = proxy.snapshot.port
        #expect(proxyPort > 0)

        let client = try #require(TestSocksClient(port: proxyPort))
        let clientStarted = await client.start()
        #expect(clientStarted)
        defer { client.cancel() }

        // Greeting: SOCKS5, one method offered, "no authentication".
        let greetingSent = await client.send(Data([5, 1, 0]))
        #expect(greetingSent)
        let greetingReply = await client.receive(exactly: 2)
        #expect(greetingReply == Data([5, 0]))

        // CONNECT by numeric address, so no DNS is involved and this stays a
        // test of the relay rather than of the resolver.
        var request = Data([5, 1, 0, 1, 127, 0, 0, 1])
        request.append(UInt8((echo.port >> 8) & 0xFF))
        request.append(UInt8(echo.port & 0xFF))
        let requestSent = await client.send(request)
        #expect(requestSent)
        let connectReply = await client.receive(exactly: 10)
        #expect(connectReply?.prefix(2) == Data([5, 0]))

        // Ten distinct chunks. With two readers racing, the chunks that landed
        // on the wrong one were silently discarded and this never completed.
        var expected = Data()
        for index in 0..<10 {
            let chunk = Data(repeating: UInt8(65 + index), count: 4096)
            expected.append(chunk)
            let chunkSent = await client.send(chunk)
            #expect(chunkSent)
        }

        let echoed = await client.receive(exactly: expected.count)
        #expect(echoed?.count == expected.count)
        #expect(echoed == expected)
    }

    /// A greeting the proxy cannot satisfy is refused in SOCKS5's own terms
    /// rather than left hanging.
    @Test func aClientOfferingNoUsableAuthMethodIsToldSoAndClosed() async throws {
        let proxy = LoopbackSocksProxy()
        proxy.start(strategy: .doh(DNSResolverPresets.defaultResolver, fallbacks: []))
        defer { proxy.stop() }

        let proxyReady = await proxy.waitUntilReady(timeout: 5)
        #expect(proxyReady)

        let client = try #require(TestSocksClient(port: proxy.snapshot.port))
        let clientStarted = await client.start()
        #expect(clientStarted)
        defer { client.cancel() }

        // Method 0x02 only: this proxy accepts "no authentication" and nothing else.
        let sent = await client.send(Data([5, 1, 2]))
        #expect(sent)
        let reply = await client.receive(exactly: 2)
        #expect(reply == Data([5, 0xFF]))
    }

    /// Stopping the proxy must release the port and the readiness flag, or the
    /// next mode change would publish an endpoint nothing is listening on.
    @Test func stoppingTheProxyClearsItsAddress() async {
        let proxy = LoopbackSocksProxy()
        proxy.start(strategy: .doh(DNSResolverPresets.defaultResolver, fallbacks: []))
        let ready = await proxy.waitUntilReady(timeout: 5)
        #expect(ready)
        #expect(proxy.snapshot.port > 0)

        proxy.stop()
        #expect(proxy.snapshot.port == 0)
        #expect(!proxy.snapshot.isReady)
    }

    /// Traffic must never be pointed at a relay that has not bound yet.
    ///
    /// A starting proxy reports port 0, and turning that into an endpoint gave
    /// every lane a socket that does not exist — which is how the app ended up
    /// quietly using the phone's own network while the mode said Encrypted DNS.
    @MainActor
    @Test func aProxyWithNoAddressProducesNoEndpoint() {
        #expect(NetworkController.proxyEndpoint(forPort: 0) == nil)
        #expect(NetworkController.proxyEndpoint(forPort: 1080) != nil)
        #expect(NetworkController.proxyEndpoint(forPort: 65_535) != nil)
    }
}
