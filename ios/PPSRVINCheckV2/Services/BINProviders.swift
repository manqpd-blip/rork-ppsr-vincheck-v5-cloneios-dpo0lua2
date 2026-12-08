import Foundation

// MARK: - Provider payloads

/// `data.handyapi.com` — the primary.
///
/// The upstream commercial database the free mirrors are built from: three
/// million ranges, refreshed daily. Works without an account, but the keyless
/// tier throttles after a dozen or so requests and then answers with
/// `Status: RATE LIMIT EXCEEDED` and `UNKNOWN` in every field — which is why
/// `Status` is checked rather than trusted to be `SUCCESS`.
nonisolated struct HandyAPIResponse: Codable, Sendable {
    let Status: String?
    let Scheme: String?
    /// Spelled `Type` on the wire. Swift will not accept a member with that name,
    /// because `Something.Type` already means the metatype, so it is mapped below.
    let cardType: String?
    let Issuer: String?
    let CardTier: String?
    let Country: HandyAPICountry?
    let Luhn: Bool?

    private enum CodingKeys: String, CodingKey {
        case Status
        case Scheme
        case cardType = "Type"
        case Issuer
        case CardTier
        case Country
        case Luhn
    }

    /// The country object is replaced by an empty string when throttled, so it has
    /// to survive being either shape.
    nonisolated struct HandyAPICountry: Codable, Sendable {
        let A2: String?
        let A3: String?
        let ISD: String?
        let Name: String?
        let Cont: String?
    }
}

/// `binlist.wellcart.pk` — first backup. A keyless mirror of the primary's data
/// on independent infrastructure, so it answers when the primary is throttled.
nonisolated struct WellcartBINResponse: Codable, Sendable {
    let bin: String?
    let scheme: String?
    let type: String?
    let card_tier: String?
    let luhn: Bool?
    let issuer: String?
    let country_a2: String?
    let country_a3: String?
    let country_isd: String?
    let country_name: String?
    let country_continent: String?
}

/// `bins.antipublic.cc` — second backup. Keyless, and the only free source that
/// carries the currency alongside the tier.
nonisolated struct AntipublicBINResponse: Codable, Sendable {
    let bin: String?
    let brand: String?
    let country: String?
    let country_name: String?
    let country_currencies: [String]?
    let bank: String?
    let level: String?
    let type: String?
}

/// `binlist.io` — an independent dataset, which makes it a genuine third opinion
/// rather than another copy of the same table. Carries number length and bank
/// contact details no other keyless source has.
nonisolated struct BinlistIOResponse: Codable, Sendable {
    let number: Number?
    let scheme: String?
    let type: String?
    let category: String?
    let country: Country?
    let bank: Bank?

    nonisolated struct Number: Codable, Sendable {
        let iin: String?
        let length: Int?
        let luhn: Bool?
    }

    nonisolated struct Country: Codable, Sendable {
        let alpha2: String?
        let alpha3: String?
        let name: String?
    }

    nonisolated struct Bank: Codable, Sendable {
        let name: String?
        let phone: String?
        let url: String?
        let city: String?
    }
}

/// `lookup.binlist.net` — last resort. Rate-limits after roughly five requests a
/// minute and has thinner coverage, so it is only asked when the others left a
/// gap; it does carry currency and full bank contact when it does answer.
nonisolated struct BinlistNetResponse: Codable, Sendable {
    let scheme: String?
    let type: String?
    let brand: String?
    let prepaid: Bool?
    let number: Number?
    let country: Country?
    let bank: Bank?

    nonisolated struct Number: Codable, Sendable {
        let length: Int?
        let luhn: Bool?
    }

    nonisolated struct Country: Codable, Sendable {
        let alpha2: String?
        let name: String?
        let currency: String?
    }

    nonisolated struct Bank: Codable, Sendable {
        let name: String?
        let url: String?
        let phone: String?
        let city: String?
    }
}

// MARK: - Provider

/// One remote source of BIN data.
nonisolated struct BINProvider: Sendable {
    /// Short name recorded against every field it supplies.
    let name: String
    /// Human-readable name for the card page and settings.
    let displayName: String
    /// True when an API key raises this provider's quota.
    let acceptsKey: Bool
    /// Performs the request. Returns `nil` for unreachable, throttled or unknown.
    let fetch: @Sendable (String, String?) async -> BINDetails?

    /// Providers in trust order: the primary first, then its backups.
    ///
    /// Order is the tie-breaker in every vote, so it is deliberate rather than
    /// incidental. It was set by testing all of them against real ranges from the
    /// app's own lists, not from their marketing pages.
    static let all: [BINProvider] = [
        BINProvider(
            name: "handyapi",
            displayName: "HandyAPI",
            acceptsKey: true,
            fetch: { bin, key in await fetchHandyAPI(bin, key: key) }
        ),
        BINProvider(
            name: "wellcart",
            displayName: "Wellcart",
            acceptsKey: false,
            fetch: { bin, _ in await fetchWellcart(bin) }
        ),
        BINProvider(
            name: "antipublic",
            displayName: "Antipublic",
            acceptsKey: false,
            fetch: { bin, _ in await fetchAntipublic(bin) }
        ),
        BINProvider(
            name: "binlist.io",
            displayName: "binlist.io",
            acceptsKey: false,
            fetch: { bin, _ in await fetchBinlistIO(bin) }
        ),
        BINProvider(
            name: "binlist.net",
            displayName: "binlist.net",
            acceptsKey: false,
            fetch: { bin, _ in await fetchBinlistNet(bin) }
        ),
    ]

    // MARK: - Transport

    private static func data(
        from url: URL,
        headers: [String: String] = [:]
    ) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        do {
            let session = try await NetworkController.authorizedSession()
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            // A provider that has quietly turned into a web page — one of the old
            // sources now serves a Cloudflare challenge — must read as a failure,
            // not as an answer with every field empty.
            guard let first = data.first, first == 0x7B || first == 0x5B else { return nil }
            return data
        } catch {
            AppLog.failure(AppLog.network, "BIN provider request failed", error: error)
            return nil
        }
    }

    // MARK: - Fetchers

    private static func fetchHandyAPI(_ bin: String, key: String?) async -> BINDetails? {
        guard let url = URL(string: "https://data.handyapi.com/bin/\(bin)") else { return nil }
        var headers: [String: String] = [:]
        if let key, !key.isEmpty {
            headers["x-api-key"] = key
        }
        guard let data = await data(from: url, headers: headers),
              let decoded = try? JSONDecoder().decode(HandyAPIResponse.self, from: data) else {
            return nil
        }

        // Throttling arrives as a 200 with the quota message in `Status` and
        // "UNKNOWN" in the fields, which would otherwise be stored as a bank name.
        let status = (decoded.Status ?? "").uppercased()
        guard status.isEmpty || status == "SUCCESS" else { return nil }

        var details = BINDetails(bin: bin)
        details.scheme = clean(decoded.Scheme)
        details.type = clean(decoded.cardType)
        details.category = clean(decoded.CardTier)
        details.issuer = clean(decoded.Issuer)
        details.country = clean(decoded.Country?.Name)
        details.countryCode = clean(decoded.Country?.A2).uppercased()
        details.countryCodeAlpha3 = clean(decoded.Country?.A3).uppercased()
        details.continent = clean(decoded.Country?.Cont)
        details.dialCode = clean(decoded.Country?.ISD)
        details.passesLuhn = decoded.Luhn
        return finish(details, source: "handyapi")
    }

    private static func fetchWellcart(_ bin: String) async -> BINDetails? {
        guard let url = URL(string: "https://binlist.wellcart.pk/api/lookup/\(bin)"),
              let data = await data(from: url),
              let decoded = try? JSONDecoder().decode(WellcartBINResponse.self, from: data) else {
            return nil
        }

        var details = BINDetails(bin: bin)
        details.scheme = clean(decoded.scheme)
        details.type = clean(decoded.type)
        details.category = clean(decoded.card_tier)
        details.issuer = clean(decoded.issuer)
        details.country = clean(decoded.country_name)
        details.countryCode = clean(decoded.country_a2).uppercased()
        details.countryCodeAlpha3 = clean(decoded.country_a3).uppercased()
        details.continent = clean(decoded.country_continent)
        details.dialCode = clean(decoded.country_isd)
        details.passesLuhn = decoded.luhn
        return finish(details, source: "wellcart")
    }

    private static func fetchAntipublic(_ bin: String) async -> BINDetails? {
        guard let url = URL(string: "https://bins.antipublic.cc/bins/\(bin)"),
              let data = await data(from: url),
              let decoded = try? JSONDecoder().decode(AntipublicBINResponse.self, from: data) else {
            return nil
        }

        var details = BINDetails(bin: bin)
        details.scheme = clean(decoded.brand)
        details.type = clean(decoded.type)
        details.category = clean(decoded.level)
        details.issuer = clean(decoded.bank)
        details.country = clean(decoded.country_name)
        details.countryCode = clean(decoded.country).uppercased()
        details.currency = clean(decoded.country_currencies?.first).uppercased()
        return finish(details, source: "antipublic")
    }

    private static func fetchBinlistIO(_ bin: String) async -> BINDetails? {
        guard let url = URL(string: "https://binlist.io/lookup/\(bin)/"),
              let data = await data(from: url),
              let decoded = try? JSONDecoder().decode(BinlistIOResponse.self, from: data) else {
            return nil
        }

        var details = BINDetails(bin: bin)
        details.scheme = clean(decoded.scheme)
        details.type = clean(decoded.type)
        details.category = clean(decoded.category)
        details.issuer = clean(decoded.bank?.name)
        details.issuerURL = clean(decoded.bank?.url)
        details.issuerPhone = clean(decoded.bank?.phone)
        details.issuerCity = clean(decoded.bank?.city)
        details.country = clean(decoded.country?.name)
        details.countryCode = clean(decoded.country?.alpha2).uppercased()
        details.countryCodeAlpha3 = clean(decoded.country?.alpha3).uppercased()
        details.numberLength = decoded.number?.length ?? 0
        details.passesLuhn = decoded.number?.luhn
        return finish(details, source: "binlist.io")
    }

    private static func fetchBinlistNet(_ bin: String) async -> BINDetails? {
        guard let url = URL(string: "https://lookup.binlist.net/\(bin)"),
              let data = await data(from: url, headers: ["Accept-Version": "3"]),
              let decoded = try? JSONDecoder().decode(BinlistNetResponse.self, from: data) else {
            return nil
        }

        var details = BINDetails(bin: bin)
        details.scheme = clean(decoded.scheme)
        details.type = clean(decoded.type)
        details.brandVariant = clean(decoded.brand)
        details.issuer = clean(decoded.bank?.name)
        details.issuerURL = clean(decoded.bank?.url)
        details.issuerPhone = clean(decoded.bank?.phone)
        details.issuerCity = clean(decoded.bank?.city)
        details.country = clean(decoded.country?.name)
        details.countryCode = clean(decoded.country?.alpha2).uppercased()
        details.currency = clean(decoded.country?.currency).uppercased()
        details.numberLength = decoded.number?.length ?? 0
        details.passesLuhn = decoded.number?.luhn
        details.isPrepaid = decoded.prepaid
        return finish(details, source: "binlist.net")
    }

    /// Stamps every filled field with its source, or returns `nil` for an empty answer.
    private static func finish(_ details: BINDetails, source: String) -> BINDetails? {
        var stamped = details
        guard stamped.hasAnyDetail else { return nil }
        for field in BINField.allCases where !stamped[keyPath: field.keyPath].isEmpty {
            stamped.attribution[field.rawValue] = source
        }
        stamped.isLoaded = true
        stamped.sources = [source]
        return stamped
    }

    /// Trims, and treats the strings these APIs use for "nothing" as nothing.
    ///
    /// They variously return literal "null", "N/A", "UNKNOWN" or "-" rather than an
    /// absent field, all of which would otherwise be displayed as a bank's name.
    static func clean(_ value: String?) -> String {
        guard let value else { return "" }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        if lowered.isEmpty || lowered == "null" || lowered == "n/a" || lowered == "na"
            || lowered == "unknown" || lowered == "none" || trimmed == "-" {
            return ""
        }
        return trimmed
    }
}
