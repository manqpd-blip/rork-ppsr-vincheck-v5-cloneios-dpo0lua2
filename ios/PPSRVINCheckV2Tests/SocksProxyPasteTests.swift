import Foundation
import Testing
@testable import PPSRVINCheckV2

struct SocksProxyPasteTests {
    @Test func hostAndPort() throws {
        let parsed = try SocksProxyPasteParser.parse("proxy.example.com:1080").get()
        #expect(parsed.host == "proxy.example.com")
        #expect(parsed.port == 1080)
        #expect(!parsed.hasUsername)
        #expect(!parsed.hasPassword)
    }

    @Test func hostPortUserPassword() throws {
        let parsed = try SocksProxyPasteParser.parse("proxy.example.com:1080:alice:s3cret").get()
        #expect(parsed.host == "proxy.example.com")
        #expect(parsed.port == 1080)
        #expect(parsed.username == "alice")
        #expect(parsed.password == "s3cret")
        #expect(parsed.hasPassword)
    }

    @Test func passwordMayContainColons() throws {
        let parsed = try SocksProxyPasteParser.parse("proxy.example.com:1080:alice:a:b:c").get()
        #expect(parsed.username == "alice")
        #expect(parsed.password == "a:b:c")
    }

    @Test func userAtHostPort() throws {
        let parsed = try SocksProxyPasteParser.parse("alice:s3cret@proxy.example.com:9050").get()
        #expect(parsed.host == "proxy.example.com")
        #expect(parsed.port == 9050)
        #expect(parsed.username == "alice")
        #expect(parsed.password == "s3cret")
    }

    @Test func socks5URL() throws {
        let parsed = try SocksProxyPasteParser.parse("socks5://alice:s3cret@proxy.example.com:1080").get()
        #expect(parsed.host == "proxy.example.com")
        #expect(parsed.port == 1080)
        #expect(parsed.username == "alice")
        #expect(parsed.password == "s3cret")
    }

    @Test func socks5hURLWithoutCredentials() throws {
        let parsed = try SocksProxyPasteParser.parse("socks5h://10.0.0.8:1080").get()
        #expect(parsed.host == "10.0.0.8")
        #expect(parsed.port == 1080)
        #expect(!parsed.hasPassword)
    }

    @Test func emptyPasteNamesTheProblem() {
        #expect(SocksProxyPasteParser.parse("   ") == .failure(.empty))
        #expect(SocksProxyPasteParser.parse("") == .failure(.empty))
    }

    @Test func missingPortNamesTheProblem() {
        #expect(SocksProxyPasteParser.parse("proxy.example.com") == .failure(.missingPort))
    }

    @Test func invalidPortNamesTheProblem() {
        #expect(SocksProxyPasteParser.parse("proxy.example.com:99999") == .failure(.invalidPort))
        #expect(SocksProxyPasteParser.parse("proxy.example.com:abc") == .failure(.invalidPort))
        #expect(SocksProxyPasteParser.parse("proxy.example.com:0") == .failure(.invalidPort))
    }

    @Test func configurationDoesNotCarryThePassword() throws {
        let parsed = try SocksProxyPasteParser.parse("host:1080:user:secret").get()
        #expect(parsed.configuration.host == "host")
        #expect(parsed.configuration.port == 1080)
        #expect(parsed.configuration.username == "user")
        #expect(parsed.password == "secret")
    }
}
