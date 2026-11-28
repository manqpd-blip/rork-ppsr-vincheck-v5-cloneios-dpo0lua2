import Foundation

// MARK: - Attribution

/// One provider's claim about a single field.
///
/// Kept for the fields where providers disagreed, so a wrong bank name can be
/// traced back to whoever said it rather than being an anonymous mistake.
nonisolated struct BINClaim: Sendable, Codable, Equatable {
    let source: String
    let value: String
}

/// A field the lookup sources did not agree on, and how the vote was settled.
nonisolated struct BINDisagreement: Sendable, Codable, Equatable, Identifiable {
    /// The field's display title, e.g. "Bank".
    let field: String
    let chosen: String
    let chosenSource: String
    /// What the outvoted providers said, most trusted first.
    let rejected: [BINClaim]

    var id: String { field }

    /// The losing answers, for the line under a voted field on the card page.
    var rejectedSummary: String {
        rejected.map { "\($0.value) (\($0.source))" }.joined(separator: ", ")
    }

    var storageDictionary: [String: Any] {
        [
            "field": field,
            "chosen": chosen,
            "chosenSource": chosenSource,
            "rejected": rejected.map { ["source": $0.source, "value": $0.value] },
        ]
    }

    static func from(storage dict: [String: Any]) -> BINDisagreement? {
        guard let field = dict["field"] as? String else { return nil }
        let raw = dict["rejected"] as? [[String: String]] ?? []
        let rejected = raw.compactMap { entry -> BINClaim? in
            guard let source = entry["source"], let value = entry["value"] else { return nil }
            return BINClaim(source: source, value: value)
        }
        return BINDisagreement(
            field: field,
            chosen: dict["chosen"] as? String ?? "",
            chosenSource: dict["chosenSource"] as? String ?? "",
            rejected: rejected
        )
    }
}

// MARK: - Votable fields

/// The text fields a lookup can fill.
///
/// Listing them once is what lets the voter count ballots generically instead of
/// fourteen near-identical comparisons, and gives every field a title for the
/// attribution shown on the card page.
nonisolated enum BINField: String, CaseIterable, Sendable {
    case scheme
    case type
    case category
    case brandVariant
    case issuer
    case issuerURL
    case issuerPhone
    case issuerCity
    case country
    case countryCode
    case countryCodeAlpha3
    case currency
    case continent
    case dialCode

    var title: String {
        switch self {
        case .scheme: "Scheme"
        case .type: "Type"
        case .category: "Tier"
        case .brandVariant: "Brand"
        case .issuer: "Bank"
        case .issuerURL: "Website"
        case .issuerPhone: "Bank phone"
        case .issuerCity: "Bank city"
        case .country: "Country"
        case .countryCode: "Country code"
        case .countryCodeAlpha3: "Country code (3)"
        case .currency: "Currency"
        case .continent: "Continent"
        case .dialCode: "Dialling code"
        }
    }

    /// Written with explicit returns: a switch *expression* of key path literals has
    /// to be type-checked as one unit, and key path inference is expensive enough
    /// that fourteen of them in a single expression is measurable on every build.
    var keyPath: WritableKeyPath<BINDetails, String> {
        switch self {
        case .scheme:
            return \BINDetails.scheme
        case .type:
            return \BINDetails.type
        case .category:
            return \BINDetails.category
        case .brandVariant:
            return \BINDetails.brandVariant
        case .issuer:
            return \BINDetails.issuer
        case .issuerURL:
            return \BINDetails.issuerURL
        case .issuerPhone:
            return \BINDetails.issuerPhone
        case .issuerCity:
            return \BINDetails.issuerCity
        case .country:
            return \BINDetails.country
        case .countryCode:
            return \BINDetails.countryCode
        case .countryCodeAlpha3:
            return \BINDetails.countryCodeAlpha3
        case .currency:
            return \BINDetails.currency
        case .continent:
            return \BINDetails.continent
        case .dialCode:
            return \BINDetails.dialCode
        }
    }

    /// Fields whose wording varies between providers and so need loosening before
    /// ballots are counted.
    ///
    /// "JSC ALTYN BANK", "Jsc Altyn Bank" and "JSC Altyn Bank." are one answer,
    /// not three, and counting them separately would hand the vote to a minority.
    var isProseValue: Bool {
        switch self {
        case .issuer, .issuerCity, .country, .brandVariant, .issuerURL: true
        default: false
        }
    }
}

// MARK: - Merged result

/// Everything known about a card range, decided from every provider that answered.
///
/// A value type so it can cross from the lookup actor to the main actor safely,
/// and `Codable` so the on-disk cache survives a restart.
nonisolated struct BINDetails: Sendable, Codable, Equatable {
    let bin: String
    var scheme: String = ""
    /// credit / debit / prepaid.
    var type: String = ""
    /// The tier: classic, gold, platinum, world, business.
    var category: String = ""
    /// The brand variant, e.g. "Visa/Dankort".
    var brandVariant: String = ""
    var issuer: String = ""
    var issuerURL: String = ""
    var issuerPhone: String = ""
    var issuerCity: String = ""
    var country: String = ""
    var countryCode: String = ""
    var countryCodeAlpha3: String = ""
    var currency: String = ""
    var continent: String = ""
    var dialCode: String = ""
    /// Expected length of a number in this range, 0 when unknown.
    var numberLength: Int = 0
    var passesLuhn: Bool?
    var isPrepaid: Bool?
    var isLoaded: Bool = false
    /// Which providers contributed, most trusted first. Shown on the card page.
    var sources: [String] = []
    /// Which provider supplied each field, keyed by `BINField.rawValue`.
    var attribution: [String: String] = [:]
    /// Fields where the providers disagreed and a vote settled the answer.
    var disagreements: [BINDisagreement] = []
    /// How many providers answered with anything usable.
    var respondents: Int = 0

    static func empty(bin: String) -> BINDetails {
        BINDetails(bin: bin)
    }

    /// Which provider gave this field's value, or an empty string when unknown.
    func source(for field: BINField) -> String {
        attribution[field.rawValue] ?? ""
    }

    /// The recorded disagreement for a field, when the providers did not agree.
    func disagreement(for field: BINField) -> BINDisagreement? {
        disagreements.first { $0.field == field.title }
    }

    /// True when at least one field was decided by outvoting another source.
    var hasDisagreements: Bool { !disagreements.isEmpty }

    /// The flag for `countryCode`, derived rather than stored.
    ///
    /// Regional indicator symbols are exactly 127397 above the ASCII letters, so
    /// any two-letter code produces its flag without a lookup table.
    var flag: String {
        let code = countryCode.uppercased()
        guard code.count == 2 else { return "" }
        var result = ""
        for scalar in code.unicodeScalars {
            guard let flagScalar = UnicodeScalar(127397 + scalar.value) else { return "" }
            result.unicodeScalars.append(flagScalar)
        }
        return result
    }

    /// Continent codes spelled out, since a bare "EU" reads as a currency.
    ///
    /// Some providers already send the full word, which passes through untouched.
    var continentName: String {
        switch continent.uppercased() {
        case "AF": "Africa"
        case "AN": "Antarctica"
        case "AS": "Asia"
        case "EU": "Europe"
        case "NA": "North America"
        case "OC": "Oceania"
        case "SA": "South America"
        default: continent
        }
    }

    /// True when anything is known about the issuing bank.
    var hasIssuerDetail: Bool {
        !issuer.isEmpty || !issuerCity.isEmpty || !issuerPhone.isEmpty || !issuerURL.isEmpty
    }

    /// True when anything is known about the country.
    var hasCountryDetail: Bool {
        !country.isEmpty || !countryCode.isEmpty || !currency.isEmpty
            || !continent.isEmpty || !dialCode.isEmpty
    }

    /// True when at least one field beyond the BIN itself is known.
    var hasAnyDetail: Bool {
        !scheme.isEmpty || !type.isEmpty || !category.isEmpty || !issuer.isEmpty
            || !country.isEmpty || !currency.isEmpty || numberLength > 0
    }

    /// Fills empty fields from `other` without overwriting anything already known.
    ///
    /// Used only to top up a voted answer from a last-resort provider: a later
    /// source can complete an answer but never overturn a decided one.
    func merging(_ other: BINDetails) -> BINDetails {
        var merged = self
        for field in BINField.allCases where merged[keyPath: field.keyPath].isEmpty {
            let incoming = other[keyPath: field.keyPath]
            guard !incoming.isEmpty else { continue }
            merged[keyPath: field.keyPath] = incoming
            if let source = other.attribution[field.rawValue] {
                merged.attribution[field.rawValue] = source
            }
        }
        if merged.numberLength == 0 { merged.numberLength = other.numberLength }
        if merged.passesLuhn == nil { merged.passesLuhn = other.passesLuhn }
        if merged.isPrepaid == nil { merged.isPrepaid = other.isPrepaid }
        merged.isLoaded = merged.isLoaded || other.isLoaded
        for source in other.sources where !merged.sources.contains(source) {
            merged.sources.append(source)
        }
        return merged
    }

    /// A JSON-safe dictionary for the saved-cards file.
    ///
    /// Deliberately the same `binData` key and field names earlier builds used, so
    /// an existing save loads unchanged and simply lacks the newer fields.
    var storageDictionary: [String: Any] {
        var dict: [String: Any] = [
            "bin": bin,
            "scheme": scheme,
            "type": type,
            "category": category,
            "brandVariant": brandVariant,
            "issuer": issuer,
            "issuerURL": issuerURL,
            "issuerPhone": issuerPhone,
            "issuerCity": issuerCity,
            "country": country,
            "countryCode": countryCode,
            "countryCodeAlpha3": countryCodeAlpha3,
            "currency": currency,
            "continent": continent,
            "dialCode": dialCode,
            "numberLength": numberLength,
            "isLoaded": isLoaded,
            "sources": sources,
            "attribution": attribution,
            "respondents": respondents,
        ]
        if !disagreements.isEmpty {
            dict["disagreements"] = disagreements.map(\.storageDictionary)
        }
        if let passesLuhn { dict["passesLuhn"] = passesLuhn }
        if let isPrepaid { dict["isPrepaid"] = isPrepaid }
        return dict
    }

    /// Rebuilds from a saved dictionary, tolerating one written by an older build.
    static func from(storage dict: [String: Any]) -> BINDetails {
        let rawDisagreements = dict["disagreements"] as? [[String: Any]] ?? []
        return BINDetails(
            bin: dict["bin"] as? String ?? "",
            scheme: dict["scheme"] as? String ?? "",
            type: dict["type"] as? String ?? "",
            category: dict["category"] as? String ?? "",
            brandVariant: dict["brandVariant"] as? String ?? "",
            issuer: dict["issuer"] as? String ?? "",
            issuerURL: dict["issuerURL"] as? String ?? "",
            issuerPhone: dict["issuerPhone"] as? String ?? "",
            issuerCity: dict["issuerCity"] as? String ?? "",
            country: dict["country"] as? String ?? "",
            countryCode: dict["countryCode"] as? String ?? "",
            countryCodeAlpha3: dict["countryCodeAlpha3"] as? String ?? "",
            currency: dict["currency"] as? String ?? "",
            continent: dict["continent"] as? String ?? "",
            dialCode: dict["dialCode"] as? String ?? "",
            numberLength: dict["numberLength"] as? Int ?? 0,
            passesLuhn: dict["passesLuhn"] as? Bool,
            isPrepaid: dict["isPrepaid"] as? Bool,
            isLoaded: dict["isLoaded"] as? Bool ?? false,
            sources: dict["sources"] as? [String] ?? [],
            attribution: dict["attribution"] as? [String: String] ?? [:],
            disagreements: rawDisagreements.compactMap(BINDisagreement.from(storage:)),
            respondents: dict["respondents"] as? Int ?? 0
        )
    }

    // MARK: - Decoding

    /// Decoded field by field so a cache written by any build still loads.
    ///
    /// The synthesised initialiser throws the moment a key is missing, which would
    /// discard the entire cache — thousands of ranges — the first time a field is
    /// added. Everything here is optional with a fallback instead.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bin = try container.decodeIfPresent(String.self, forKey: .bin) ?? ""
        scheme = try container.decodeIfPresent(String.self, forKey: .scheme) ?? ""
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
        category = try container.decodeIfPresent(String.self, forKey: .category) ?? ""
        brandVariant = try container.decodeIfPresent(String.self, forKey: .brandVariant) ?? ""
        issuer = try container.decodeIfPresent(String.self, forKey: .issuer) ?? ""
        issuerURL = try container.decodeIfPresent(String.self, forKey: .issuerURL) ?? ""
        issuerPhone = try container.decodeIfPresent(String.self, forKey: .issuerPhone) ?? ""
        issuerCity = try container.decodeIfPresent(String.self, forKey: .issuerCity) ?? ""
        country = try container.decodeIfPresent(String.self, forKey: .country) ?? ""
        countryCode = try container.decodeIfPresent(String.self, forKey: .countryCode) ?? ""
        countryCodeAlpha3 = try container.decodeIfPresent(String.self, forKey: .countryCodeAlpha3) ?? ""
        currency = try container.decodeIfPresent(String.self, forKey: .currency) ?? ""
        continent = try container.decodeIfPresent(String.self, forKey: .continent) ?? ""
        dialCode = try container.decodeIfPresent(String.self, forKey: .dialCode) ?? ""
        numberLength = try container.decodeIfPresent(Int.self, forKey: .numberLength) ?? 0
        passesLuhn = try container.decodeIfPresent(Bool.self, forKey: .passesLuhn)
        isPrepaid = try container.decodeIfPresent(Bool.self, forKey: .isPrepaid)
        isLoaded = try container.decodeIfPresent(Bool.self, forKey: .isLoaded) ?? false
        sources = try container.decodeIfPresent([String].self, forKey: .sources) ?? []
        attribution = try container.decodeIfPresent([String: String].self, forKey: .attribution) ?? [:]
        disagreements = try container.decodeIfPresent([BINDisagreement].self, forKey: .disagreements) ?? []
        respondents = try container.decodeIfPresent(Int.self, forKey: .respondents) ?? 0
    }

    /// The memberwise initialiser, kept explicitly because writing `init(from:)`
    /// suppresses the synthesised one.
    init(
        bin: String,
        scheme: String = "",
        type: String = "",
        category: String = "",
        brandVariant: String = "",
        issuer: String = "",
        issuerURL: String = "",
        issuerPhone: String = "",
        issuerCity: String = "",
        country: String = "",
        countryCode: String = "",
        countryCodeAlpha3: String = "",
        currency: String = "",
        continent: String = "",
        dialCode: String = "",
        numberLength: Int = 0,
        passesLuhn: Bool? = nil,
        isPrepaid: Bool? = nil,
        isLoaded: Bool = false,
        sources: [String] = [],
        attribution: [String: String] = [:],
        disagreements: [BINDisagreement] = [],
        respondents: Int = 0
    ) {
        self.bin = bin
        self.scheme = scheme
        self.type = type
        self.category = category
        self.brandVariant = brandVariant
        self.issuer = issuer
        self.issuerURL = issuerURL
        self.issuerPhone = issuerPhone
        self.issuerCity = issuerCity
        self.country = country
        self.countryCode = countryCode
        self.countryCodeAlpha3 = countryCodeAlpha3
        self.currency = currency
        self.continent = continent
        self.dialCode = dialCode
        self.numberLength = numberLength
        self.passesLuhn = passesLuhn
        self.isPrepaid = isPrepaid
        self.isLoaded = isLoaded
        self.sources = sources
        self.attribution = attribution
        self.disagreements = disagreements
        self.respondents = respondents
    }
}
