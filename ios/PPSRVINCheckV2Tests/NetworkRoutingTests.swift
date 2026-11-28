import Foundation
import Testing
@testable import PPSRVINCheckV2

struct NetworkRoutingTests {
    @Test func everyPromisedModeExistsExactlyOnce() {
        #expect(Set(NetworkMode.allCases.map(\.rawValue)) == ["direct", "encryptedDNS", "socks5", "mullvad"])
        #expect(NetworkMode.allCases.filter(\.usesLoopbackProxy) == [.encryptedDNS, .socks5])
    }

    @Test func onlyDirectHasNowhereToFallBackTo() {
        #expect(!NetworkMode.direct.canFallBack)
        #expect(NetworkMode.allCases.filter(\.canFallBack) == [.encryptedDNS, .socks5, .mullvad])
    }

    @Test func aFallbackStampCanNeverBeMistakenForThePickedRoute() {
        let preferred = RouteStamp(mode: .mullvad, isPreferred: true, label: "Mullvad · Sydney")
        let fellBack = RouteStamp(mode: .mullvad, isPreferred: false, label: "Direct")

        #expect(preferred.tag == "Mullvad · Sydney")
        #expect(fellBack.tag == "Direct · fallback")
        #expect(preferred != fellBack)
    }

    @Test func resultsCarryTheRouteThatActuallyRanThem() {
        let stamp = RouteStamp(mode: .socks5, isPreferred: false, label: "Direct")
        let fellBack = CardTestResult(success: true, vin: "VIN", duration: 1, route: stamp)
        let onRoute = CardTestResult(
            success: true,
            vin: "VIN",
            duration: 1,
            route: RouteStamp(mode: .socks5, isPreferred: true, label: "SOCKS5")
        )
        // An attempt from before routes were recorded must not claim either.
        let unknown = CardTestResult(success: true, vin: "VIN", duration: 1)

        #expect(fellBack.tookFallback)
        #expect(!onRoute.tookFallback)
        #expect(!unknown.tookFallback)
        #expect(unknown.route == nil)
    }

    @Test func aCardCountsTheAttemptsThatTookAFallback() {
        let card = TestCard(number: "4111111111111111", expiryMonth: "01", expiryYear: "30", cvv: "123")
        card.recordResult(
            success: true,
            vin: "ONE",
            duration: 1,
            route: RouteStamp(mode: .mullvad, isPreferred: true, label: "Mullvad · Sydney")
        )
        card.recordRequeuedAttempt(
            vin: "TWO",
            duration: 1,
            reason: "timed out",
            route: RouteStamp(mode: .mullvad, isPreferred: false, label: "Direct")
        )

        #expect(card.fallbackCount == 1)
        #expect(card.totalTests == 2)
    }

    @Test func correctingAVerdictKeepsTheRouteItActuallyRanOn() {
        let card = TestCard(number: "4111111111111111", expiryMonth: "01", expiryYear: "30", cvv: "123")
        let stamp = RouteStamp(mode: .encryptedDNS, isPreferred: false, label: "Direct")
        card.recordRequeuedAttempt(vin: "VIN", duration: 2, reason: "no verdict", route: stamp)

        card.applyCorrection(success: true)

        #expect(card.status == .working)
        #expect(card.testResults.first?.route == stamp)
        #expect(card.testResults.first?.tookFallback == true)
    }

    @Test func routeHealthSeparatesCarryingOnFromRefusing() {
        #expect(RouteHealth.preferred.isPreferred)
        #expect(!RouteHealth.preferred.isFallback)
        #expect(RouteHealth.fallback(reason: "tunnel dropped").isFallback)
        #expect(!RouteHealth.recovering(reason: "checking").isFallback)
        #expect(RouteHealth.blocked(reason: "strict").detail == "strict")
    }

    @Test func encryptedDNSRejectsPlaintextAndCredentialedResolvers() {
        let plaintext = DNSResolver(name: "Bad", url: "http://dns.example/dns-query", isBuiltIn: false)
        let credentialed = DNSResolver(name: "Bad", url: "https://user:pass@dns.example/dns-query", isBuiltIn: false)
        let secure = DNSResolver(name: "Good", url: "https://dns.example/dns-query", isBuiltIn: false)

        #expect(!plaintext.isValid)
        #expect(!credentialed.isValid)
        #expect(secure.isValid)
    }

    @Test func everyBuiltInResolverIsAValidHTTPSWireEndpoint() {
        #expect(DNSResolverPresets.builtIns.count == 26)
        #expect(DNSResolverPresets.builtIns.allSatisfy { $0.isValid })
        #expect(DNSResolverPresets.builtIns.allSatisfy { $0.isBuiltIn })
        #expect(DNSResolverPresets.defaultResolver == DNSResolverPresets.mullvad)
        // One address, one entry: a duplicate would be picked twice by Rotate
        // and would make the health record for one of them meaningless.
        #expect(Set(DNSResolverPresets.builtIns.map(\.url)).count == DNSResolverPresets.builtIns.count)
    }

    /// Nine of the presets are run on Australian machines by their provider's own
    /// account; the rest are global services with Australian sites. The split is
    /// what the resolver list groups by, so it has to be stated, not inferred.
    @Test func theAustralianHostedPresetsAreTheOnesPromised() {
        let hosted = DNSResolverPresets.builtIns.filter { $0.hosting == .australia }
        #expect(hosted.count == 9)
        #expect(hosted.allSatisfy { !$0.location.isEmpty })
        #expect(DNSResolverPresets.builtIn(url: "https://syd02.dnscry.pt/dns-query")?.hosting == .australia)
        #expect(DNSResolverPresets.builtIn(url: "https://freedns.controld.com/p0")?.hosting == .globalWithAustralianNodes)
        #expect(DNSResolverPresets.builtIn(url: "https://nowhere.example/dns-query") == nil)
    }

    /// A resolver is the same resolver by address alone, so a pick stored by an
    /// older build without location or filtering still matches its preset.
    @Test func resolversAreEqualByAddress() {
        let bare = DNSResolver(name: "Mullvad", url: "https://dns.mullvad.net/dns-query", isBuiltIn: true)
        #expect(bare == DNSResolverPresets.mullvad)
        #expect(DNSResolverPresets.mullvadBase != DNSResolverPresets.mullvad)
    }

    /// ControlD's endpoints end in `/p0`, not `/dns-query`, and the query
    /// builder must leave that path alone rather than "correcting" it.
    @Test func aResolverPathThatIsNotDnsQueryIsKept() throws {
        let url = try #require(DoHWireResolver.queryURL(for: "https://freedns.controld.com/p0", hostname: "transact.ppsr.gov.au", qtype: 1))
        #expect(url.path == "/p0")
        #expect(url.query?.hasPrefix("dns=") == true)
    }

    @Test func wireQueryCarriesTheRequestedTransactionAndType() throws {
        let query = DoHWireResolver.buildQuery(
            hostname: "transact.ppsr.gov.au",
            qtype: 28,
            transactionID: 0x1234
        )

        #expect(query.count > 12)
        #expect(query[0] == 0x12)
        #expect(query[1] == 0x34)
        #expect(query.suffix(4) == Data([0x00, 0x1C, 0x00, 0x01]))
    }

    @Test func malformedHostnamesNeverBecomeDNSQueries() {
        #expect(DoHWireResolver.buildQuery(hostname: "", qtype: 1).isEmpty)
        #expect(DoHWireResolver.buildQuery(hostname: "bad..host", qtype: 1).isEmpty)
        #expect(DoHWireResolver.queryURL(for: "http://dns.example", hostname: "example.com", qtype: 1) == nil)
    }

    @Test func dnsAnswerMustMatchTransactionAndQuestionType() {
        let response = aResponse(transactionID: 0x1234, address: [203, 0, 113, 7])

        #expect(
            DoHWireResolver.extractAddresses(
                from: response,
                expectedTransactionID: 0x1234,
                expectedQType: 1
            ) == ["203.0.113.7"]
        )
        #expect(
            DoHWireResolver.extractAddresses(
                from: response,
                expectedTransactionID: 0x9999,
                expectedQType: 1
            ) == nil
        )
        #expect(
            DoHWireResolver.extractAddresses(
                from: response,
                expectedTransactionID: 0x1234,
                expectedQType: 28
            ) == nil
        )
    }

    @Test func relayParserKeepsOnlyActiveAustralianWireGuardServers() throws {
        let json = """
        {
          "locations": {
            "au-syd": {"city": "Sydney"},
            "us-nyc": {"city": "New York"}
          },
          "wireguard": {
            "relays": [
              {"location":"au-syd","active":true,"include_in_country":true,"hostname":"au-syd-wg-001","public_key":"AUKEY"},
              {"location":"au-syd","active":false,"include_in_country":true,"hostname":"au-syd-wg-002","public_key":"OFF"},
              {"location":"us-nyc","active":true,"include_in_country":true,"hostname":"us-nyc-wg-001","public_key":"USKEY"}
            ]
          }
        }
        """
        let relays = MullvadService.parseRelays(from: try #require(json.data(using: .utf8)))

        #expect(relays.count == 1)
        #expect(relays.first?.hostname == "au-syd-wg-001")
        #expect(relays.first?.city == "Sydney")
        #expect(relays.first?.endpointHost == "au-syd-wg-001.relays.mullvad.net")
    }

    @Test func mullvadProofNeedsBothMullvadAndAustralia() throws {
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let proof = try #require(MullvadService.parseProof(root: [
            "ip": "203.0.113.8",
            "country": "Australia",
            "city": "Sydney",
            "mullvad_exit_ip": true,
            "mullvad_exit_ip_hostname": "au-syd-wg-001",
        ], timestamp: timestamp))

        #expect(proof.isMullvadExit)
        #expect(proof.isAustralia)
        #expect(proof.timestamp == timestamp)
        #expect(proof.exitLine == "Sydney · au-syd-wg-001")
    }

    @Test func wireGuardHandoutIsAFullTunnel() {
        let device = MullvadDevice(name: "device", ipv4Address: "10.64.1.2", ipv6Address: "fc00::2")
        let relay = MullvadRelay(hostname: "au-syd-wg-001", city: "Sydney", pubkey: "PUBLIC")
        let config = MullvadService.wireGuardConfig(device: device, relay: relay, privateKey: "PRIVATE")

        #expect(config.contains("PrivateKey = PRIVATE"))
        #expect(config.contains("AllowedIPs = 0.0.0.0/0, ::/0"))
        #expect(config.contains("DNS = 10.64.0.1"))
        #expect(config.contains("Endpoint = au-syd-wg-001.relays.mullvad.net:51820"))
    }

    private func aResponse(transactionID: UInt16, address: [UInt8]) -> Data {
        var response = DoHWireResolver.buildQuery(
            hostname: "example.com",
            qtype: 1,
            transactionID: transactionID
        )
        response[2] = 0x81
        response[3] = 0x80
        response[6] = 0x00
        response[7] = 0x01
        response.append(contentsOf: [
            0xC0, 0x0C,
            0x00, 0x01,
            0x00, 0x01,
            0x00, 0x00, 0x00, 0x3C,
            0x00, 0x04,
        ])
        response.append(contentsOf: address)
        return response
    }
}
