import Foundation

/// The three things a card can be filtered by, beyond the search box.
nonisolated enum CardFilterFacet: String, CaseIterable, Identifiable, Sendable {
    case bin
    case bank
    case country

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bin: "BIN"
        case .bank: "Bank"
        case .country: "Country"
        }
    }

    var icon: String {
        switch self {
        case .bin: "number"
        case .bank: "building.columns"
        case .country: "globe"
        }
    }

    /// What an empty value list means for this facet.
    var emptyMessage: String {
        switch self {
        case .bin: "No BINs to filter by yet."
        case .bank: "No bank names yet — they arrive with a card's details."
        case .country: "No countries yet — they arrive with a card's details."
        }
    }

    var selectionKeyPath: WritableKeyPath<CardFilterState, Set<String>> {
        switch self {
        case .bin:
            return \CardFilterState.bins
        case .bank:
            return \CardFilterState.banks
        case .country:
            return \CardFilterState.countries
        }
    }

    func value(from facets: CardFilterFacets) -> String {
        switch self {
        case .bin:
            return facets.bin
        case .bank:
            return facets.bank
        case .country:
            return facets.country
        }
    }
}

/// One card reduced to the values a filter cares about.
///
/// Pulling this out of the card model keeps the matching pure, so the rules can be
/// tested without building an observable card and a whole view around it.
nonisolated struct CardFilterFacets: Sendable, Equatable {
    var bin: String = ""
    var bank: String = ""
    var country: String = ""
    /// Everything the search box looks through, joined once.
    var haystack: String = ""
    /// True when PPSR failed this card. Not something to filter *by* — it is
    /// what decides whether the card belongs in the list at all.
    var isDead: Bool = false
}

/// One value offered by a filter, with how many cards carry it.
nonisolated struct CardFilterValue: Identifiable, Sendable, Equatable {
    let value: String
    let count: Int

    var id: String { value }
}

/// What the search-and-filter bar is currently narrowing by.
///
/// Held as view state rather than persisted: a filter that survives out of sight is
/// indistinguishable from cards having gone missing.
nonisolated struct CardFilterState: Sendable, Equatable {
    var search: String = ""
    var bins: Set<String> = []
    var banks: Set<String> = []
    var countries: Set<String> = []

    /// Whether failed cards sit in the list alongside the rest.
    ///
    /// Held here rather than as one screen's private toggle so a list and its
    /// search box can never disagree about which cards exist. The Cards screen
    /// used to drop dead cards before the search ever saw them, so searching
    /// for a number that had failed found nothing — which reads as a lost card
    /// rather than a hidden one.
    var includesDead: Bool = false

    /// Whether anything is *hiding* cards. Deliberately unaffected by
    /// `includesDead`, which only ever widens the list.
    var isActive: Bool {
        !search.isEmpty || !bins.isEmpty || !banks.isEmpty || !countries.isEmpty
    }

    /// How many facets are narrowing the list, counting the search box as one.
    var activeCount: Int {
        var total = 0
        if !search.isEmpty { total += 1 }
        if !bins.isEmpty { total += 1 }
        if !banks.isEmpty { total += 1 }
        if !countries.isEmpty { total += 1 }
        return total
    }

    /// Clears everything that is narrowing the list.
    ///
    /// `includesDead` is left alone on purpose: Clear exists to bring cards
    /// back, and a Clear that made a screenful of them vanish would be the one
    /// button in the app that does the opposite of what it says.
    mutating func clear() {
        search = ""
        bins.removeAll()
        banks.removeAll()
        countries.removeAll()
    }

    func selection(for facet: CardFilterFacet) -> Set<String> {
        self[keyPath: facet.selectionKeyPath]
    }

    mutating func toggle(_ value: String, in facet: CardFilterFacet) {
        var chosen = self[keyPath: facet.selectionKeyPath]
        if chosen.contains(value) {
            chosen.remove(value)
        } else {
            chosen.insert(value)
        }
        self[keyPath: facet.selectionKeyPath] = chosen
    }

    mutating func clear(_ facet: CardFilterFacet) {
        self[keyPath: facet.selectionKeyPath] = []
    }

    /// True when a card belongs on screen.
    ///
    /// Several values inside one filter mean "any of these"; different filters mean
    /// "all of these" — so a bank and a country together narrow rather than widen.
    func matches(_ facets: CardFilterFacets) -> Bool {
        // Asked first, and never counted as an active filter: a dead card is
        // left out for what it is, not for anything that was typed.
        if facets.isDead, !includesDead {
            return false
        }
        if !search.isEmpty {
            // Normalised, because card numbers are now shown in groups of four and
            // the obvious way to search for one is to copy it off the screen and
            // paste it in. Taking those spaces literally would find nothing.
            let term = CardDigits.normalisedSearch(search)
            if !term.isEmpty, !facets.haystack.localizedStandardContains(term) {
                return false
            }
        }
        if !bins.isEmpty, !bins.contains(facets.bin) {
            return false
        }
        if !banks.isEmpty, !banks.contains(facets.bank) {
            return false
        }
        if !countries.isEmpty, !countries.contains(facets.country) {
            return false
        }
        return true
    }

    /// A plain-language list of what is currently hiding cards.
    var activeSummary: String {
        var parts: [String] = []
        if !search.isEmpty { parts.append("the search “\(search)”") }
        parts.append(contentsOf: Self.summarise(bins, label: "BIN"))
        parts.append(contentsOf: Self.summarise(banks, label: "bank"))
        parts.append(contentsOf: Self.summarise(countries, label: "country"))
        return Self.list(parts)
    }

    private static func summarise(_ values: Set<String>, label: String) -> [String] {
        guard !values.isEmpty else { return [] }
        if values.count == 1, let only = values.first {
            return ["\(label) \(only)"]
        }
        return ["\(values.count) \(label) values"]
    }

    /// "a, b and c" — a readable list rather than comma-spliced fragments.
    private static func list(_ parts: [String]) -> String {
        guard let last = parts.last else { return "" }
        guard parts.count > 1 else { return last }
        return parts.dropLast().joined(separator: ", ") + " and " + last
    }

    /// Counts every distinct value for a facet, most used first then alphabetical.
    ///
    /// Ordered by count because the useful filter is almost always one of the few
    /// values that covers most of the list, not the one that is alphabetically first.
    static func values(for facet: CardFilterFacet, in facets: [CardFilterFacets]) -> [CardFilterValue] {
        var counts: [String: Int] = [:]
        for entry in facets {
            let value = facet.value(from: entry)
            guard !value.isEmpty else { continue }
            counts[value, default: 0] += 1
        }
        return counts
            .map { CardFilterValue(value: $0.key, count: $0.value) }
            .sorted { first, second in
                if first.count != second.count { return first.count > second.count }
                return first.value.localizedStandardCompare(second.value) == .orderedAscending
            }
    }
}

@MainActor
extension CardFilterFacets {
    /// The filterable values for one card.
    ///
    /// Bank and country follow the same rule as the exports: what the user typed
    /// wins over what the lookup found, so one card cannot appear under two banks.
    init(card: TestCard) {
        self.init()
        bin = card.binPrefix
        // A card waiting on a PayWay verify is neither dead nor working — it
        // stays findable in the library without requiring "Show Failed".
        isDead = card.status == .dead && !card.needsPayWayVerify
        let typedBank = card.billing?.bank ?? ""
        bank = typedBank.isEmpty ? (card.binData?.issuer ?? "") : typedBank
        let typedCountry = card.billing?.country ?? ""
        country = typedCountry.isEmpty ? (card.binData?.country ?? "") : typedCountry

        haystack = [
            card.number,
            card.brand.rawValue,
            card.binPrefix,
            bank,
            country,
            card.billing?.cardholderName ?? "",
            card.billing?.baseLabel ?? "",
            card.billing?.city ?? "",
            card.binData?.countryCode ?? "",
        ]
        .filter { !$0.isEmpty }
        .joined(separator: " ")
    }
}

@MainActor
extension CardFilterState {
    /// Narrows a list of cards, preserving their order.
    ///
    /// Still walks the list when nothing is typed but dead cards are being
    /// left out, because that rule has to hold either way.
    func apply(to cards: [TestCard]) -> [TestCard] {
        guard isActive || !includesDead else { return cards }
        return cards.filter { matches(CardFilterFacets(card: $0)) }
    }

    /// The facets for a list of cards, for building the value pickers.
    static func facets(of cards: [TestCard]) -> [CardFilterFacets] {
        cards.map(CardFilterFacets.init(card:))
    }
}
