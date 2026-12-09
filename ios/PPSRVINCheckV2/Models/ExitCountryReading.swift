import Foundation

/// Where the app's traffic was last seen leaving from.
///
/// Deliberately three-valued. "Somewhere else" and "could not tell" lead to the
/// same warning, but they are not the same fact: one means a source answered and
/// named a country, the other means nothing answered at all. The popup, the
/// connection sheet and the run log all have to be able to say which happened,
/// so the difference is kept rather than flattened into a Bool.
nonisolated enum ExitCountryVerdict: String, Sendable, Equatable {
    /// At least one source put the exit in Australia.
    case australia
    /// Every source that answered put it somewhere else.
    case elsewhere
    /// Nothing answered, so where the traffic leaves from is unproven.
    case unknown
}

/// One source's answer to "where is this connection leaving from".
nonisolated struct ExitCountryAnswer: Sendable, Equatable {
    /// Which check produced this, for the log line and the sheet.
    let source: String
    /// The country as the source spells it, which may be empty.
    let countryName: String
    /// The two-letter code, uppercased, which may be empty.
    let countryCode: String
    let ip: String

    /// True when either half of the answer names Australia.
    ///
    /// Both are checked because the two sources disagree about which they send:
    /// one gives `"Australia"` with no code, the other `"AU"` with no name.
    var isAustralia: Bool {
        countryCode.uppercased() == "AU" || countryName.lowercased() == "australia"
    }
}

/// The combined verdict of every exit check that answered.
nonisolated struct ExitCountryReading: Sendable, Equatable {
    let verdict: ExitCountryVerdict
    /// The country to show, preferring a spelled-out name over a bare code.
    let country: String
    let countryCode: String
    let ip: String
    /// The sources that actually answered, in the order they were asked.
    let sources: [String]
    let timestamp: Date

    var isAustralia: Bool { verdict == .australia }

    /// What the app is willing to call this location, for a sentence.
    ///
    /// Country and address together, because either alone is useless: a country
    /// with no address cannot be checked against anything, and an address with
    /// no country is just a number.
    var locationLine: String {
        let parts = [country, ip].filter { !$0.isEmpty }
        return parts.isEmpty ? "an unknown address" : parts.joined(separator: " · ")
    }

    /// The body of the warning popup.
    var warningMessage: String {
        switch verdict {
        case .australia:
            return "PPSR reports FAIL with non Australian IPs."
        case .elsewhere:
            return "PPSR reports FAIL with non Australian IPs.\n\nThis connection is leaving from \(locationLine).\n\nUse an Australian VPN (Mullvad → Australia) before burning more reports."
        case .unknown:
            return "PPSR reports FAIL with non Australian IPs.\n\nThe app could not work out where this connection is leaving from, so it cannot promise the address is Australian.\n\nUse an Australian VPN (Mullvad → Australia) unless you already know the exit is AU."
        }
    }

    /// The line written into the run log when work goes out anyway.
    var logLine: String {
        switch verdict {
        case .australia:
            return "Exit checked: Australia (\(locationLine))"
        case .elsewhere:
            return "Running from a non-Australian address — \(locationLine). PPSR reports fail on these."
        case .unknown:
            return "Running without a confirmed exit country — no location check answered. PPSR reports fail on non-Australian addresses."
        }
    }

    /// The short line the connection sheet shows.
    var sheetLine: String {
        switch verdict {
        case .australia: "Australia · \(ip.isEmpty ? "confirmed" : ip)"
        case .elsewhere: locationLine
        case .unknown: "Could not tell"
        }
    }

    /// Identifies *where* this reading puts the connection.
    ///
    /// Accepting a warning silences it for that one place only. Without the
    /// address in here, dismissing a warning about a German exit would go on
    /// silencing the warning after the user switched to a Singaporean one.
    var signature: String { "\(verdict.rawValue)|\(countryCode)|\(ip)" }

    /// Folds every answer that came back into one verdict.
    ///
    /// Generous on purpose: one source naming Australia is enough. The two
    /// checks are independent services with independent outages, and a warning
    /// that cried wolf whenever one of them was slow would be trained away
    /// within a day — which would cost far more than the rare case where they
    /// genuinely disagree.
    static func combine(_ answers: [ExitCountryAnswer], timestamp: Date = Date()) -> ExitCountryReading {
        let sources = answers.map(\.source)

        guard let first = answers.first else {
            return ExitCountryReading(
                verdict: .unknown,
                country: "",
                countryCode: "",
                ip: "",
                sources: [],
                timestamp: timestamp
            )
        }

        let chosen = answers.first(where: \.isAustralia) ?? first
        // The name is preferred where a source bothered to send one, so the
        // popup says "Germany" rather than "DE".
        let name = answers.compactMap { $0.countryName.isEmpty ? nil : $0.countryName }.first
        let code = answers.compactMap { $0.countryCode.isEmpty ? nil : $0.countryCode.uppercased() }.first
        let address = answers.compactMap { $0.ip.isEmpty ? nil : $0.ip }.first

        return ExitCountryReading(
            verdict: chosen.isAustralia ? .australia : .elsewhere,
            country: name ?? code ?? "",
            countryCode: code ?? "",
            ip: address ?? "",
            sources: sources,
            timestamp: timestamp
        )
    }
}
