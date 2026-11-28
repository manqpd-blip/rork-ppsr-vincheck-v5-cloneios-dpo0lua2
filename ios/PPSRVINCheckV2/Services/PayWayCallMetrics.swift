import Foundation

/// The system's own facts about one call.
///
/// Every figure is optional because every figure can legitimately be absent: a
/// reused connection resolves and connects nothing, and a call that died in
/// transport has no first byte to time. An absent figure is itself a finding,
/// so none of these are defaulted to zero.
nonisolated struct PayWayCallFacts: Sendable, Equatable {
    let dnsMs: Int?
    let connectMs: Int?
    let tlsMs: Int?
    let firstByteMs: Int?
    /// `h2`, `http/1.1`, and so on.
    let protocolName: String?
    let remoteAddress: String?
    /// Whether the system says the call went through a proxy. The only honest
    /// answer to "is my route actually carrying this".
    let viaProxy: Bool?
    let reusedConnection: Bool?

    static let none = PayWayCallFacts(
        dnsMs: nil,
        connectMs: nil,
        tlsMs: nil,
        firstByteMs: nil,
        protocolName: nil,
        remoteAddress: nil,
        viaProxy: nil,
        reusedConnection: nil
    )

    /// The phases plus the app's own whole-call measure.
    func timing(totalMs: Int) -> PayWayTiming {
        PayWayTiming(
            totalMs: totalMs,
            dnsMs: dnsMs,
            connectMs: connectMs,
            tlsMs: tlsMs,
            firstByteMs: firstByteMs
        )
    }
}

/// Reads the system's timing and connection facts for one call.
///
/// Attached as a per-task delegate so no session-wide delegate is needed and
/// nothing outlives the call. The metrics object itself is not `Sendable`, so
/// it is turned into plain values inside the callback and never stored — this
/// class only ever holds figures that are safe to hand anywhere.
nonisolated final class PayWayCallMetrics: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: PayWayCallFacts = .none

    /// What the system measured, or empty facts if it reported nothing.
    var facts: PayWayCallFacts {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        let facts = Self.read(metrics)
        lock.lock()
        stored = facts
        lock.unlock()
    }

    /// Folds a redirect chain into one reading.
    ///
    /// The first hop that actually resolved and connected owns those figures;
    /// the last hop that answered owns the first-byte figure. Reading only the
    /// final transaction would report a reused connection as having no DNS or
    /// connect time at all, which is true of that hop and misleading about the
    /// call.
    private static func read(_ metrics: URLSessionTaskMetrics) -> PayWayCallFacts {
        let transactions = metrics.transactionMetrics
        guard !transactions.isEmpty else { return .none }

        var dnsMs: Int?
        var connectMs: Int?
        var tlsMs: Int?
        var firstByteMs: Int?
        var protocolName: String?
        var remoteAddress: String?
        var viaProxy: Bool?
        var reusedConnection: Bool?

        for transaction in transactions {
            if dnsMs == nil {
                dnsMs = span(transaction.domainLookupStartDate, transaction.domainLookupEndDate)
            }
            if connectMs == nil {
                connectMs = span(transaction.connectStartDate, transaction.connectEndDate)
            }
            if tlsMs == nil {
                tlsMs = span(transaction.secureConnectionStartDate, transaction.secureConnectionEndDate)
            }
            if let byte = span(transaction.requestEndDate, transaction.responseStartDate) {
                firstByteMs = byte
            }
            if let name = transaction.networkProtocolName, !name.isEmpty {
                protocolName = name
            }
            if let address = transaction.remoteAddress, !address.isEmpty {
                remoteAddress = address
            }
            viaProxy = transaction.isProxyConnection
            if reusedConnection != true {
                reusedConnection = transaction.isReusedConnection
            }
        }

        return PayWayCallFacts(
            dnsMs: dnsMs,
            connectMs: connectMs,
            tlsMs: tlsMs,
            firstByteMs: firstByteMs,
            protocolName: protocolName,
            remoteAddress: remoteAddress,
            viaProxy: viaProxy,
            reusedConnection: reusedConnection
        )
    }

    /// Whole milliseconds between two metric dates, or nil when the system did
    /// not record that phase.
    ///
    /// These are wall-clock dates from the system rather than a monotonic
    /// clock, so a negative span means the clock moved during the call. That is
    /// reported as nothing rather than as a nonsensical duration.
    private static func span(_ start: Date?, _ end: Date?) -> Int? {
        guard let start, let end else { return nil }
        let seconds = end.timeIntervalSince(start)
        guard seconds >= 0 else { return nil }
        return Int((seconds * 1000).rounded())
    }
}
