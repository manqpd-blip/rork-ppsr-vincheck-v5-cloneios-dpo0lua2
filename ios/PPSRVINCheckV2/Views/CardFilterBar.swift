import SwiftUI

/// The search-and-filter bar shared by the Cards and Working Cards screens.
///
/// One component rather than two implementations, so the two screens cannot drift
/// into behaving differently. The only difference between them is the search field:
/// the Cards screen already carries the system search bar, so it hides the one here
/// and feeds the same text in.
struct CardFilterBar: View {
    @Binding var filter: CardFilterState
    /// Every card the screen could show, before filtering.
    let cards: [TestCard]
    /// How many are left after filtering, for the count line.
    let visibleCount: Int
    /// Hidden on screens that already have a system search field.
    var showsSearchField: Bool = true
    /// Offers the failed-cards toggle. Off by default, because a list that can
    /// never contain a dead card — the working list — would be offering a
    /// switch that does nothing.
    var showsDeadToggle: Bool = false
    /// Optional compact export control seated on the same row as search and the
    /// round filter button, so the Working Cards toolbar stays two rows tall.
    var exportCount: Int? = nil
    var isExportOpen: Bool = false
    var onExport: (() -> Void)? = nil

    @State private var openFacet: CardFilterFacet?

    /// The facet chips live behind the round filter button until it is asked
    /// for, so the search field and the button are all the list costs by
    /// default. A filter that is open is also the only way to notice one left
    /// narrowed, so the count line stays out while it is.
    @State private var showsFacets: Bool = false

    var body: some View {
        VStack(spacing: 6) {
            if showsSearchField {
                HStack(spacing: 8) {
                    searchField
                    filterButton
                    if let exportCount, let onExport {
                        compactExportButton(count: exportCount, action: onExport)
                    }
                }
                if showsFacets {
                    facetRow
                    countLine
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else if filter.isActive {
                    countLine
                        .transition(.opacity)
                }
            } else {
                HStack(spacing: 8) {
                    countLine
                    filterButton
                }
                if showsFacets {
                    facetRow
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(.snappy, value: showsFacets)
        .animation(.snappy, value: filter.isActive)
        .padding(.horizontal, 12)
        .padding(.top, 5)
        .padding(.bottom, 6)
        .background(Color(.secondarySystemGroupedBackground))
        .sheet(item: $openFacet) { facet in
            CardFilterValueSheet(facet: facet, filter: $filter, values: values(for: facet))
        }
    }

    // MARK: - Search

    /// Half a row: the field flexes, and the round filter button sits beside it.
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("Search number, BIN, bank, country…", text: $filter.search)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !filter.search.isEmpty {
                Button {
                    filter.search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 10))
    }

    /// The round filter button. Ringed when filters are active, so a narrowed
    /// list is never silent about why.
    private var filterButton: some View {
        Button {
            withAnimation(.snappy) { showsFacets.toggle() }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(filter.isActive || showsFacets ? Color.white : Color.secondary)
                .frame(width: 32, height: 32)
                .background(
                    filter.isActive || showsFacets
                        ? AnyShapeStyle(Color.teal.gradient)
                        : AnyShapeStyle(Color(.tertiarySystemFill)),
                    in: Circle()
                )
                .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(showsFacets ? "Hide filters" : "Show filters")
        .accessibilityAddTraits(showsFacets ? [.isSelected] : [])
    }

    private func compactExportButton(count: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .offset(y: -0.5)
                Text("Export · \(count)")
                    .font(.system(.caption, design: .rounded, weight: .bold))
                    .lineLimit(1)
                    .contentTransition(.numericText())
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(isExportOpen ? 180 : 0))
            }
            .foregroundStyle(.green)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.green.opacity(0.12), in: Capsule())
            .overlay(
                Capsule().strokeBorder(Color.green.opacity(0.28), lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel("Export \(count) working cards")
    }

    // MARK: - Facets

    private var facetRow: some View {
        HStack(spacing: 8) {
            ForEach(CardFilterFacet.allCases) { facet in
                facetChip(facet)
            }
        }
    }

    private func facetChip(_ facet: CardFilterFacet) -> some View {
        let chosen = filter.selection(for: facet)
        let isOn = !chosen.isEmpty
        // Resolved before the view builder rather than inside a modifier: a ternary
        // between two erased shape styles is one of the slower things to type-check
        // in a SwiftUI body, and this one is inside a loop of three.
        let fill: AnyShapeStyle = Self.chipFill(isOn: isOn)
        let tint: Color = isOn ? .white : .primary

        return Button {
            openFacet = facet
        } label: {
            HStack(spacing: 5) {
                Image(systemName: facet.icon)
                    .font(.system(size: 11, weight: .bold))
                Text(chipTitle(facet, chosen: chosen))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .opacity(0.6)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(fill, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(PressableButtonStyle())
    }

    private static func chipFill(isOn: Bool) -> AnyShapeStyle {
        if isOn {
            return AnyShapeStyle(Color.teal.gradient)
        }
        return AnyShapeStyle(Color(.tertiarySystemFill))
    }

    /// The chip reads as its own value when one is chosen, so the bar says what it
    /// is doing without having to be opened.
    private func chipTitle(_ facet: CardFilterFacet, chosen: Set<String>) -> String {
        if chosen.isEmpty { return facet.title }
        if chosen.count == 1, let only = chosen.first { return only }
        return "\(facet.title) · \(chosen.count)"
    }

    // MARK: - Count

    private var countLine: some View {
        HStack(spacing: 6) {
            Text(countTitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
            Spacer(minLength: 0)
            if showsDeadToggle {
                deadToggle
            }
            if filter.isActive {
                Button {
                    withAnimation(.snappy) { filter.clear() }
                } label: {
                    Label("Clear", systemImage: "xmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.teal)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
    }

    private var countTitle: String {
        let total = cards.count
        guard filter.isActive else {
            return "\(total) card\(total == 1 ? "" : "s")"
        }
        return "Showing \(visibleCount) of \(total)"
    }

    /// Puts failed cards back in the list — and, just as importantly, back
    /// within reach of the search box beside it.
    ///
    /// A switch rather than a status chip: this is not another way to narrow
    /// the list, it is whether a whole category of card is on the screen at
    /// all, and the two read very differently when the list comes back empty.
    private var deadToggle: some View {
        Button {
            withAnimation(.snappy) { filter.includesDead.toggle() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: filter.includesDead ? "eye.fill" : "eye.slash")
                    .font(.system(size: 10, weight: .bold))
                Text("Failed")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                filter.includesDead ? Color.red.opacity(0.16) : Color(.tertiarySystemFill),
                in: Capsule()
            )
            .foregroundStyle(filter.includesDead ? Color.red : Color.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(filter.includesDead ? "Hide failed cards" : "Show failed cards")
        .accessibilityAddTraits(filter.includesDead ? [.isSelected] : [])
    }

    /// Counted only when a picker opens, so a five-thousand-card list does not
    /// recount three facets on every redraw.
    private func values(for facet: CardFilterFacet) -> [CardFilterValue] {
        CardFilterState.values(for: facet, in: CardFilterState.facets(of: cards))
    }
}

/// The value picker for one filter: what is actually present, and how many of each.
struct CardFilterValueSheet: View {
    let facet: CardFilterFacet
    @Binding var filter: CardFilterState
    let values: [CardFilterValue]

    @Environment(\.dismiss) private var dismiss
    @State private var search: String = ""

    /// A search box appears once the list is long enough to be worth searching.
    private var showsSearch: Bool { values.count > 8 }

    private var shown: [CardFilterValue] {
        guard !search.isEmpty else { return values }
        return values.filter { $0.value.localizedStandardContains(search) }
    }

    var body: some View {
        NavigationStack {
            List {
                if values.isEmpty {
                    Section {
                        Text(facet.emptyMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        ForEach(shown) { entry in
                            row(entry)
                        }
                    } header: {
                        Text(headerTitle)
                    } footer: {
                        Text("Choose several to see cards matching any of them.")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(facet.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") {
                        filter.clear(facet)
                    }
                    .disabled(filter.selection(for: facet).isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .modifier(OptionalSearchable(isEnabled: showsSearch, text: $search, facet: facet))
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ entry: CardFilterValue) -> some View {
        let isOn = filter.selection(for: facet).contains(entry.value)
        let mark: String = isOn ? "checkmark.circle.fill" : "circle"
        let markTint: Color = isOn ? .teal : .secondary
        // BINs are digits and want to line up; names read better in the body font.
        let valueFont: Font = facet == .bin ? .system(.body, design: .monospaced) : .body

        return Button {
            withAnimation(.snappy) { filter.toggle(entry.value, in: facet) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: mark)
                    .foregroundStyle(markTint)
                Text(entry.value)
                    .font(valueFont)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("\(entry.count)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var headerTitle: String {
        let chosen = filter.selection(for: facet).count
        guard chosen > 0 else { return "\(values.count) values" }
        return "\(values.count) values · \(chosen) chosen"
    }
}

/// Adds the search field only when the list is long enough to need it.
///
/// A modifier rather than an `if` around the whole list, so turning search on cannot
/// rebuild the list and lose the scroll position.
private struct OptionalSearchable: ViewModifier {
    let isEnabled: Bool
    @Binding var text: String
    let facet: CardFilterFacet

    func body(content: Content) -> some View {
        if isEnabled {
            content.searchable(text: $text, prompt: "Search \(facet.title.lowercased())")
        } else {
            content
        }
    }
}

/// What a screen shows when the filters have hidden everything.
///
/// Says which filters are responsible: a blank list with no explanation reads as
/// lost cards, which is a far worse feeling than a filter being too narrow.
struct CardFilterEmptyState: View {
    @Binding var filter: CardFilterState

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tertiary)
            Text("No cards match")
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button {
                withAnimation(.snappy) { filter.clear() }
            } label: {
                Label("Clear filters", systemImage: "xmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color.teal.opacity(0.16), in: Capsule())
                    .foregroundStyle(.teal)
            }
            .buttonStyle(PressableButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private var message: String {
        let summary = filter.activeSummary
        guard !summary.isEmpty else { return "Nothing to show here yet." }
        return "Hidden by \(summary)."
    }
}
