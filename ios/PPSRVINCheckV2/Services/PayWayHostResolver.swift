import Foundation

/// One name resolution, and who answered it.
nonisolated struct PayWayHostResolution: Sendable, Equatable {
    let addresses: [String]
    let milliseconds: Int
    /// Who answered, in words — `Cloudflare over HTTPS`, or `the phone's own
    /// resolver`. A resolution is only evidence if you know which resolver
    /// produced it.
    let resolverLabel: String
}

/// Turns the biller's name into addresses, by whichever resolver the route uses.
///
/// Deliberately separate from the payment session. A name that will not resolve
/// is a failure with nothing connected to yet, and reporting it as "the payment
/// address did not load" sends a repair to the wrong place entirely.
nonisolated enum PayWayHostResolver {

    /// Resolves through a DNS-over-HTTPS resolver — what Encrypted DNS mode
    /// actually does, so this is the resolver the payment really used.
    static func overHTTPS(hostname: String, resolver: DNSResolver) async -> PayWayHostResolution? {
        guard let resolution = await DoHWireResolver.resolve(hostname: hostname, using: resolver) else {
            return nil
        }
        return PayWayHostResolution(
            addresses: resolution.addresses,
            milliseconds: resolution.latencyMs,
            resolverLabel: "\(resolver.name) over HTTPS"
        )
    }

    /// Resolves the way Rotate does: a random pass through the enabled pool,
    /// naming whichever resolver actually answered.
    static func overRotatingHTTPS(hostname: String) async -> PayWayHostResolution? {
        let pool = DNSResolverPresets.rotationPool()
        guard let resolution = await DoHWireResolver.resolveRotating(hostname: hostname, pool: pool) else {
            return nil
        }
        return PayWayHostResolution(
            addresses: resolution.addresses,
            milliseconds: resolution.latencyMs,
            resolverLabel: "\(resolution.resolverName ?? "a rotated resolver") over HTTPS (rotating)"
        )
    }

    /// Resolves through the phone's own resolver.
    ///
    /// Given no timeout of its own: `getaddrinfo` is not interruptible, so a
    /// deadline here could only abandon the answer rather than stop the work.
    /// The system gives up on its own, and the rest of the sequence is bounded
    /// by the session's call timeout.
    static func system(hostname: String) async -> PayWayHostResolution? {
        let clock = Stopwatch()
        let addresses = await withCheckedContinuation { continuation in
            // A blocking C call, so it goes on a global queue rather than a
            // cooperative-pool thread it would occupy for the duration.
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: lookup(hostname))
            }
        }
        guard !addresses.isEmpty else { return nil }
        return PayWayHostResolution(
            addresses: addresses,
            milliseconds: clock.elapsedMs,
            resolverLabel: "the phone's own resolver"
        )
    }

    /// Every address the system has for this name, IPv4 and IPv6 both.
    private static func lookup(_ hostname: String) -> [String] {
        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: IPPROTO_TCP,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var head: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(hostname, "443", &hints, &head) == 0, let head else { return [] }
        defer { freeaddrinfo(head) }

        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = head
        while let node = cursor {
            if let text = numericAddress(of: node.pointee), !addresses.contains(text) {
                addresses.append(text)
            }
            cursor = node.pointee.ai_next
        }
        return addresses
    }

    private static func numericAddress(of info: addrinfo) -> String? {
        guard let address = info.ai_addr else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = getnameinfo(
            address,
            info.ai_addrlen,
            &buffer,
            socklen_t(buffer.count),
            nil,
            0,
            NI_NUMERICHOST
        )
        guard status == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let text = String(decoding: bytes, as: UTF8.self)
        return text.isEmpty ? nil : text
    }
}
