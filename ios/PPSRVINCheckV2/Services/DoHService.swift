import Foundation

nonisolated struct DoHProvider: Sendable {
    let name: String
    let url: String
}

nonisolated struct DNSAnswer: Sendable {
    let ip: String
    let provider: String
    let latencyMs: Int
}

/// DNS-over-HTTPS for diagnostics — same wire-format stack the routing layer
/// uses (`DoHWireResolver`), on a direct session. Never traverses the SOCKS
/// loopback: a resolver must be reachable directly, or Encrypted DNS cannot
/// prove itself. Cloudflare JSON-over-authorizedSession was a second stack that
/// disagreed with healthy Mullvad/Quad9 wire routes.
@MainActor
final class DoHService {
    static let shared = DoHService()

    nonisolated static let cloudflare = DoHProvider(
        name: "Cloudflare",
        url: "https://cloudflare-dns.com/dns-query"
    )

    nonisolated static let providers: [DoHProvider] = [DoHService.cloudflare]

    var currentProvider: DoHProvider { DoHService.cloudflare }

    /// Resolves `hostname` to an IPv4 address over HTTPS wire-format DoH.
    nonisolated static func resolve(hostname: String, using provider: DoHProvider) async -> DNSAnswer? {
        let resolver = DNSResolver(
            name: provider.name,
            url: provider.url,
            isBuiltIn: true
        )
        guard let resolution = await DoHWireResolver.resolve(hostname: hostname, using: resolver) else {
            return nil
        }
        guard let ip = resolution.addresses.first else { return nil }
        return DNSAnswer(
            ip: ip,
            provider: resolution.resolverName ?? provider.name,
            latencyMs: resolution.latencyMs
        )
    }

    nonisolated static func resolveViaCloudflare(hostname: String) async -> DNSAnswer? {
        await resolve(hostname: hostname, using: cloudflare)
    }

    func preflightResolve(hostname: String) async -> (provider: String, ip: String, latencyMs: Int)? {
        guard let answer = await DoHService.resolveViaCloudflare(hostname: hostname) else {
            return nil
        }
        return (answer.provider, answer.ip, answer.latencyMs)
    }
}
