import Foundation
import CryptoKit

/// Everything that talks to Mullvad's own servers.
///
/// Three jobs, all real:
/// 1. The live Australian relay list (`/app/v1/relays`).
/// 2. The connection proof (`am.i.mullvad.net/json`) — Mullvad's own word on
///    whether the phone is exiting through their network, and where.
/// 3. Device registration and a WireGuard config handout, so the account can
///    drive a real tunnel through the official WireGuard app.
///
/// All of these are deliberate exceptions to the active route: they must be
/// reachable directly, or Mullvad mode could never prove itself.
nonisolated enum MullvadService {
    private static let apiBase = URL(string: "https://api.mullvad.net")!
    static let proofURL = URL(string: "https://am.i.mullvad.net/json")!

    /// The gateway every Mullvad config uses for DNS.
    static let dnsGateway = "10.64.0.1"

    /// The WireGuard listen port Mullvad publishes.
    static let wireGuardPort = 51820

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config)
    }()

    // MARK: - Relays

    /// The live list of active Australian WireGuard relays.
    ///
    /// Relays live under `wireguard.relays` in the API response, each tagged
    /// with a location code (`au-syd`); the city names live in `locations`.
    static func fetchAustraliaRelays() async -> [MullvadRelay] {
        guard let url = URL(string: "https://api.mullvad.net/app/v1/relays") else { return [] }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return [] }
            return parseRelays(from: data)
        } catch {
            AppLog.failure(AppLog.network, "Mullvad relay list fetch failed", error: error)
            return []
        }
    }

    static func parseRelays(from data: Data) -> [MullvadRelay] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let locations = root["locations"] as? [String: Any],
              let wireguard = root["wireguard"] as? [String: Any],
              let relays = wireguard["relays"] as? [[String: Any]] else {
            return []
        }

        return relays.compactMap { relay -> MullvadRelay? in
            guard let locationCode = relay["location"] as? String,
                  locationCode.hasPrefix("au-"),
                  relay["active"] as? Bool == true,
                  relay["include_in_country"] as? Bool != false,
                  let hostname = relay["hostname"] as? String,
                  let pubkey = relay["public_key"] as? String, !pubkey.isEmpty else {
                return nil
            }
            let city = (locations[locationCode] as? [String: Any])?["city"] as? String ?? "Australia"
            return MullvadRelay(hostname: hostname, city: city, pubkey: pubkey)
        }
        .sorted { lhs, rhs in
            (lhs.city, lhs.hostname) < (rhs.city, rhs.hostname)
        }
    }

    // MARK: - Connection proof

    /// Asks `am.i.mullvad.net/json` where the phone's traffic is exiting.
    ///
    /// `nil` means the check itself could not be reached or parsed — the gate
    /// treats that as "not proven", never as "connected".
    static func connectionProof() async -> MullvadProof? {
        do {
            let (data, response) = try await session.data(from: proofURL)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ip = root["ip"] as? String else {
                return nil
            }
            return parseProof(root: root, timestamp: Date())
        } catch {
            AppLog.failure(AppLog.network, "Mullvad connection proof failed", error: error)
            return nil
        }
    }

    static func parseProof(root: [String: Any], timestamp: Date = Date()) -> MullvadProof? {
        guard let ip = root["ip"] as? String, !ip.isEmpty else { return nil }
        return MullvadProof(
            ip: ip,
            country: root["country"] as? String ?? "",
            city: root["city"] as? String ?? "",
            isMullvadExit: root["mullvad_exit_ip"] as? Bool ?? false,
            exitHostname: root["mullvad_exit_ip_hostname"] as? String,
            organization: root["organization"] as? String,
            timestamp: timestamp
        )
    }

    // MARK: - Account

    /// Exchanges an account number for an API access token.
    static func accessToken(for accountNumber: String) async -> String? {
        guard let url = URL(string: "https://api.mullvad.net/auth/v1/token") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["account_number": accountNumber])

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = root["access_token"] as? String, !token.isEmpty else {
                return nil
            }
            return token
        } catch {
            AppLog.failure(AppLog.network, "Mullvad access token request failed", error: error)
            return nil
        }
    }

    /// Registers a new WireGuard device under the account and returns the
    /// tunnel addresses Mullvad assigned to it.
    static func createDevice(accessToken: String, pubkey: String) async -> MullvadDevice? {
        guard let url = URL(string: "https://api.mullvad.net/accounts/v1/devices") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "pubkey": pubkey,
            "hijack_dns": false,
        ])

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ipv4 = root["ipv4_address"] as? String,
                  let ipv6 = root["ipv6_address"] as? String else {
                return nil
            }
            // The API serialises addresses as `10.64.x.y/32`; the config wants
            // the bare address with the prefix appended its own way.
            let strip = { (value: String) in value.split(separator: "/", maxSplits: 1).first.map(String.init) ?? value }
            return MullvadDevice(
                name: root["name"] as? String ?? "PPSR Check",
                ipv4Address: strip(ipv4),
                ipv6Address: strip(ipv6)
            )
        } catch {
            AppLog.failure(AppLog.network, "Mullvad device registration failed", error: error)
            return nil
        }
    }

    // MARK: - WireGuard handout

    /// A fresh Curve25519 key pair for a new WireGuard device.
    ///
    /// CryptoKit's Curve25519 is the same curve WireGuard uses, so the keys
    /// are directly interchangeable.
    static func generateKeyPair() -> (privateKey: String, publicKey: String)? {
        let key = Curve25519.KeyAgreement.PrivateKey()
        return (
            privateKey: Data(key.rawRepresentation).base64EncodedString(),
            publicKey: Data(key.publicKey.rawRepresentation).base64EncodedString()
        )
    }

    /// A wg-quick config the official WireGuard app imports directly.
    static func wireGuardConfig(
        device: MullvadDevice,
        relay: MullvadRelay,
        privateKey: String
    ) -> String {
        """
        [Interface]
        PrivateKey = \(privateKey)
        Address = \(device.ipv4Address)/32, \(device.ipv6Address)/128
        DNS = \(dnsGateway)

        [Peer]
        PublicKey = \(relay.pubkey)
        AllowedIPs = 0.0.0.0/0, ::/0
        Endpoint = \(relay.endpointHost):\(wireGuardPort)
        """
    }
}
