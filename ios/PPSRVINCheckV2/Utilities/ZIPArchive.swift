import Foundation
import Compression

/// Minimal read-only ZIP container reader.
///
/// An `.xlsx` file is a ZIP holding XML parts, so reading one needs exactly two
/// primitives: locating entries via the central directory, and inflating them.
/// Apple's `Compression` framework covers the second — its `.zlib` algorithm is
/// raw DEFLATE with no wrapper, which is precisely how ZIP stores entry payloads.
/// That makes a dependency-free reader practical.
nonisolated struct ZIPArchive {
    nonisolated struct Entry: Sendable {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private let bytes: [UInt8]
    private let entries: [String: Entry]

    var entryNames: [String] { Array(entries.keys) }

    private static let endOfCentralDirectorySignature: UInt32 = 0x0605_4b50
    private static let centralDirectorySignature: UInt32 = 0x0201_4b50
    private static let localHeaderSignature: UInt32 = 0x0403_4b50
    private static let methodStored: UInt16 = 0
    private static let methodDeflate: UInt16 = 8
    /// Marker value meaning "the real size lives in the ZIP64 extra field".
    private static let zip64Sentinel: UInt32 = 0xFFFF_FFFF

    init?(data: Data) {
        let bytes = [UInt8](data)
        // Smallest possible ZIP is an empty end-of-central-directory record.
        guard bytes.count >= 22 else { return nil }
        guard let eocd = Self.locateEndOfCentralDirectory(in: bytes) else { return nil }

        let entryCount = Int(Self.readUInt16(bytes, eocd + 10))
        var directoryOffset = Int(Self.readUInt32(bytes, eocd + 16))

        // ZIP64 archives park the real directory offset in a separate locator.
        if directoryOffset == Int(Self.zip64Sentinel) || directoryOffset >= bytes.count {
            guard let resolved = Self.locateZIP64Directory(in: bytes, eocd: eocd) else { return nil }
            directoryOffset = resolved
        }

        var parsed: [String: Entry] = [:]
        var cursor = directoryOffset
        var index = 0

        // The declared count can be wrong in hand-built archives, so the
        // signature check is what actually terminates the walk.
        while index < entryCount || entryCount == 0 {
            guard cursor + 46 <= bytes.count,
                  Self.readUInt32(bytes, cursor) == Self.centralDirectorySignature else { break }

            let method = Self.readUInt16(bytes, cursor + 10)
            let compressedSize = Int(Self.readUInt32(bytes, cursor + 20))
            let uncompressedSize = Int(Self.readUInt32(bytes, cursor + 24))
            let nameLength = Int(Self.readUInt16(bytes, cursor + 28))
            let extraLength = Int(Self.readUInt16(bytes, cursor + 30))
            let commentLength = Int(Self.readUInt16(bytes, cursor + 32))
            let localOffset = Int(Self.readUInt32(bytes, cursor + 42))

            let nameStart = cursor + 46
            guard nameStart + nameLength <= bytes.count else { break }
            let nameBytes = Array(bytes[nameStart..<(nameStart + nameLength)])
            // Entry names are UTF-8 when bit 11 is set and CP437 otherwise; the
            // parts this reader wants are pure ASCII either way.
            let name = String(decoding: nameBytes, as: UTF8.self)

            var entry = Entry(
                name: name,
                compressionMethod: method,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localHeaderOffset: localOffset
            )

            if compressedSize == Int(Self.zip64Sentinel) || uncompressedSize == Int(Self.zip64Sentinel) {
                let extraStart = nameStart + nameLength
                entry = Self.applyZIP64Extra(
                    to: entry,
                    bytes: bytes,
                    extraStart: extraStart,
                    extraLength: extraLength
                )
            }

            parsed[name] = entry
            cursor = nameStart + nameLength + extraLength + commentLength
            index += 1
            if entryCount == 0 { continue }
        }

        guard !parsed.isEmpty else { return nil }
        self.bytes = bytes
        self.entries = parsed
    }

    /// Inflated contents of a named entry, or nil when absent or undecodable.
    func data(for name: String) -> Data? {
        guard let entry = entries[name] else { return nil }

        // The local header repeats name and extra-field lengths, and its extra
        // field can differ in length from the central one, so the payload offset
        // must be derived here rather than from the directory record.
        let header = entry.localHeaderOffset
        guard header + 30 <= bytes.count,
              Self.readUInt32(bytes, header) == Self.localHeaderSignature else { return nil }

        let nameLength = Int(Self.readUInt16(bytes, header + 26))
        let extraLength = Int(Self.readUInt16(bytes, header + 28))
        let payloadStart = header + 30 + nameLength + extraLength

        var payloadSize = entry.compressedSize
        // A streamed entry writes zero sizes in the local header and defers them
        // to a trailing descriptor; falling back to "everything that follows"
        // still inflates correctly because DEFLATE is self-terminating.
        if payloadSize <= 0 { payloadSize = bytes.count - payloadStart }
        guard payloadStart >= 0, payloadStart + payloadSize <= bytes.count else { return nil }

        let payload = Data(bytes[payloadStart..<(payloadStart + payloadSize)])

        switch entry.compressionMethod {
        case Self.methodStored:
            return payload
        case Self.methodDeflate:
            return Self.inflate(payload, expectedSize: entry.uncompressedSize)
        default:
            return nil
        }
    }

    /// Raw DEFLATE decompression.
    private static func inflate(_ payload: Data, expectedSize: Int) -> Data? {
        guard !payload.isEmpty else { return Data() }
        // `decompressed(using: .zlib)` is raw DEFLATE despite the name, matching
        // what ZIP stores. It needs a non-trivial hint to size its buffer.
        if let result = try? (payload as NSData).decompressed(using: .zlib) {
            return Data(result)
        }
        return manualInflate(payload, expectedSize: expectedSize)
    }

    /// Streaming fallback for payloads the one-shot API rejects.
    private static func manualInflate(_ payload: Data, expectedSize: Int) -> Data? {
        let bufferCapacity = max(expectedSize > 0 ? expectedSize : payload.count * 4, 64 * 1024)
        var output = Data()

        let streamPointer = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPointer.deallocate() }

        guard compression_stream_init(streamPointer, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
            == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(streamPointer) }

        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferCapacity)
        defer { destination.deallocate() }

        let inputBytes = [UInt8](payload)
        var finished = false

        let success: Bool = inputBytes.withUnsafeBufferPointer { input -> Bool in
            guard let base = input.baseAddress else { return false }
            streamPointer.pointee.src_ptr = base
            streamPointer.pointee.src_size = input.count

            while !finished {
                streamPointer.pointee.dst_ptr = destination
                streamPointer.pointee.dst_size = bufferCapacity

                let status = compression_stream_process(streamPointer, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = bufferCapacity - streamPointer.pointee.dst_size
                if produced > 0 {
                    output.append(destination, count: produced)
                }

                switch status {
                case COMPRESSION_STATUS_END:
                    finished = true
                case COMPRESSION_STATUS_OK:
                    // No progress with no output left to drain means a corrupt stream.
                    if produced == 0 && streamPointer.pointee.src_size == 0 { return false }
                default:
                    return false
                }
            }
            return true
        }

        return success ? output : nil
    }

    /// Finds the end-of-central-directory record by scanning backwards.
    ///
    /// It sits at the very end unless a trailing comment pushes it earlier, so the
    /// search is bounded by the maximum comment length.
    private static func locateEndOfCentralDirectory(in bytes: [UInt8]) -> Int? {
        let minimumRecord = 22
        let maximumComment = 0xFFFF
        let lowerBound = max(0, bytes.count - minimumRecord - maximumComment)
        var index = bytes.count - minimumRecord
        while index >= lowerBound {
            if readUInt32(bytes, index) == endOfCentralDirectorySignature { return index }
            index -= 1
        }
        return nil
    }

    /// Reads the ZIP64 locator that precedes the classic record.
    private static func locateZIP64Directory(in bytes: [UInt8], eocd: Int) -> Int? {
        let locatorSignature: UInt32 = 0x0706_4b50
        let recordSignature: UInt32 = 0x0606_4b50
        let locator = eocd - 20
        guard locator >= 0, readUInt32(bytes, locator) == locatorSignature else { return nil }

        let recordOffset = Int(readUInt64(bytes, locator + 8))
        guard recordOffset >= 0, recordOffset + 56 <= bytes.count,
              readUInt32(bytes, recordOffset) == recordSignature else { return nil }

        let directoryOffset = Int(readUInt64(bytes, recordOffset + 48))
        guard directoryOffset >= 0, directoryOffset < bytes.count else { return nil }
        return directoryOffset
    }

    /// Replaces sentinel sizes with the true 64-bit values from the extra field.
    private static func applyZIP64Extra(
        to entry: Entry,
        bytes: [UInt8],
        extraStart: Int,
        extraLength: Int
    ) -> Entry {
        let zip64HeaderID: UInt16 = 0x0001
        var cursor = extraStart
        let end = min(extraStart + extraLength, bytes.count)

        while cursor + 4 <= end {
            let headerID = readUInt16(bytes, cursor)
            let size = Int(readUInt16(bytes, cursor + 2))
            let valueStart = cursor + 4
            guard valueStart + size <= end else { break }

            if headerID == zip64HeaderID {
                var offset = valueStart
                var uncompressed = entry.uncompressedSize
                var compressed = entry.compressedSize
                if entry.uncompressedSize == Int(zip64Sentinel), offset + 8 <= end {
                    uncompressed = Int(readUInt64(bytes, offset))
                    offset += 8
                }
                if entry.compressedSize == Int(zip64Sentinel), offset + 8 <= end {
                    compressed = Int(readUInt64(bytes, offset))
                }
                return Entry(
                    name: entry.name,
                    compressionMethod: entry.compressionMethod,
                    compressedSize: compressed,
                    uncompressedSize: uncompressed,
                    localHeaderOffset: entry.localHeaderOffset
                )
            }
            cursor = valueStart + size
        }
        return entry
    }

    // MARK: - Little-endian readers

    private static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readUInt64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        guard offset >= 0, offset + 8 <= bytes.count else { return 0 }
        var value: UInt64 = 0
        for index in (0..<8).reversed() {
            value = (value << 8) | UInt64(bytes[offset + index])
        }
        return value
    }
}
