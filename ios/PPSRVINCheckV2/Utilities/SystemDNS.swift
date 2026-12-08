import Foundation

/// Hostname resolution through the device's own configured resolver.
///
/// `CFHostStartInfoResolution` is a *blocking* call. Running it on the main
/// actor freezes the UI for the full DNS timeout, so every entry point here
/// hops onto a detached task first.
nonisolated enum SystemDNS {
    /// Outcome of a system DNS lookup.
    ///
    /// Distinguishes a genuine resolver failure from a successful answer that
    /// simply carried no addresses — callers used to treat both as `[]`.
    enum ResolveResult: Sendable, Equatable {
        case resolved([String])
        case failed
    }

    /// Resolves `hostname` to numeric IP strings using system DNS.
    ///
    /// Empty array means resolution failed *or* returned no addresses. Prefer
    /// `resolveResult` when those cases must be told apart.
    static func resolve(hostname: String) async -> [String] {
        switch await resolveResult(hostname: hostname) {
        case .resolved(let addresses):
            return addresses
        case .failed:
            return []
        }
    }

    /// Resolves `hostname`, distinguishing failure from an empty answer.
    static func resolveResult(hostname: String) async -> ResolveResult {
        await Task.detached(priority: .userInitiated) {
            resolveBlocking(hostname: hostname)
        }.value
    }

    private static func resolveBlocking(hostname: String) -> ResolveResult {
        let host = CFHostCreateWithName(nil, hostname as CFString).takeRetainedValue()
        guard CFHostStartInfoResolution(host, .addresses, nil) else {
            AppLog.failure(AppLog.network, "System DNS resolution failed for \(hostname)")
            return .failed
        }

        var hasResolved = DarwinBoolean(false)
        guard let addresses = CFHostGetAddressing(host, &hasResolved)?.takeUnretainedValue() as? [Data] else {
            AppLog.failure(AppLog.network, "System DNS returned no addressing for \(hostname)")
            return .failed
        }
        let mapped = addresses.compactMap(numericAddress(from:))
        return .resolved(mapped)
    }

    /// Converts a raw `sockaddr` blob into a printable address, handling IPv4
    /// and IPv6 alike.
    private static func numericAddress(from sockaddrBytes: Data) -> String? {
        sockaddrBytes.withUnsafeBytes { raw -> String? in
            guard let base = raw.baseAddress, raw.count >= MemoryLayout<sockaddr>.size else {
                return nil
            }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                base.assumingMemoryBound(to: sockaddr.self),
                socklen_t(raw.count),
                &buffer,
                socklen_t(buffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard status == 0 else { return nil }
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let address = String(decoding: bytes, as: UTF8.self)
            return address.isEmpty ? nil : address
        }
    }

    /// True when `ip` falls in a loopback, link-local, or RFC 1918 private range.
    ///
    /// A public hostname that resolves into one of these ranges was almost
    /// certainly substituted by a captive portal or filtering resolver — that is
    /// a real DNS-interference signal, unlike a plain IP mismatch (which any
    /// load-balanced or CDN-fronted host produces legitimately).
    static func isNonRoutable(_ ip: String) -> Bool {
        if ip == "0.0.0.0" || ip == "::" || ip == "::1" { return true }
        if ip.hasPrefix("127.") || ip.hasPrefix("10.") { return true }
        if ip.hasPrefix("192.168.") || ip.hasPrefix("169.254.") { return true }
        if ip.hasPrefix("fe80:") || ip.hasPrefix("fc") || ip.hasPrefix("fd") { return true }

        let octets = ip.split(separator: ".")
        if octets.count == 4, octets[0] == "172", let second = Int(octets[1]), (16...31).contains(second) {
            return true
        }
        return false
    }
}
