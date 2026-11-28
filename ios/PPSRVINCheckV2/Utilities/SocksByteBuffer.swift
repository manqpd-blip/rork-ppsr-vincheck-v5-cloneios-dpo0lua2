import Foundation

/// The accumulating buffer both SOCKS5 handshake parsers read from.
///
/// It exists because of a real crash. `NWConnection` hands over a `Data` that
/// is routinely a *slice* of a larger receive buffer, so its `startIndex` is
/// not 0. Appending such a chunk into an empty `Data` adopts the slice's
/// offsets wholesale, after which every literal read in the parsers
/// (`buffer[0]`, `buffer[3]`, …) names a byte outside the slice's own range
/// and traps in `Data.InlineSlice.subscript.getter` — a precondition failure,
/// not a catchable error, so the app simply disappeared. Encrypted DNS made it
/// routine: resolving over HTTPS adds enough delay that the greeting and the
/// CONNECT request arrive as two separate deliveries, which is exactly the
/// shape that empties the buffer in between and re-seats it on an offset chunk.
///
/// Storing `[UInt8]` removes the possibility rather than defending against it:
/// an `Array` is always indexed from zero, no matter what was appended to it.
/// Every read is bounds-checked and returns an optional, so a half-arrived
/// handshake asks for more bytes instead of trapping — which is what a parser
/// reading a stream has to do anyway.
nonisolated struct SocksByteBuffer: Sendable, Equatable {
    private var bytes: [UInt8] = []

    init() {}

    init(_ initial: Data) {
        bytes = [UInt8](initial)
    }

    var count: Int { bytes.count }
    var isEmpty: Bool { bytes.isEmpty }

    /// Appends a freshly received chunk. Iterating a `Data` walks its own
    /// indices, so a slice contributes exactly its own bytes and nothing else.
    mutating func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        bytes.append(contentsOf: chunk)
    }

    /// One byte, or `nil` when the stream has not delivered that far yet.
    func byte(at index: Int) -> UInt8? {
        guard index >= 0, index < bytes.count else { return nil }
        return bytes[index]
    }

    /// A run of bytes, or `nil` if the whole run has not arrived. Callers use
    /// the `nil` to mean "wait for more", never "give up".
    func bytes(in range: Range<Int>) -> [UInt8]? {
        guard range.lowerBound >= 0, range.upperBound <= bytes.count,
              range.lowerBound <= range.upperBound else { return nil }
        return Array(bytes[range])
    }

    /// The same run as `Data`, for the parts that are forwarded verbatim.
    func data(in range: Range<Int>) -> Data? {
        guard let slice = bytes(in: range) else { return nil }
        return Data(slice)
    }

    /// Drops bytes that have been fully parsed. Over-long requests clear the
    /// buffer rather than trapping.
    mutating func removeFirst(_ amount: Int) {
        guard amount > 0 else { return }
        guard amount < bytes.count else {
            bytes.removeAll(keepingCapacity: true)
            return
        }
        bytes.removeFirst(amount)
    }

    /// Hands over everything held and empties the buffer — used to flush
    /// payload a client pipelined behind its CONNECT.
    mutating func drain() -> Data {
        let held = Data(bytes)
        bytes.removeAll(keepingCapacity: true)
        return held
    }
}

extension Data {
    /// Appends a freshly received chunk while guaranteeing the buffer keeps
    /// 0-based indices.
    ///
    /// Superseded by ``SocksByteBuffer`` on the live handshake paths, which
    /// cannot carry an offset at all. Kept because it is the smallest correct
    /// answer for any `Data` that must stay directly indexable after taking a
    /// chunk from `NWConnection`, and because the regression tests for the
    /// original crash are written against it.
    mutating func appendKeepingZeroBase(_ chunk: Data) {
        append(chunk)
        guard startIndex != 0 else { return }
        self = withUnsafeBytes { Data($0) }
    }
}
