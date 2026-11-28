//
//  Guards the crash reported from TestFlight build 19 ("DNS crashed the app"):
//  a Swift runtime precondition failure in `Data.InlineSlice.subscript.getter`,
//  raised on a Network.framework receive queue.
//
//  `NWConnection` routinely delivers a `Data` that is a *slice* of a larger
//  receive buffer, so its `startIndex` is not 0. When such a chunk was appended
//  into an empty handshake buffer, the buffer adopted the slice's offsets, and
//  the very next 0-based read — `buffer[0]` in the SOCKS greeting/request
//  parsers — addressed a byte outside the slice's range and trapped.
//
//  It needed the greeting and the request to arrive in separate deliveries so
//  the buffer emptied in between, which is why it showed up under Encrypted
//  DNS: resolving through DoH changes the timing of every handshake.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

struct SocksBufferSliceTests {
    /// Data slices really do carry non-zero indices. If this ever stops being
    /// true the rest of these tests are no longer exercising the bug.
    @Test func aSlicedChunkHasANonZeroStartIndex() {
        let sliced = Data([0xAA, 0xBB, 5, 1, 0]).dropFirst(2)

        #expect(sliced.startIndex == 2)
        #expect(sliced.count == 3)
    }

    /// The crash itself: appending a sliced chunk into an empty buffer must not
    /// leave the buffer addressed from anywhere but zero.
    @Test func appendingASlicedChunkKeepsTheBufferZeroBased() {
        var buffer = Data()

        buffer.appendKeepingZeroBase(Data([0xAA, 0xBB, 5, 1, 0]).dropFirst(2))

        #expect(buffer.startIndex == 0)
        #expect(buffer.count == 3)
        #expect(buffer[0] == 5)
        #expect(buffer[1] == 1)
        #expect(buffer[2] == 0)
    }

    /// The exact sequence that crashed: a greeting is consumed with
    /// `removeFirst`, emptying the buffer, and the CONNECT request then arrives
    /// as a second, offset delivery.
    @Test func aRequestArrivingAfterTheGreetingStaysReadable() {
        var buffer = Data()

        // Delivery one: SOCKS5 greeting, one method, "no auth".
        buffer.appendKeepingZeroBase(Data([5, 1, 0]))
        #expect(buffer[0] == 5)
        buffer.removeFirst(3)
        #expect(buffer.isEmpty)

        // Delivery two: CONNECT for a domain name, handed over as a slice.
        let request = Data([0xFF, 0xFF, 5, 1, 0, 3, 2, 0x68, 0x69, 0x01, 0xBB]).dropFirst(2)
        buffer.appendKeepingZeroBase(request)

        #expect(buffer.startIndex == 0)
        #expect(buffer[0] == 5)  // version
        #expect(buffer[1] == 1)  // CONNECT
        #expect(buffer[3] == 3)  // address type: domain name
        #expect(buffer[4] == 2)  // domain length
        #expect(buffer.count == 9)
    }

    /// Appending onto a buffer that already holds bytes must still concatenate
    /// in order — the fix must not drop or reorder a partial handshake.
    @Test func appendingOntoAPartialBufferConcatenatesInOrder() {
        var buffer = Data()

        buffer.appendKeepingZeroBase(Data([5]))
        buffer.appendKeepingZeroBase(Data([0xAA, 1]).dropFirst(1))
        buffer.appendKeepingZeroBase(Data([0xAA, 0xBB, 0]).dropFirst(2))

        #expect(buffer.startIndex == 0)
        #expect(Array(buffer) == [5, 1, 0])
    }

    /// Reading the port off the tail uses absolute offsets too, so the whole
    /// request must stay addressable end to end after an offset delivery.
    @Test func theTailOfAnOffsetRequestReadsCorrectly() {
        var buffer = Data()
        // 4-byte header, 4-byte IPv4 address, 2-byte port (443).
        let wire = Data([0xAA, 5, 1, 0, 1, 10, 0, 0, 1, 0x01, 0xBB]).dropFirst(1)

        buffer.appendKeepingZeroBase(wire)

        let needed = 10
        #expect(buffer.count >= needed)
        let port = UInt16(buffer[needed - 2]) << 8 | UInt16(buffer[needed - 1])
        #expect(port == 443)
        #expect(buffer.subdata(in: 4..<(needed - 2)) == Data([10, 0, 0, 1]))
    }

    /// An empty chunk must not disturb an already-offset-free buffer.
    @Test func appendingNothingLeavesTheBufferAlone() {
        var buffer = Data()
        buffer.appendKeepingZeroBase(Data([5, 1, 0]))

        buffer.appendKeepingZeroBase(Data())

        #expect(buffer.startIndex == 0)
        #expect(Array(buffer) == [5, 1, 0])
    }
}

/// The buffer both SOCKS5 handshake parsers actually read from now.
///
/// `Data` was replaced with `[UInt8]` storage so the crash class cannot exist:
/// an array is always indexed from zero regardless of what was appended, and
/// every read is bounds-checked into an optional rather than trapping.
struct SocksByteBufferTests {
    /// The original crash, expressed against the type that replaced the fix:
    /// an offset chunk must be readable from zero.
    @Test func anOffsetChunkIsReadFromZero() {
        var buffer = SocksByteBuffer()

        buffer.append(Data([0xAA, 0xBB, 5, 1, 0]).dropFirst(2))

        #expect(buffer.count == 3)
        #expect(buffer.byte(at: 0) == 5)
        #expect(buffer.byte(at: 1) == 1)
        #expect(buffer.byte(at: 2) == 0)
    }

    /// The exact arrival shape that killed the app: greeting consumed, buffer
    /// emptied, then an offset CONNECT delivered separately.
    @Test func aRequestArrivingAfterTheGreetingStaysReadable() {
        var buffer = SocksByteBuffer()

        buffer.append(Data([5, 1, 0]))
        #expect(buffer.byte(at: 0) == 5)
        buffer.removeFirst(3)
        #expect(buffer.isEmpty)

        buffer.append(Data([0xFF, 0xFF, 5, 1, 0, 3, 2, 0x68, 0x69, 0x01, 0xBB]).dropFirst(2))

        #expect(buffer.byte(at: 0) == 5)   // version
        #expect(buffer.byte(at: 1) == 1)   // CONNECT
        #expect(buffer.byte(at: 3) == 3)   // address type: domain name
        #expect(buffer.byte(at: 4) == 2)   // domain length
        #expect(buffer.count == 9)
    }

    /// A read past the end waits for more instead of trapping. This is the
    /// whole safety property: a half-arrived handshake is normal, not fatal.
    @Test func readingPastTheEndReturnsNothingRatherThanTrapping() {
        var buffer = SocksByteBuffer()
        buffer.append(Data([5, 1]))

        #expect(buffer.byte(at: 2) == nil)
        #expect(buffer.byte(at: 99) == nil)
        #expect(buffer.byte(at: -1) == nil)
        #expect(buffer.bytes(in: 0..<5) == nil)
        #expect(buffer.data(in: 1..<4) == nil)
    }

    /// A run that has fully arrived is returned whole and in order.
    @Test func aCompleteRunIsReturnedInOrder() {
        var buffer = SocksByteBuffer()
        buffer.append(Data([5, 1, 0, 1, 10, 0, 0, 1, 0x01, 0xBB]))

        #expect(buffer.bytes(in: 4..<8) == [10, 0, 0, 1])
        #expect(buffer.data(in: 4..<8) == Data([10, 0, 0, 1]))

        let needed = 10
        let high = buffer.byte(at: needed - 2)
        let low = buffer.byte(at: needed - 1)
        #expect(high != nil && low != nil)
        #expect(UInt16(high ?? 0) << 8 | UInt16(low ?? 0) == 443)
    }

    /// One byte at a time is the worst a network can do, and it must parse the
    /// same as one delivery.
    @Test func byteByByteDeliveryReadsIdenticallyToOneDelivery() {
        let wire: [UInt8] = [5, 1, 0, 3, 2, 0x68, 0x69, 0x01, 0xBB]
        var dribbled = SocksByteBuffer()
        for byte in wire {
            dribbled.append(Data([byte]))
        }
        var whole = SocksByteBuffer()
        whole.append(Data(wire))

        #expect(dribbled == whole)
        #expect(dribbled.bytes(in: 0..<wire.count) == wire)
    }

    /// Consuming a parsed message must leave the remainder addressable from
    /// zero, or the *next* message would read the wrong bytes.
    @Test func removingAParsedMessageRebasesTheRemainder() {
        var buffer = SocksByteBuffer()
        buffer.append(Data([0xAA, 5, 1, 0, 5, 1, 0, 1]).dropFirst(1))

        buffer.removeFirst(3)

        #expect(buffer.count == 4)
        #expect(buffer.byte(at: 0) == 5)
        #expect(buffer.byte(at: 3) == 1)
    }

    /// Over-consuming empties the buffer rather than trapping on a bad count.
    @Test func removingMoreThanIsHeldEmptiesTheBuffer() {
        var buffer = SocksByteBuffer()
        buffer.append(Data([5, 1, 0]))

        buffer.removeFirst(99)

        #expect(buffer.isEmpty)
        #expect(buffer.byte(at: 0) == nil)
    }

    /// Draining hands over everything held, in order, and leaves nothing.
    @Test func drainingHandsOverEverythingAndEmpties() {
        var buffer = SocksByteBuffer()
        buffer.append(Data([0xAA, 1, 2, 3]).dropFirst(1))

        let drained = buffer.drain()

        #expect(drained == Data([1, 2, 3]))
        #expect(buffer.isEmpty)
    }

    /// An empty chunk changes nothing.
    @Test func appendingNothingChangesNothing() {
        var buffer = SocksByteBuffer()
        buffer.append(Data([5, 1, 0]))

        buffer.append(Data())

        #expect(buffer.count == 3)
        #expect(buffer.bytes(in: 0..<3) == [5, 1, 0])
    }
}
