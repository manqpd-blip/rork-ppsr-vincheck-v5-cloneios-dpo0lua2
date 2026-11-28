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

// Field names match the RFC 8484 JSON wire format exactly.
nonisolated struct DoHResponse: Codable, Sendable {
    let Status: Int?
    let Answer: [DoHAnswerEntry]?
}

nonisolated struct DoHAnswerEntry: Codable, Sendable {
    let name: String?
    let type: Int?
    let TTL: Int?
    let data: String?
}

/// DNS-over-HTTPS resolution used for preflight hostname checks.
///
/// Cloudflare is deliberately the only resolver. This service used to rotate
/// through ten public providers (Google, Quad9, OpenDNS, Mullvad, AdGuard,
/// NextDNS, ControlD, CleanBrowsing, DNS.SB), but only Cloudflare reliably
/// returned a usable JSON `A` record from this client — the rest either reject
/// the `application/dns-json` accept type, answer on a non-standard port that
/// mobile networks filter, or serve a different response shape. The result was
/// a permanent "1/5 providers succeeded" warning on every diagnostic run, which
/// made a perfectly healthy connection look broken. Rotation has been removed
/// along with the dead providers.
@MainActor
final class DoHService {
    static let shared = DoHService()

    nonisolated static let cloudflare = DoHProvider(
        name: "Cloudflare",
        url: "https://cloudflare-dns.com/dns-query"
    )

    /// Every resolver this app will use. Kept as a collection so the settings UI
    /// can enumerate resolvers without special-casing a single entry.
    nonisolated static let providers: [DoHProvider] = [DoHService.cloudflare]

    /// The resolver used for the next preflight. There is only one, so this is
    /// stable rather than rotating.
    var currentProvider: DoHProvider { DoHService.cloudflare }

    /// Resolves `hostname` to an IPv4 address over HTTPS.
    ///
    /// Runs off the main actor: this is pure networking plus JSON decoding, and
    /// blocking the UI on it would stall the diagnostics screen.
    nonisolated static func resolve(hostname: String, using provider: DoHProvider) async -> DNSAnswer? {
        guard var components = URLComponents(string: provider.url) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "name", value: hostname),
            URLQueryItem(name: "type", value: "A"),
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 5)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")

        let stopwatch = Stopwatch()
        do {
            let session = try await NetworkController.authorizedSession()
            let (data, response) = try await session.data(for: request)
            let latencyMs = stopwatch.elapsedMs

            guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                return nil
            }

            let decoded = try JSONDecoder().decode(DoHResponse.self, from: data)
            guard let answers = decoded.Answer,
                  let aRecord = answers.first(where: { $0.type == 1 }),
                  let ip = aRecord.data else {
                return nil
            }

            return DNSAnswer(ip: ip, provider: provider.name, latencyMs: latencyMs)
        } catch {
            return nil
        }
    }

    /// Convenience for the only resolver in use.
    nonisolated static func resolveViaCloudflare(hostname: String) async -> DNSAnswer? {
        await resolve(hostname: hostname, using: cloudflare)
    }

    func preflightResolve(hostname: String) async -> (provider: String, ip: String, latencyMs: Int)? {
        guard let answer = await DoHService.resolveViaCloudflare(hostname: hostname) else {
            return nil
        }
        return (provider: answer.provider, ip: answer.ip, latencyMs: answer.latencyMs)
    }
}
