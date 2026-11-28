import Foundation

/// The route every outbound call prefers.
///
/// One mode at a time, chosen in the Connection sheet. A mode that cannot be
/// satisfied does not stop the app: traffic continues on the phone's own
/// network, the fallback is recorded on every result it carries, and the chosen
/// route is re-established in the background. Strict mode restores the
/// fail-closed behaviour, where an unproven route blocks instead.
nonisolated enum NetworkMode: String, CaseIterable, Identifiable, Sendable {
    case direct
    case encryptedDNS
    case socks5
    case mullvad

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .direct: "Direct"
        case .encryptedDNS: "Encrypted DNS"
        case .socks5: "SOCKS5"
        case .mullvad: "Mullvad"
        }
    }

    /// The short form used in the four-way segmented control.
    var shortName: String {
        switch self {
        case .direct: "Direct"
        case .encryptedDNS: "DNS"
        case .socks5: "SOCKS5"
        case .mullvad: "Mullvad"
        }
    }

    var symbolName: String {
        switch self {
        case .direct: "antenna.radiowaves.left.and.right"
        case .encryptedDNS: "lock.shield.fill"
        case .socks5: "point.3.connected.trianglepath.dotted"
        case .mullvad: "mountain.2.fill"
        }
    }

    /// One line describing what the mode does, for the sheet header.
    var summary: String {
        switch self {
        case .direct:
            "The phone's own network. Nothing is added."
        case .encryptedDNS:
            "Names are resolved over HTTPS by the resolver you pick; connections go out directly."
        case .socks5:
            "The browser and every app call go through one proxy you specify."
        case .mullvad:
            "Mullvad VPN, Australia only. Preferred whenever Mullvad's own check proves an Australian exit."
        }
    }

    /// Whether this mode can fall back to the phone's own network.
    ///
    /// Direct already is that network, so it has nowhere to fall back to and is
    /// never labelled as a fallback.
    var canFallBack: Bool { self != .direct }

    /// Whether this mode routes through the in-app loopback proxy.
    var usesLoopbackProxy: Bool {
        switch self {
        case .direct, .mullvad: false
        case .encryptedDNS, .socks5: true
        }
    }
}

/// Where a resolver is served from, as the provider itself publishes it.
///
/// The app never guesses this from an address. "Hosted in Australia" means the
/// provider runs that endpoint on Australian machines and says so; "Australian
/// nodes" means a global anycast service that lists Australian sites, where a
/// phone in Australia is very likely — but not guaranteed — to be answered from
/// one of them. Test All measures which is actually true from this phone.
nonisolated enum DNSHosting: String, Sendable, Equatable, CaseIterable {
    case australia
    case globalWithAustralianNodes

    var title: String {
        switch self {
        case .australia: "Hosted in Australia"
        case .globalWithAustralianNodes: "Australian nodes"
        }
    }

    var footnote: String {
        switch self {
        case .australia:
            "Run on Australian machines by the provider's own account."
        case .globalWithAustralianNodes:
            "Global services that list Australian sites. Which site answers is up to the network, so the times below are the truth from this phone."
        }
    }
}

/// A DNS-over-HTTPS resolver the user can pick for Encrypted DNS mode.
///
/// Two resolvers are the same resolver when their addresses match. The metadata
/// is descriptive and comes along for the ride; a stored pick is matched back to
/// its preset by address, never by name.
nonisolated struct DNSResolver: Identifiable, Equatable, Sendable {
    var id: String { url }
    let name: String
    let url: String
    let isBuiltIn: Bool
    /// The city or region the provider publishes for this endpoint.
    var location: String = ""
    /// Where the provider says it is served from.
    var hosting: DNSHosting = .globalWithAustralianNodes
    /// What the resolver blocks, if anything. Never the PPSR site.
    var filtering: String = "Unfiltered"

    static func == (lhs: DNSResolver, rhs: DNSResolver) -> Bool {
        lhs.url == rhs.url
    }

    /// Only HTTPS resolvers with an actual host are accepted. Allowing HTTP here
    /// would turn "Encrypted DNS" into plaintext DNS without telling the user.
    var validatedURL: URL? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false,
              components.user == nil,
              components.password == nil else {
            return nil
        }
        return components.url
    }

    var isValid: Bool { validatedURL != nil }
}

/// The built-in resolver presets.
///
/// Every entry here was verified against the RFC 8484 wire-format DoH API
/// (`application/dns-message` with GET and a base64url-encoded `dns` parameter)
/// by resolving the PPSR host through it. All 26 answer wire format, which is
/// the only DoH path the routing layer uses.
///
/// The original six:
///
/// - **Cloudflare** — https://cloudflare-dns.com/dns-query
/// - **Google** — https://dns.google/dns-query
/// - **Quad9** — https://dns.quad9.net/dns-query — rejects the JSON API.
/// - **Mullvad** — https://dns.mullvad.net/dns-query — rejects the JSON API.
/// - **AdGuard** — https://dns.adguard-dns.com/dns-query
/// - **NextDNS** — https://dns.nextdns.io/dns-query — default profile.
///
/// Hosted in Australia, by the provider's own published location:
///
/// - **dnscry.pt** — Sydney (`syd02`), Melbourne (`mel01`), Adelaide (`adl01`),
///   Brisbane (`bne01`), Perth (`per01`). Unfiltered, no logging. The site lists
///   one Sydney node; `syd01` does not exist, so Adelaide takes its place.
/// - **AdFilter** — Sydney, Perth, Adelaide. Blocks ads and malware.
/// - **Seby** — Sydney. Unfiltered, no logging.
///
/// Global services with Australian sites (anycast, so the network decides
/// which site answers): Cloudflare Security and Family; Quad9 Unsecured and
/// Secured+ECS; AdGuard Unfiltered and Family; Mullvad Base and Extended;
/// ControlD Unfiltered and Malware; OpenDNS.
///
/// AhaDNS Australia was checked and no longer resolves, so it is left out.
/// A resolver's filtering only ever concerns ads, trackers, malware or adult
/// content — none of it touches the PPSR site.
///
/// When the pinned resolver fails, the loopback proxy tries the other enabled
/// presets before giving up. In Rotate, every lookup starts from a random one.
nonisolated enum DNSResolverPresets {
    // MARK: The original six

    static let mullvad = DNSResolver(
        name: "Mullvad", url: "https://dns.mullvad.net/dns-query", isBuiltIn: true,
        location: "Global · Sydney site", hosting: .globalWithAustralianNodes, filtering: "Unfiltered"
    )
    static let cloudflare = DNSResolver(
        name: "Cloudflare", url: "https://cloudflare-dns.com/dns-query", isBuiltIn: true,
        location: "Global · Sydney, Melbourne, Brisbane, Perth, Adelaide", hosting: .globalWithAustralianNodes, filtering: "Unfiltered"
    )
    static let google = DNSResolver(
        name: "Google", url: "https://dns.google/dns-query", isBuiltIn: true,
        location: "Global · Sydney, Melbourne", hosting: .globalWithAustralianNodes, filtering: "Unfiltered"
    )
    static let quad9 = DNSResolver(
        name: "Quad9", url: "https://dns.quad9.net/dns-query", isBuiltIn: true,
        location: "Global · five Australian cities", hosting: .globalWithAustralianNodes, filtering: "Blocks malware"
    )
    static let adGuard = DNSResolver(
        name: "AdGuard", url: "https://dns.adguard-dns.com/dns-query", isBuiltIn: true,
        location: "Global · Sydney site", hosting: .globalWithAustralianNodes, filtering: "Blocks ads & trackers"
    )
    static let nextDNS = DNSResolver(
        name: "NextDNS", url: "https://dns.nextdns.io/dns-query", isBuiltIn: true,
        location: "Global · Sydney, Melbourne", hosting: .globalWithAustralianNodes, filtering: "Default profile"
    )

    // MARK: Hosted in Australia

    static let dnscryptSydney = DNSResolver(
        name: "dnscry.pt Sydney", url: "https://syd02.dnscry.pt/dns-query", isBuiltIn: true,
        location: "Sydney", hosting: .australia, filtering: "Unfiltered · no logs"
    )
    static let dnscryptMelbourne = DNSResolver(
        name: "dnscry.pt Melbourne", url: "https://mel01.dnscry.pt/dns-query", isBuiltIn: true,
        location: "Melbourne", hosting: .australia, filtering: "Unfiltered · no logs"
    )
    static let dnscryptAdelaide = DNSResolver(
        name: "dnscry.pt Adelaide", url: "https://adl01.dnscry.pt/dns-query", isBuiltIn: true,
        location: "Adelaide", hosting: .australia, filtering: "Unfiltered · no logs"
    )
    static let dnscryptBrisbane = DNSResolver(
        name: "dnscry.pt Brisbane", url: "https://bne01.dnscry.pt/dns-query", isBuiltIn: true,
        location: "Brisbane", hosting: .australia, filtering: "Unfiltered · no logs"
    )
    static let dnscryptPerth = DNSResolver(
        name: "dnscry.pt Perth", url: "https://per01.dnscry.pt/dns-query", isBuiltIn: true,
        location: "Perth", hosting: .australia, filtering: "Unfiltered · no logs"
    )
    static let adFilterSydney = DNSResolver(
        name: "AdFilter Sydney", url: "https://syd.adfilter.net/dns-query", isBuiltIn: true,
        location: "Sydney", hosting: .australia, filtering: "Blocks ads & malware"
    )
    static let adFilterPerth = DNSResolver(
        name: "AdFilter Perth", url: "https://per.adfilter.net/dns-query", isBuiltIn: true,
        location: "Perth", hosting: .australia, filtering: "Blocks ads & malware"
    )
    static let adFilterAdelaide = DNSResolver(
        name: "AdFilter Adelaide", url: "https://adl.adfilter.net/dns-query", isBuiltIn: true,
        location: "Adelaide", hosting: .australia, filtering: "Blocks ads & malware"
    )
    static let seby = DNSResolver(
        name: "Seby", url: "https://doh.seby.io/dns-query", isBuiltIn: true,
        location: "Sydney", hosting: .australia, filtering: "Unfiltered · no logs"
    )

    // MARK: Global services with Australian sites

    static let cloudflareSecurity = DNSResolver(
        name: "Cloudflare Security", url: "https://security.cloudflare-dns.com/dns-query", isBuiltIn: true,
        location: "Global · Sydney, Melbourne, Brisbane, Perth, Adelaide", hosting: .globalWithAustralianNodes, filtering: "Blocks malware"
    )
    static let cloudflareFamily = DNSResolver(
        name: "Cloudflare Family", url: "https://family.cloudflare-dns.com/dns-query", isBuiltIn: true,
        location: "Global · Sydney, Melbourne, Brisbane, Perth, Adelaide", hosting: .globalWithAustralianNodes, filtering: "Blocks malware & adult"
    )
    static let quad9Unsecured = DNSResolver(
        name: "Quad9 Unsecured", url: "https://dns10.quad9.net/dns-query", isBuiltIn: true,
        location: "Global · five Australian cities", hosting: .globalWithAustralianNodes, filtering: "Unfiltered"
    )
    static let quad9SecuredECS = DNSResolver(
        name: "Quad9 Secured + ECS", url: "https://dns11.quad9.net/dns-query", isBuiltIn: true,
        location: "Global · five Australian cities", hosting: .globalWithAustralianNodes, filtering: "Blocks malware · sends ECS"
    )
    static let adGuardUnfiltered = DNSResolver(
        name: "AdGuard Unfiltered", url: "https://unfiltered.adguard-dns.com/dns-query", isBuiltIn: true,
        location: "Global · Sydney site", hosting: .globalWithAustralianNodes, filtering: "Unfiltered"
    )
    static let adGuardFamily = DNSResolver(
        name: "AdGuard Family", url: "https://family.adguard-dns.com/dns-query", isBuiltIn: true,
        location: "Global · Sydney site", hosting: .globalWithAustralianNodes, filtering: "Blocks ads, trackers & adult"
    )
    static let mullvadBase = DNSResolver(
        name: "Mullvad Base", url: "https://base.dns.mullvad.net/dns-query", isBuiltIn: true,
        location: "Global · Sydney site", hosting: .globalWithAustralianNodes, filtering: "Blocks ads & trackers"
    )
    static let mullvadExtended = DNSResolver(
        name: "Mullvad Extended", url: "https://extended.dns.mullvad.net/dns-query", isBuiltIn: true,
        location: "Global · Sydney site", hosting: .globalWithAustralianNodes, filtering: "Blocks ads, trackers & malware"
    )
    static let controlDUnfiltered = DNSResolver(
        name: "ControlD Unfiltered", url: "https://freedns.controld.com/p0", isBuiltIn: true,
        location: "Global · Sydney, Melbourne", hosting: .globalWithAustralianNodes, filtering: "Unfiltered"
    )
    static let controlDMalware = DNSResolver(
        name: "ControlD Malware", url: "https://freedns.controld.com/p1", isBuiltIn: true,
        location: "Global · Sydney, Melbourne", hosting: .globalWithAustralianNodes, filtering: "Blocks malware"
    )
    static let openDNS = DNSResolver(
        name: "OpenDNS", url: "https://doh.opendns.com/dns-query", isBuiltIn: true,
        location: "Global · Sydney site", hosting: .globalWithAustralianNodes, filtering: "Blocks malware & phishing"
    )

    /// Every preset, Australian-hosted first.
    static let builtIns: [DNSResolver] = [
        // Hosted in Australia
        DNSResolverPresets.dnscryptSydney,
        DNSResolverPresets.dnscryptMelbourne,
        DNSResolverPresets.dnscryptAdelaide,
        DNSResolverPresets.dnscryptBrisbane,
        DNSResolverPresets.dnscryptPerth,
        DNSResolverPresets.adFilterSydney,
        DNSResolverPresets.adFilterPerth,
        DNSResolverPresets.adFilterAdelaide,
        DNSResolverPresets.seby,
        // Global services with Australian sites
        DNSResolverPresets.mullvad,
        DNSResolverPresets.mullvadBase,
        DNSResolverPresets.mullvadExtended,
        DNSResolverPresets.cloudflare,
        DNSResolverPresets.cloudflareSecurity,
        DNSResolverPresets.cloudflareFamily,
        DNSResolverPresets.google,
        DNSResolverPresets.quad9,
        DNSResolverPresets.quad9Unsecured,
        DNSResolverPresets.quad9SecuredECS,
        DNSResolverPresets.adGuard,
        DNSResolverPresets.adGuardUnfiltered,
        DNSResolverPresets.adGuardFamily,
        DNSResolverPresets.nextDNS,
        DNSResolverPresets.controlDUnfiltered,
        DNSResolverPresets.controlDMalware,
        DNSResolverPresets.openDNS,
    ]

    /// The preset with this address, if there is one.
    static func builtIn(url: String) -> DNSResolver? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        return builtIns.first { $0.url == trimmed }
    }

    /// The resolvers to try when the primary fails, excluding the primary itself
    /// and anything switched off.
    static func fallbacks(for primary: DNSResolver) -> [DNSResolver] {
        rotationPool().filter { $0 != primary }
    }

    /// The presets Rotate draws from right now: every built-in still switched on.
    ///
    /// Read at each lookup rather than captured when the route starts, so a
    /// resolver switched off mid-run leaves the pool at once.
    static func rotationPool() -> [DNSResolver] {
        builtIns.filter { DNSResolverHealthStore.shared.isEnabled($0) }
    }

    static let defaultResolver: DNSResolver = DNSResolverPresets.mullvad
}

/// The user-editable SOCKS5 endpoint. The password lives in the Keychain.
nonisolated struct SocksConfig: Equatable, Sendable {
    var host: String = ""
    var port: Int = 1080
    var username: String = ""

    var trimmedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isComplete: Bool {
        !trimmedHost.isEmpty && (1...65535).contains(port)
    }
}

/// One Australian Mullvad WireGuard relay, from the live relay list.
nonisolated struct MullvadRelay: Identifiable, Equatable, Sendable {
    var id: String { hostname }
    let hostname: String
    let city: String
    let pubkey: String

    /// The hostname WireGuard resolves for the endpoint: the API hands back
    /// bare names like `au-syd-wg-001`, which only resolve under
    /// `relays.mullvad.net`.
    var endpointHost: String {
        hostname.contains(".") ? hostname : "\(hostname).relays.mullvad.net"
    }
}

/// What `am.i.mullvad.net/json` says about the phone's current exit.
///
/// This is Mullvad's own check, so it is the proof the gate accepts — the app
/// never guesses from IP ranges or geo databases.
nonisolated struct MullvadProof: Equatable, Sendable {
    let ip: String
    let country: String
    let city: String
    let isMullvadExit: Bool
    let exitHostname: String?
    let organization: String?
    let timestamp: Date

    var isAustralia: Bool { country.lowercased() == "australia" }

    /// The one-line exit the chip and sheet show: city, then server if known.
    var exitLine: String {
        [city, exitHostname].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }
}

/// A device registered with the Mullvad account, carrying the tunnel addresses.
nonisolated struct MullvadDevice: Equatable, Sendable {
    let name: String
    let ipv4Address: String
    let ipv6Address: String
}

/// Which route actually carried a piece of work.
///
/// Stamped onto every result. Allowing a fallback is only honest if a result
/// that took one can never be mistaken for one that did not, so this travels
/// with the result rather than being inferred from whatever the mode happens to
/// be by the time somebody looks.
nonisolated struct RouteStamp: Equatable, Sendable {
    /// The mode that was chosen when the work ran.
    let mode: NetworkMode
    /// True when that chosen route carried it.
    let isPreferred: Bool
    /// What to show on the result's tag, e.g. `Mullvad · Sydney`.
    let label: String

    /// The short tag shown beside a result.
    var tag: String { isPreferred ? label : "\(label) · fallback" }
}

/// How the live route compares with the one the user picked.
nonisolated enum RouteHealth: Equatable, Sendable {
    /// The chosen route is carrying traffic.
    case preferred
    /// The chosen route is being established or re-established; work continues.
    case recovering(reason: String)
    /// The chosen route is down, so the phone's own network is carrying work.
    case fallback(reason: String)
    /// Strict only: the chosen route is down and nothing is sent.
    case blocked(reason: String)

    var isPreferred: Bool {
        if case .preferred = self { return true }
        return false
    }

    var isFallback: Bool {
        if case .fallback = self { return true }
        return false
    }

    var detail: String {
        switch self {
        case .preferred: ""
        case .recovering(let reason): reason
        case .fallback(let reason): reason
        case .blocked(let reason): reason
        }
    }
}

/// Whether the chosen route is currently able to carry traffic.
///
/// This describes the *chosen* route only. Whether work is refused when it is
/// blocked is a separate question, answered by Strict mode.
nonisolated enum GateState: Equatable, Sendable {
    case checking
    case open(detail: String)
    case blocked(reason: String)

    var isOpen: Bool {
        if case .open = self { return true }
        return false
    }

    var isBlocked: Bool {
        if case .blocked = self { return true }
        return false
    }

    var detail: String {
        switch self {
        case .checking: "Checking the route…"
        case .open(let detail): detail
        case .blocked(let reason): reason
        }
    }
}
