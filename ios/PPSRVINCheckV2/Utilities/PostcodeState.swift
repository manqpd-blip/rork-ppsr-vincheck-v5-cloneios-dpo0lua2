import Foundation

/// Derives a state from a postcode rather than trusting the source column.
///
/// The State column in these exports is unreliable: it sometimes repeats the
/// city, and sometimes holds a US state. Postcodes, by contrast, map to exactly
/// one state by definition, so deriving is precise where copying is a gamble.
///
/// This also resolves the one genuinely ambiguous abbreviation for free. `WA` is
/// both Western Australia and Washington, but their postcodes cannot collide:
/// Australian codes are four digits and US ZIPs are five.
nonisolated enum PostcodeState {
    nonisolated enum Region: Sendable, Equatable {
        case australia
        case unitedStates
        case other
    }

    nonisolated struct Resolution: Sendable, Equatable {
        let state: String
        let region: Region
        /// Plain-language account of how the value was decided, shown in review.
        let reason: String

        static let unresolved = Resolution(state: "", region: .other, reason: "No matching postcode")
    }

    /// Australian postcode ranges. Each state owns fixed four-digit blocks.
    private static let australianRanges: [(range: ClosedRange<Int>, state: String)] = [
        (200...299, "ACT"),
        (800...899, "NT"),
        (900...999, "NT"),
        (1000...1999, "NSW"),
        (2000...2599, "NSW"),
        (2600...2618, "ACT"),
        (2619...2899, "NSW"),
        (2900...2920, "ACT"),
        (2921...2999, "NSW"),
        (3000...3999, "VIC"),
        (4000...4999, "QLD"),
        (5000...5999, "SA"),
        (6000...6999, "WA"),
        (7000...7999, "TAS"),
        (8000...8999, "VIC"),
        (9000...9999, "QLD"),
    ]

    /// US ZIP ranges keyed on the leading three digits.
    private static let usRanges: [(range: ClosedRange<Int>, state: String)] = [
        (5...5, "NY"), (6...9, "PR"),
        (10...27, "MA"), (28...29, "RI"), (30...38, "NH"), (39...49, "ME"),
        (50...59, "VT"), (60...69, "CT"), (70...89, "NJ"),
        (100...149, "NY"), (150...196, "PA"), (197...199, "DE"),
        (200...205, "DC"), (206...219, "MD"), (220...246, "VA"), (247...268, "WV"),
        (270...289, "NC"), (290...299, "SC"), (300...319, "GA"), (320...349, "FL"),
        (350...369, "AL"), (370...385, "TN"), (386...397, "MS"), (398...399, "GA"),
        (400...427, "KY"), (430...459, "OH"), (460...479, "IN"), (480...499, "MI"),
        (500...528, "IA"), (530...549, "WI"), (550...567, "MN"), (570...577, "SD"),
        (580...588, "ND"), (590...599, "MT"), (600...629, "IL"), (630...658, "MO"),
        (660...679, "KS"), (680...693, "NE"), (700...714, "LA"), (716...729, "AR"),
        (730...749, "OK"), (750...799, "TX"), (800...816, "CO"), (820...831, "WY"),
        (832...838, "ID"), (840...847, "UT"), (850...865, "AZ"), (870...884, "NM"),
        (889...898, "NV"), (900...961, "CA"), (967...968, "HI"), (970...979, "OR"),
        (980...994, "WA"), (995...999, "AK"),
    ]

    /// US state names and abbreviations, used to spot a US value in the State column.
    private static let usStateNames: Set<String> = [
        "alabama", "alaska", "arizona", "arkansas", "california", "colorado",
        "connecticut", "delaware", "districtofcolumbia", "florida", "georgia",
        "hawaii", "idaho", "illinois", "indiana", "iowa", "kansas", "kentucky",
        "louisiana", "maine", "maryland", "massachusetts", "michigan", "minnesota",
        "mississippi", "missouri", "montana", "nebraska", "nevada", "newhampshire",
        "newjersey", "newmexico", "newyork", "northcarolina", "northdakota", "ohio",
        "oklahoma", "oregon", "pennsylvania", "rhodeisland", "southcarolina",
        "southdakota", "tennessee", "texas", "utah", "vermont", "virginia",
        "washington", "westvirginia", "wisconsin", "wyoming", "puertorico",
    ]

    private static let usStateAbbreviations: Set<String> = [
        "al", "ak", "az", "ar", "ca", "co", "ct", "de", "dc", "fl", "ga", "hi",
        "id", "il", "in", "ia", "ks", "ky", "la", "me", "md", "ma", "mi", "mn",
        "ms", "mo", "mt", "ne", "nv", "nh", "nj", "nm", "ny", "nc", "nd", "oh",
        "ok", "or", "pa", "pr", "ri", "sc", "sd", "tn", "tx", "ut", "vt", "va",
        "wa", "wv", "wi", "wy",
    ]

    private static let australianStates: Set<String> = [
        "nsw", "vic", "qld", "sa", "wa", "tas", "nt", "act",
    ]

    /// Resolves a state from a postcode, using country only as a tie-breaker.
    static func resolve(postcode: String, country: String) -> Resolution {
        let digits = postcode.filter(\.isNumber)
        let countryRegion = region(forCountry: country)

        // A five-digit code is a ZIP and a four-digit code is Australian; the
        // lengths cannot overlap, so length is a stronger signal than the country
        // column, which is frequently blank or inconsistent.
        if digits.count == 5, let value = Int(digits.prefix(3)) {
            if let match = usRanges.first(where: { $0.range.contains(value) }) {
                return Resolution(
                    state: match.state,
                    region: .unitedStates,
                    reason: "Derived from ZIP \(digits)"
                )
            }
            return Resolution(state: "", region: .unitedStates, reason: "ZIP \(digits) is not assigned")
        }

        if digits.count == 4 || (digits.count == 3 && countryRegion == .australia) {
            let padded = digits.count == 3 ? "0" + digits : digits
            if let value = Int(padded),
               let match = australianRanges.first(where: { $0.range.contains(value) }) {
                return Resolution(
                    state: match.state,
                    region: .australia,
                    reason: "Derived from postcode \(padded)"
                )
            }
            return Resolution(state: "", region: .australia, reason: "Postcode \(padded) is not assigned")
        }

        guard !digits.isEmpty else {
            return Resolution(state: "", region: countryRegion, reason: "No postcode in this row")
        }
        return Resolution(
            state: "",
            region: countryRegion,
            reason: "Postcode \(digits) does not match a known format"
        )
    }

    /// Best-effort country classification from free text.
    static func region(forCountry country: String) -> Region {
        let key = TextSanitizer.comparisonKey(country)
        guard !key.isEmpty else { return .other }

        let australian: Set<String> = ["au", "aus", "australia", "commonwealthofaustralia"]
        let american: Set<String> = [
            "us", "usa", "unitedstates", "unitedstatesofamerica", "america", "ussa",
        ]
        if australian.contains(key) { return .australia }
        if american.contains(key) { return .unitedStates }
        return .other
    }

    /// True when a State value looks like a US state, by name or abbreviation.
    static func looksLikeUSState(_ value: String) -> Bool {
        let key = TextSanitizer.comparisonKey(value)
        guard !key.isEmpty else { return false }
        if usStateNames.contains(key) { return true }
        // A bare abbreviation shared with an Australian state is not evidence of
        // a US address on its own, so those are excluded here.
        return usStateAbbreviations.contains(key) && !australianStates.contains(key)
    }

    /// True when a value is a recognised Australian state.
    static func looksLikeAustralianState(_ value: String) -> Bool {
        let key = TextSanitizer.comparisonKey(value)
        let names: Set<String> = [
            "newsouthwales", "victoria", "queensland", "southaustralia",
            "westernaustralia", "tasmania", "northernterritory",
            "australiancapitalterritory",
        ]
        return australianStates.contains(key) || names.contains(key)
    }
}
