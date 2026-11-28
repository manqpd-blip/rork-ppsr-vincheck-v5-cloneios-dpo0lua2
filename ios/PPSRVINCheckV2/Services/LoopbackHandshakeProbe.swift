import Foundation
import Network

/// How a test client delivers its SOCKS5 handshake to the local proxy.
///
/// Delivery shape is the whole point. The crash that closed the app was not
/// caused by bad bytes — it was caused by *correct* bytes arriving in two
/// pieces instead of one, which is the shape encrypted lookups make routine.
/// Reproducing each shape on demand is the difference between proving the
/// route works and hoping today's timing is kind.
nonisolated enum SocksWritePattern: String, Sendable, CaseIterable, Identifiable {
    /// Greeting and request in a single delivery — the easy case.
    case whole
    /// Greeting first, request only after the reply. The exact shape that
    /// emptied the handshake buffer and then re-seated it on an offset chunk.
    case staged
    /// One byte at a time. The worst fragmentation a network can produce.
    case dribbled

    var id: String { rawValue }

    var title: String {
        switch self {
        case .whole: "One piece"
        case .staged: "Two pieces"
        case .dribbled: "Byte by byte"
        }
    }

    var explanation: String {
        switch self {
        case .whole: "The whole handshake in a single delivery"
        case .staged: "Greeting and request delivered separately — the shape that crashed the app"
        case .dribbled: "Every byte delivered on its own, the worst a network can do"
        }
    }
}

nonisolated struct SocksHandshakeProof: Sendable {
    let latencyMs: Int
}

/// A SOCKS5 *client* that talks to this app's own loopback proxy and proves a
/// full handshake plus CONNECT completes.
///
/// `LoopbackSocksProxy.probe` tests a *remote* proxy. This tests ours: it is
/// the only way to exercise the local server's parsers — the code that
/// actually crashed — end to end, including its DoH resolution of the target
/// hostname and the upstream TCP connection it opens as a result.
nonisolated final class LoopbackHandshakeProbe: @unchecked Sendable {

    private enum Stage {
        case method
        case reply
    }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let pattern: SocksWritePattern
    private let target: String
    private let targetPort: UInt16
    private let timeout: TimeInterval
    private let completion: (Result<SocksHandshakeProof, LoopbackSocksProxy.SocksError>) -> Void

    private var stage: Stage = .method
    private var buffer = SocksByteBuffer()
    private var hasFinished = false
    private var timeoutWorkItem: DispatchWorkItem?
    private let stopwatch = Stopwatch()

    /// Keeps the probe alive for exactly as long as the handshake runs. Every
    /// callback captures `self` weakly, so without this the object could be
    /// released before its first reply and the continuation would wait forever.
    private var activeClaim: LoopbackHandshakeProbe?

    private init(
        connection: NWConnection,
        queue: DispatchQueue,
        pattern: SocksWritePattern,
        target: String,
        targetPort: UInt16,
        timeout: TimeInterval,
        completion: @escaping (Result<SocksHandshakeProof, LoopbackSocksProxy.SocksError>) -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.pattern = pattern
        self.target = target
        self.targetPort = targetPort
        self.timeout = timeout
        self.completion = completion
    }

    /// Opens one connection to the local proxy, completes a handshake in the
    /// requested delivery shape, and reports what came back.
    static func run(
        port: UInt16,
        target: String = PPSREndpoint.host,
        targetPort: UInt16 = 443,
        pattern: SocksWritePattern,
        timeout: TimeInterval = 15
    ) async -> Result<SocksHandshakeProof, LoopbackSocksProxy.SocksError> {
        guard let endpointPort = NWEndpoint.Port(rawValue: port), port != 0 else {
            return .failure(.upstreamUnreachable("The local proxy is not listening on a port"))
        }
        let queue = DispatchQueue(label: "com.ppsr.handshake-probe", qos: .userInitiated)
        let connection = NWConnection(host: "127.0.0.1", port: endpointPort, using: .tcp)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let probe = LoopbackHandshakeProbe(
                    connection: connection,
                    queue: queue,
                    pattern: pattern,
                    target: target,
                    targetPort: targetPort,
                    timeout: timeout
                ) { result in
                    connection.cancel()
                    continuation.resume(returning: result)
                }
                probe.begin()
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private func begin() {
        activeClaim = self
        let work = DispatchWorkItem { [weak self] in
            self?.finish(.failure(.upstreamUnreachable("The local proxy did not finish the handshake in time")))
        }
        timeoutWorkItem = work
        queue.asyncAfter(deadline: .now() + timeout, execute: work)

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.sendOpening()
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

    // MARK: - Writing

    /// The greeting: SOCKS5, one method offered, "no authentication".
    private static let greeting = Data([5, 1, 0])

    private func requestPacket() -> Data {
        let hostBytes = Data(target.utf8.prefix(255))
        var packet = Data([5, 1, 0, 3, UInt8(hostBytes.count)])
        packet.append(hostBytes)
        packet.append(UInt8((targetPort >> 8) & 0xFF))
        packet.append(UInt8(targetPort & 0xFF))
        return packet
    }

    private func sendOpening() {
        switch pattern {
        case .whole:
            var packet = Self.greeting
            packet.append(requestPacket())
            send(packet)
        case .staged:
            send(Self.greeting)
        case .dribbled:
            sendDribbled([UInt8](Self.greeting))
        }
        receive()
    }

    private func sendRequest() {
        switch pattern {
        case .whole:
            break // already sent alongside the greeting
        case .staged:
            send(requestPacket())
        case .dribbled:
            sendDribbled([UInt8](requestPacket()))
        }
    }

    private func send(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    /// Writes one byte, waits, then writes the next. Each write becomes its own
    /// delivery on the far side, which is the hardest thing a stream parser can
    /// be asked to handle.
    private func sendDribbled(_ bytes: [UInt8], index: Int = 0) {
        guard !hasFinished, index >= 0, index < bytes.count else { return }
        connection.send(content: Data([bytes[index]]), completion: .contentProcessed { [weak self] _ in
            guard let self, !self.hasFinished else { return }
            self.queue.asyncAfter(deadline: .now() + .milliseconds(3)) { [weak self] in
                self?.sendDribbled(bytes, index: index + 1)
            }
        })
    }

    // MARK: - Reading

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, !self.hasFinished else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.processBuffer()
            }
            if self.hasFinished { return }
            if isComplete || error != nil {
                self.finish(.failure(.upstreamUnreachable("The local proxy closed the connection mid-handshake")))
            } else {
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
            guard method == 0 else {
                finish(.failure(.authRejected))
                return
            }
            buffer.removeFirst(2)
            stage = .reply
            sendRequest()
            // The CONNECT reply can already be sitting behind the greeting reply
            // when the whole handshake went out in one piece.
            processBuffer()

        case .reply:
            guard let version = buffer.byte(at: 0),
                  let code = buffer.byte(at: 1),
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
            if code == 0 {
                finish(.success(SocksHandshakeProof(latencyMs: stopwatch.elapsedMs)))
            } else {
                finish(.failure(.connectionRejected(code)))
            }
        }
    }

    private func finish(_ result: Result<SocksHandshakeProof, LoopbackSocksProxy.SocksError>) {
        guard !hasFinished else { return }
        hasFinished = true
        timeoutWorkItem?.cancel()
        completion(result)
        activeClaim = nil
    }
}
