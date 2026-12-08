import Foundation

/// Works out which country this app's traffic is leaving from, and remembers
/// whether the user has already been told about it.
///
/// A warning, never a wall. Nothing here refuses anything: the only questions it
/// answers are "where are we leaving from" and "has the user seen this already".
/// Whether to act on that is entirely the caller's business, which is why this
/// type has no reference to the run machinery at all.
///
/// Two sources are asked at once, through the app's live route rather than a
/// fresh direct session. That distinction is the whole point: on a SOCKS5 or
/// DNS route the phone's own address and the address PPSR sees are different,
/// and only the second one decides whether a report succeeds.
@MainActor
@Observable
final class ExitCountryGuard {
    static let shared = ExitCountryGuard()

    /// The last reading, however old.
    private(set) var reading: ExitCountryReading?

    /// True while a check is on the wire, for the sheet's spinner.
    private(set) var isChecking: Bool = false

    /// How long a reading is reused before another one is fetched.
    static let readingLifetime: TimeInterval = 120

    /// How long a "Continue Anyway" keeps the warning down.
    ///
    /// Two minutes, so opening the app and immediately starting a run does not
    /// show the same popup twice in a row, while a location that changes an hour
    /// later still gets its warning.
    static let acceptanceLifetime: TimeInterval = 120

    /// Each source gets this long before it is treated as not having answered.
    ///
    /// Short on purpose. This sits between a press and a run starting, so a
    /// source that has gone away must cost a moment, not a wait.
    static let probeTimeout: TimeInterval = 6

    private var acceptedSignature: String?
    private var acceptedAt: Date?
    private var inFlight: Task<ExitCountryReading, Never>?

    /// The route the current reading was taken on.
    ///
    /// A reading measures a route, so changing the route throws it away rather
    /// than letting a Sydney answer vouch for a Frankfurt connection.
    private var readingGeneration: UInt64 = 0

    private init() {}

    // MARK: - Reading

    /// The last reading, if it is young enough and was taken on this route.
    var freshReading: ExitCountryReading? {
        guard let reading else { return nil }
        guard readingGeneration == NetworkController.shared.liveRouteGeneration else { return nil }
        guard Date().timeIntervalSince(reading.timestamp) <= Self.readingLifetime else { return nil }
        return reading
    }

    /// Asks where this connection is leaving from, reusing a recent answer.
    ///
    /// Pass `maxAge: 0` to force a fresh look — which is what returning to the
    /// app does, since the usual reason to leave is to go and change the VPN.
    @discardableResult
    func read(maxAge: TimeInterval = ExitCountryGuard.readingLifetime) async -> ExitCountryReading {
        let generation = NetworkController.shared.liveRouteGeneration
        if let reading,
           readingGeneration == generation,
           Date().timeIntervalSince(reading.timestamp) <= maxAge {
            return reading
        }

        // A second caller joins the check already running rather than starting a
        // rival one — but only when it is for the same route generation. Never
        // join a probe whose generation is unknown (0) or stale: that reading
        // was measured on a previous SOCKS/Direct session.
        if let inFlight, readingGeneration == generation, readingGeneration != 0 {
            let joined = await inFlight.value
            let live = NetworkController.shared.liveRouteGeneration
            if live == generation {
                return joined
            }
            // Route moved under us — fall through and probe again.
        }

        let session = NetworkController.shared.currentRouteSession()
        let task = Task { await Self.probeAll(session: session) }
        inFlight = task
        isChecking = true
        let result = await task.value
        inFlight = nil
        isChecking = false
        let liveGeneration = NetworkController.shared.liveRouteGeneration
        reading = result
        readingGeneration = liveGeneration
        return result
    }

    // MARK: - Whether to say anything

    /// Whether the warning belongs on screen for this reading.
    ///
    /// An Australian exit is never warned about. Anything else is, unless the
    /// user waved this exact location through in the last couple of minutes.
    func needsWarning(_ reading: ExitCountryReading) -> Bool {
        guard !reading.isAustralia else { return false }
        guard let acceptedSignature, let acceptedAt else { return true }
        guard acceptedSignature == reading.signature else { return true }
        return Date().timeIntervalSince(acceptedAt) > Self.acceptanceLifetime
    }

    /// Remembers a "Continue Anyway" against this exact location.
    func accept(_ reading: ExitCountryReading) {
        acceptedSignature = reading.signature
        acceptedAt = Date()
    }

    /// Forgets the acceptance, so the next check asks again.
    func clearAcceptance() {
        acceptedSignature = nil
        acceptedAt = nil
    }

    // MARK: - The checks themselves

    /// The two independent checks, asked together.
    ///
    /// Independent services with independent outages, which is the point: one of
    /// them being down must not turn a perfectly good Australian connection into
    /// an unknown one and warn about it.
    nonisolated enum Probe: String, CaseIterable, Sendable {
        case mullvad
        case countryIs

        var name: String {
            switch self {
            case .mullvad: "am.i.mullvad.net"
            case .countryIs: "api.country.is"
            }
        }

        var url: URL {
            switch self {
            case .mullvad: URL(string: "https://am.i.mullvad.net/json")!
            case .countryIs: URL(string: "https://api.country.is/")!
            }
        }

        /// Reads one source's JSON.
        ///
        /// Refuses a half-read answer: a body that parses but names neither a
        /// country nor an address is treated as no answer, because reporting
        /// "leaving from ''" would be worse than admitting nothing came back.
        func read(_ data: Data) -> ExitCountryAnswer? {
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let ip = (root["ip"] as? String) ?? ""
            let name: String
            let code: String
            switch self {
            case .mullvad:
                name = (root["country"] as? String) ?? ""
                code = (root["country_code"] as? String) ?? ""
            case .countryIs:
                name = ""
                code = (root["country"] as? String) ?? ""
            }
            guard !name.isEmpty || !code.isEmpty else { return nil }
            return ExitCountryAnswer(source: self.name, countryName: name, countryCode: code, ip: ip)
        }
    }

    /// Asks every source at once and folds the answers into one reading.
    nonisolated static func probeAll(session: URLSession) async -> ExitCountryReading {
        let answers = await withTaskGroup(of: (Int, ExitCountryAnswer?).self) { group in
            for (index, probe) in Probe.allCases.enumerated() {
                group.addTask { (index, await ask(probe, session: session)) }
            }
            var collected: [(Int, ExitCountryAnswer)] = []
            for await (index, answer) in group {
                if let answer { collected.append((index, answer)) }
            }
            // Ordered by how they were asked rather than by who was quickest, so
            // the same two answers always fold into the same reading.
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return ExitCountryReading.combine(answers)
    }

    private nonisolated static func ask(_ probe: Probe, session: URLSession) async -> ExitCountryAnswer? {
        var request = URLRequest(
            url: probe.url,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: probeTimeout
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // A neutral agent, matching the connection diagnostics: this check is the
        // app asking about itself, so it does not borrow a browser's identity.
        request.setValue(ConnectionDiagnosticService.probeUserAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return probe.read(data)
        } catch {
            return nil
        }
    }
}
