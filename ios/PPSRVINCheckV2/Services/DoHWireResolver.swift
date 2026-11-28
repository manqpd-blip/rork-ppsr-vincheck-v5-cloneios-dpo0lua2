import Foundation

/// One answer from a DNS-over-HTTPS resolver.
nonisolated struct DoHResolution: Sendable {
    let addresses: [String]
    let latencyMs: Int
    /// Which resolver actually answered. Matters under rotation, where the one
    /// that answered is rarely the one a reader would otherwise assume.
    var resolverName: String? = nil
}

/// DNS-over-HTTPS in RFC 8484 wire format.
///
/// The JSON API (`application/dns-json`) is only implemented by a subset of
/// resolvers — Mullvad and Quad9 both answer HTTP 400 to it. Wire format works
/// everywhere, so this is the only DoH path the routing layer uses.
///
/// These calls are deliberate exceptions to the route: a resolver must be
/// reachable directly, or Encrypted DNS mode could never prove itself.
nonisolated enum DoHWireResolver {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config)
    }()

    /// Resolves `hostname` through the primary resolver, falling back to other
    /// built-in resolvers if the primary does not answer. This is the rotation
    /// path: a resolver that is temporarily down does not fail the whole route.
    ///
    /// The primary is always tried first so the user's chosen resolver is
    /// preferred when it works. Fallbacks are tried in order, skipping the
    /// primary if it appears in the list.
    static func resolveWithFallback(
        hostname: String,
        primary: DNSResolver,
        fallbacks: [DNSResolver]
    ) async -> DoHResolution? {
        if let resolution = await resolve(hostname: hostname, using: primary) {
            return resolution
        }
        DNSResolverHealthStore.shared.noteLookupFailure(primary)
        for fallback in fallbacks where fallback != primary {
            if Task.isCancelled { return nil }
            if let resolution = await resolve(hostname: hostname, using: fallback) {
                return resolution
            }
            DNSResolverHealthStore.shared.noteLookupFailure(fallback)
        }
        return nil
    }

    /// Resolves `hostname` through `pool` in a fresh random order.
    ///
    /// This is Rotate: every lookup starts from a different resolver, so a run
    /// with several browser lanes spreads its names across the whole pool, and
    /// a resolver that does not answer simply hands the lookup to the next one
    /// in the shuffle. Each failure is reported to the health store, which
    /// quietly re-tests the resolver and switches it off if it fails again.
    static func resolveRotating(hostname: String, pool: [DNSResolver]) async -> DoHResolution? {
        for resolver in pool.shuffled() {
            if Task.isCancelled { return nil }
            if let resolution = await resolve(hostname: hostname, using: resolver) {
                return resolution
            }
            DNSResolverHealthStore.shared.noteLookupFailure(resolver)
        }
        return nil
    }

    /// Resolves `hostname` through `resolver`, trying IPv4 first and IPv6 when
    /// the host has no A record. Each request gets a fresh transaction ID and the
    /// response must match it.
    static func resolve(hostname: String, using resolver: DNSResolver) async -> DoHResolution? {
        guard resolver.isValid, isValidHostname(hostname) else { return nil }
        let stopwatch = Stopwatch()
        for qtype: UInt16 in [1, 28] {
            if Task.isCancelled { return nil }
            let transactionID = UInt16.random(in: UInt16.min...UInt16.max)
            guard let url = queryURL(
                for: resolver.url,
                hostname: hostname,
                qtype: qtype,
                transactionID: transactionID
            ) else { return nil }

            var request = URLRequest(url: url)
            request.setValue("application/dns-message", forHTTPHeaderField: "Accept")
            request.setValue("ppsr-check/1.0", forHTTPHeaderField: "User-Agent")

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { continue }
                if let addresses = extractAddresses(
                    from: data,
                    expectedTransactionID: transactionID,
                    expectedQType: qtype,
                    expectedHostname: hostname
                ), !addresses.isEmpty {
                    return DoHResolution(addresses: addresses, latencyMs: stopwatch.elapsedMs, resolverName: resolver.name)
                }
            } catch {
                if Task.isCancelled { return nil }
                continue
            }
        }
        return nil
    }

    /// Builds the GET URL, appending the base64url wire query.
    ///
    /// Handles resolver URLs that already carry query items, and normalises a
    /// bare host by appending the conventional `/dns-query` path.
    static func queryURL(
        for rawURL: String,
        hostname: String,
        qtype: UInt16,
        transactionID: UInt16 = 0x4242
    ) -> URL? {
        guard var components = URLComponents(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false,
              components.user == nil,
              components.password == nil,
              isValidHostname(hostname) else { return nil }
        if components.path.isEmpty || components.path == "/" {
            components.path = "/dns-query"
        }
        let query = buildQuery(hostname: hostname, qtype: qtype, transactionID: transactionID)
        guard !query.isEmpty else { return nil }
        let encoded = query.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "dns", value: encoded))
        components.queryItems = items
        return components.url
    }

    /// A DNS query for one hostname: header, question, done.
    static func buildQuery(
        hostname: String,
        qtype: UInt16 = 1,
        transactionID: UInt16 = 0x4242
    ) -> Data {
        guard isValidHostname(hostname) else { return Data() }
        var bytes = Data()
        var header: [UInt8] = []
        header.append(UInt8((transactionID >> 8) & 0xFF))
        header.append(UInt8(transactionID & 0xFF))
        // Flags: recursion desired.
        header.append(0x01)
        header.append(0x00)
        // QDCOUNT = 1, ANCOUNT/NSCOUNT/ARCOUNT = 0.
        for count in [1, 0, 0, 0] {
            header.append(UInt8((count >> 8) & 0xFF))
            header.append(UInt8(count & 0xFF))
        }
        bytes.append(contentsOf: header)

        for label in hostname.split(separator: ".", omittingEmptySubsequences: true) {
            let part = String(label)
            guard let raw = part.data(using: .utf8), raw.count <= 63 else { return Data() }
            bytes.append(UInt8(raw.count))
            bytes.append(raw)
        }
        bytes.append(0)
        bytes.append(UInt8((qtype >> 8) & 0xFF))
        bytes.append(UInt8(qtype & 0xFF))
        bytes.append(0x00)
        bytes.append(0x01)
        return bytes
    }

    /// Walks a DNS response and returns every IPv4 address in the answer
    /// section, following name-compression pointers.
    ///
    /// - Returns: `nil` when the response is not the expected transaction or
    ///   the server answered with an error code.
    static func extractAddresses(
        from response: Data,
        expectedTransactionID: UInt16 = 0x4242,
        expectedQType: UInt16? = nil,
        expectedHostname: String? = nil
    ) -> [String]? {
        let bytes = [UInt8](response)
        guard bytes.count >= 12 else { return nil }
        guard readUInt16(bytes, at: 0) == expectedTransactionID else { return nil }
        guard bytes[2] & 0x80 != 0 else { return nil }          // QR bit: must be a response
        guard bytes[2] & 0x02 == 0 else { return nil }          // TC bit: reject truncated data
        guard bytes[3] & 0x0F == 0 else { return nil }          // RCODE: NOERROR

        let qdcount = Int(readUInt16(bytes, at: 4))
        let ancount = Int(readUInt16(bytes, at: 6))
        guard qdcount == 1 else { return nil }

        var offset = 12
        guard let question = readName(bytes, at: offset), question.nextOffset + 4 <= bytes.count else { return nil }
        if let expectedHostname,
           question.name.lowercased() != expectedHostname.lowercased() {
            return nil
        }
        offset = question.nextOffset
        let responseQType = readUInt16(bytes, at: offset)
        let responseQClass = readUInt16(bytes, at: offset + 2)
        guard responseQClass == 1, expectedQType == nil || responseQType == expectedQType else { return nil }
        offset += 4
        guard ancount > 0 else { return [] }

        var addresses: [String] = []
        for _ in 0..<ancount {
            guard let next = skipName(bytes, offset) else { break }
            offset = next
            guard offset + 10 <= bytes.count else { break }
            let type = readUInt16(bytes, at: offset)
            let recordClass = readUInt16(bytes, at: offset + 2)
            let rdlength = Int(readUInt16(bytes, at: offset + 8))
            offset += 10
            guard offset + rdlength <= bytes.count else { break }
            if recordClass == 1, type == 1, rdlength == 4 {
                addresses.append("\(bytes[offset]).\(bytes[offset + 1]).\(bytes[offset + 2]).\(bytes[offset + 3])")
            } else if recordClass == 1, type == 28, rdlength == 16,
                      let address = IPv6Formatter.string(from: Array(bytes[offset..<(offset + rdlength)])) {
                addresses.append(address)
            }
            offset += rdlength
        }
        return addresses
    }

    private static func readName(_ bytes: [UInt8], at start: Int) -> (name: String, nextOffset: Int)? {
        var labels: [String] = []
        var cursor = start
        var nextOffset: Int?
        var visited: Set<Int> = []

        while cursor < bytes.count {
            guard visited.insert(cursor).inserted else { return nil }
            let length = bytes[cursor]
            if length == 0 {
                return (labels.joined(separator: "."), nextOffset ?? cursor + 1)
            }
            if length & 0xC0 == 0xC0 {
                guard cursor + 1 < bytes.count else { return nil }
                let pointer = (Int(length & 0x3F) << 8) | Int(bytes[cursor + 1])
                guard pointer < bytes.count else { return nil }
                nextOffset = nextOffset ?? cursor + 2
                cursor = pointer
                continue
            }
            guard length & 0xC0 == 0 else { return nil }
            let labelStart = cursor + 1
            let labelEnd = labelStart + Int(length)
            guard labelEnd <= bytes.count,
                  let label = String(bytes: bytes[labelStart..<labelEnd], encoding: .utf8) else { return nil }
            labels.append(label)
            cursor = labelEnd
        }
        return nil
    }

    /// Skips one encoded name. A compression pointer ends the name — pointers
    /// are the last element of a name in every response this client sees.
    private static func skipName(_ bytes: [UInt8], _ start: Int) -> Int? {
        var offset = start
        while offset < bytes.count {
            let length = bytes[offset]
            if length == 0 { return offset + 1 }
            if length & 0xC0 == 0xC0 { return offset + 2 }
            offset += 1 + Int(length)
        }
        return nil
    }

    private static func readUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }

    private static func isValidHostname(_ hostname: String) -> Bool {
        let trimmed = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 253 else { return false }
        let labels = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }
        return labels.allSatisfy { label in
            guard !label.isEmpty, label.utf8.count <= 63,
                  label.first != "-", label.last != "-" else { return false }
            return label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }
}
