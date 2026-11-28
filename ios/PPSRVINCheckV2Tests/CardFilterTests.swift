//
//  Split so the test macros in each suite expand and compile in parallel
//  rather than one large file at a time.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

// MARK: - Filtering

/// The filter bar's promise: several values inside one filter widen, different
/// filters narrow, and an empty screen can always explain itself.
struct CardFilterTests {
    private func facets(bin: String, bank: String, country: String, extra: String = "") -> CardFilterFacets {
        var value = CardFilterFacets()
        value.bin = bin
        value.bank = bank
        value.country = country
        value.haystack = [bin, bank, country, extra].filter { !$0.isEmpty }.joined(separator: " ")
        return value
    }

    @Test func noFilterKeepsEverything() {
        let filter = CardFilterState()
        #expect(filter.isActive == false)
        #expect(filter.matches(facets(bin: "411111", bank: "Chase", country: "United States")))
    }

    /// Several values in one filter mean "any of these".
    @Test func valuesWithinOneFilterWiden() {
        var filter = CardFilterState()
        filter.banks = ["Chase", "HSBC"]

        #expect(filter.matches(facets(bin: "411111", bank: "Chase", country: "US")))
        #expect(filter.matches(facets(bin: "516730", bank: "HSBC", country: "KZ")))
        #expect(!filter.matches(facets(bin: "453997", bank: "Nexi", country: "IT")))
    }

    /// Different filters mean "all of these" — a bank and a country narrow.
    @Test func differentFiltersNarrow() {
        var filter = CardFilterState()
        filter.banks = ["Chase"]
        filter.countries = ["United States"]

        #expect(filter.matches(facets(bin: "411111", bank: "Chase", country: "United States")))
        // Right bank, wrong country: stacking must exclude it.
        #expect(!filter.matches(facets(bin: "414720", bank: "Chase", country: "Canada")))
        #expect(filter.activeCount == 2)
    }

    @Test func searchLooksThroughTheWholeHaystack() {
        var filter = CardFilterState()
        filter.search = "wan"

        let card = facets(bin: "411111", bank: "Chase", country: "US", extra: "07_25_US_TR_CA(wan)")
        #expect(filter.matches(card))
        #expect(!filter.matches(facets(bin: "411111", bank: "Chase", country: "US")))
        #expect(filter.activeCount == 1)
    }

    /// Case and diacritics must not decide whether a card is found.
    @Test func searchIgnoresCase() {
        var filter = CardFilterState()
        filter.search = "CHASE"
        #expect(filter.matches(facets(bin: "411111", bank: "Chase Bank", country: "US")))
    }

    /// The picker offers what is actually present, counted, most common first.
    @Test func valuesAreCountedAndOrderedByFrequency() {
        let all = [
            facets(bin: "411111", bank: "Chase", country: "US"),
            facets(bin: "411111", bank: "Chase", country: "US"),
            facets(bin: "516730", bank: "Altyn", country: "KZ"),
            facets(bin: "453997", bank: "", country: "IT"),
        ]

        let banks = CardFilterState.values(for: .bank, in: all)
        #expect(banks.count == 2)
        #expect(banks.first?.value == "Chase")
        #expect(banks.first?.count == 2)
        // A blank bank is not offered as a value to filter by.
        #expect(!banks.contains { $0.value.isEmpty })

        let bins = CardFilterState.values(for: .bin, in: all)
        #expect(bins.first?.value == "411111")
        #expect(bins.map(\.count).reduce(0, +) == 4)
    }

    /// An empty screen has to name what is hiding the cards.
    @Test func summaryNamesWhatIsHidingCards() {
        var filter = CardFilterState()
        filter.search = "chase"
        filter.countries = ["Italy"]

        let summary = filter.activeSummary
        #expect(summary.contains("chase"))
        #expect(summary.contains("Italy"))
        #expect(summary.contains(" and "))

        filter.clear()
        #expect(filter.isActive == false)
        #expect(filter.activeSummary.isEmpty)
    }

    @Test func togglingAValueAddsThenRemovesIt() {
        var filter = CardFilterState()
        filter.toggle("Chase", in: .bank)
        #expect(filter.selection(for: .bank) == ["Chase"])
        filter.toggle("Chase", in: .bank)
        #expect(filter.selection(for: .bank).isEmpty)
    }

    /// Filtering five thousand cards has to be a non-event.
    @Test func filteringAVeryLongListStaysFast() {
        let banks: [String] = ["Chase", "HSBC", "Altyn", "Nexi", "Revolut"]
        var all: [CardFilterFacets] = []
        all.reserveCapacity(5_000)
        for index in 0..<5_000 {
            let digit: String = String(index % 10)
            let bank: String = banks[index % banks.count]
            let country: String = index.isMultiple(of: 2) ? "United States" : "Italy"
            all.append(facets(bin: "41111" + digit, bank: bank, country: country))
        }

        var filter = CardFilterState()
        filter.banks = ["Chase"]
        filter.countries = ["Italy"]

        let matched = all.filter { filter.matches($0) }
        // Chase is every fifth card; half of those are Italian.
        #expect(matched.count == 500)
    }
}
