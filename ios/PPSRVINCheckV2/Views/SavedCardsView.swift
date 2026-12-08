import SwiftUI

struct SavedCardsView: View {
    let vm: AutomationViewModel
    @State private var showImportSheet: Bool = false
    @State private var showSpreadsheetImport: Bool = false
    @State private var sortOption: SortOption = .dateAdded
    @State private var sortAscending: Bool = false
    @State private var filterBrand: CardBrand? = nil
    @State private var filterStatus: CardStatus? = nil
    /// Narrows to cards the payment service is holding.
    ///
    /// A badge filter, not a status filter. "Tokenised" used to be one of the
    /// statuses on this row, which quietly asserted that being stored was a
    /// result on a par with passing PPSR. It gathers the same cards; it just no
    /// longer claims they passed anything.
    @State private var isFilteringStored: Bool = false
    @State private var filterType: String? = nil
    @State private var showTokeniseResults: Bool = false

    /// Search, BIN, bank and country — the same bar the Working Cards list uses, so
    /// the two screens cannot drift into behaving differently.
    @State private var filter = CardFilterState()
    @State private var showFilters: Bool = false
    @State private var selection = Set<String>()
    @State private var editMode: EditMode = .inactive
    @State private var showDeleteConfirmation: Bool = false
    @State private var showTestConfirmation: Bool = false

    /// What a selection is actually made of, so the launch confirmation can say.
    ///
    /// `runnable` is an ordered list rather than a set: it carries the ids in the
    /// order they appear on screen, which is the order the run will work through.
    nonisolated private struct SelectionSummary: Sendable {
        var runnable: [String] = []
        var untested: Int = 0
        var retests: Int = 0
        var expired: Int = 0
        var busy: Int = 0

        var count: Int { runnable.count }
    }

    nonisolated enum SortOption: String, CaseIterable, Identifiable, Sendable {
        case dateAdded = "Date Added"
        case lastTest = "Last Test"
        case successRate = "Success Rate"
        case totalTests = "Total Tests"
        case bin = "BIN Number"
        case brand = "Brand"
        case country = "Country"

        var id: String { rawValue }
    }

    /// Cards the screen could show, before the shared bar narrows them.
    ///
    /// Every card, dead ones included. Which of them actually appear is now the
    /// shared filter's decision — see `CardFilterState.includesDead` — rather
    /// than a split made here. Splitting first was the bug: a failed card was
    /// dropped before the search box ever saw it, so searching for its number
    /// returned nothing and read as a card that had gone missing.
    private var listableCards: [TestCard] { vm.cards }

    private var filteredCards: [TestCard] {
        // Asking for failed cards by status implies wanting to see them, so the
        // two controls cannot contradict each other into an empty list.
        var narrowing = filter
        if filterStatus == .dead { narrowing.includesDead = true }
        var result = narrowing.apply(to: listableCards)

        if let brand = filterBrand {
            result = result.filter { $0.brand == brand }
        }

        if let status = filterStatus {
            result = result.filter { $0.status == status }
        }

        if isFilteringStored {
            result = result.filter(\.isStoredWithPaymentService)
        }

        if let type = filterType, !type.isEmpty {
            result = result.filter { $0.binData?.type.lowercased() == type }
        }

        result.sort { a, b in
            let comparison: Bool
            switch sortOption {
            case .dateAdded:
                comparison = a.addedAt > b.addedAt
            case .lastTest:
                let aDate = a.lastTestedAt ?? .distantPast
                let bDate = b.lastTestedAt ?? .distantPast
                comparison = aDate > bDate
            case .successRate:
                comparison = a.successRate > b.successRate
            case .totalTests:
                comparison = a.totalTests > b.totalTests
            case .bin:
                comparison = a.binPrefix < b.binPrefix
            case .brand:
                comparison = a.brand.rawValue < b.brand.rawValue
            case .country:
                comparison = (a.binData?.country ?? "") < (b.binData?.country ?? "")
            }
            return sortAscending ? !comparison : comparison
        }

        return result
    }

    private var availableTypes: [String] {
        let types = Set(vm.cards.compactMap { $0.binData?.type.lowercased() }.filter { !$0.isEmpty })
        return types.sorted()
    }

    private var availableBrands: [CardBrand] {
        let brands = Set(vm.cards.map(\.brand))
        return brands.sorted { $0.rawValue < $1.rawValue }
    }

    /// Applies a filter handed over by the front page or a run result, once.
    private func adoptPendingFilter() {
        if let pending = vm.pendingCardFilter {
            filter = pending
            showFilters = false
            vm.pendingCardFilter = nil
        }
        if let status = vm.pendingStatusFilter {
            // A status asked for from elsewhere resets the bar and chips: a
            // stale search surviving it would make an empty list look broken.
            filter = CardFilterState()
            filterStatus = status
            filterBrand = nil
            filterType = nil
            isFilteringStored = false
            // Asked for from elsewhere, so the list has to be able to show them.
            filter.includesDead = status == .dead
            vm.pendingStatusFilter = nil
        }
    }

    var body: some View {
        // Filtered once per pass and handed down. The filter-and-sort used to run
        // again for every reader of `filteredCards` in the same body evaluation,
        // which is what makes this list crawl in the high hundreds of cards.
        let cards = filteredCards
        // Only walked while selecting, so the common case pays nothing for it.
        let summary = editMode.isEditing ? summarise(cards) : SelectionSummary()

        VStack(spacing: 0) {
            sortFilterBar(visibleCount: cards.count)
            CardFilterBar(
                filter: $filter,
                cards: listableCards,
                visibleCount: cards.count,
                // The system search bar is already on this screen, so the shared one
                // feeds the same text in rather than offering a second box.
                showsSearchField: false,
                // The one list that holds every card, so the one that has to be
                // able to say whether the failed ones are among them.
                showsDeadToggle: true
            )
            if showFilters {
                filterSection
            }
            cardsList(cards)
        }
        // Lets the iPad split view step through exactly what is on screen — after
        // the filters and the sort, in the order they left the rows in.
        .publishesCardOrder(cards.map(\.id))
        .overlay(alignment: .topLeading) {
            #if DEBUG && targetEnvironment(simulator)
            ScreenshotMode.targetMarker("saved-cards")
            #endif
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(editMode.isEditing ? "\(selection.count) Selected" : "Saved Cards")
        .searchable(text: $filter.search, prompt: "Search cards, BIN, bank, country...")
        // The filter survives drilling into a card and coming back — wiping it
        // on every disappear made a round trip through a card detail dump the
        // narrowed list. It is visible in the bar, so nothing is left hidden.
        // A BIN or bank tapped on the front page arrives here. Taken rather than
        // read, so coming back to this tab later does not silently re-narrow a list
        // the user has since cleared.
        .onAppear { adoptPendingFilter() }
        .onChange(of: vm.pendingCardFilter) { _, _ in adoptPendingFilter() }
        .onChange(of: vm.pendingStatusFilter) { _, _ in adoptPendingFilter() }
        .environment(\.editMode, $editMode)
        .safeAreaInset(edge: .bottom) {
            if editMode.isEditing && !selection.isEmpty {
                bulkActionBar(summary)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(editMode.isEditing ? "Done" : "Select") {
                    withAnimation(.snappy) {
                        editMode = editMode.isEditing ? .inactive : .active
                        if !editMode.isEditing { selection.removeAll() }
                    }
                }
                .fontWeight(editMode.isEditing ? .semibold : .regular)
            }

            if !editMode.isEditing {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showSpreadsheetImport = true
                        } label: {
                            Label("Import Spreadsheet", systemImage: "tablecells")
                        }
                        Button {
                            showImportSheet = true
                        } label: {
                            Label("Paste Cards", systemImage: "text.alignleft")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.snappy) { showFilters.toggle() }
                    } label: {
                        Image(systemName: showFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $showImportSheet) {
            PasteCardsSheet(vm: vm, isPresented: $showImportSheet)
        }
        .sheet(isPresented: $showSpreadsheetImport) {
            SpreadsheetImportView(vm: vm, isPresented: $showSpreadsheetImport)
        }
        .sheet(isPresented: $showTokeniseResults) {
            NavigationStack {
                TokeniseResultsView(vm: vm)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { showTokeniseResults = false }
                        }
                    }
            }
            .tint(.teal)
            .preferredColorScheme(vm.appearanceMode.colorScheme)
        }
        .confirmationDialog(
            "Delete \(selection.count) card\(selection.count == 1 ? "" : "s")?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete \(selection.count)", role: .destructive) {
                vm.deleteCards(ids: selection)
                selection.removeAll()
                editMode = .inactive
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removed cards are recoverable from Settings → Removed Cards. Test history stays with each card.")
        }
        // Every check costs a paid search, so a mis-tapped selection of three hundred
        // cards asks first rather than spending the money and telling you afterwards.
        .confirmationDialog(
            summary.count == 1 ? "Test 1 card?" : "Test \(summary.count) cards?",
            isPresented: $showTestConfirmation,
            titleVisibility: .visible
        ) {
            Button("Launch \(summary.count)") {
                vm.testCards(ids: summary.runnable)
                selection.removeAll()
                editMode = .inactive
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmationMessage(summary))
        }
    }

    // MARK: - Selection

    private func summarise(_ cards: [TestCard]) -> SelectionSummary {
        var summary = SelectionSummary()
        for card in cards where selection.contains(card.id) {
            // A card mid-check would otherwise be started again, paying twice for one
            // card and leaving two rows arguing over its result.
            if card.status == .testing {
                summary.busy += 1
                continue
            }
            summary.runnable.append(card.id)
            if card.status == .untested {
                summary.untested += 1
            } else {
                summary.retests += 1
            }
            if card.isExpired {
                summary.expired += 1
            }
        }
        return summary
    }

    private func confirmationMessage(_ summary: SelectionSummary) -> String {
        var parts: [String] = []
        if summary.untested > 0 {
            parts.append("\(summary.untested) never tested")
        }
        if summary.retests > 0 {
            parts.append("\(summary.retests) tested before, which will run again")
        }
        if summary.expired > 0 {
            parts.append("\(summary.expired) already expired")
        }
        if summary.busy > 0 {
            parts.append("\(summary.busy) mid-check, which will be skipped")
        }
        let breakdown = parts.isEmpty ? "" : "\n\n" + parts.joined(separator: "\n")
        return "Each card uses one paid search.\(breakdown)"
    }

    private func launchTitle(_ summary: SelectionSummary) -> String {
        if vm.isRunning { return "A run is already going" }
        if summary.count == 0 { return "Nothing left to launch" }
        return "Launch test on \(summary.count)"
    }

    // MARK: - Bulk actions

    private func bulkActionBar(_ summary: SelectionSummary) -> some View {
        let canLaunch = !vm.isRunning && summary.count > 0

        return VStack(spacing: 8) {
            Button {
                showTestConfirmation = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: vm.isRunning ? "hourglass" : "play.fill")
                        .font(.subheadline.weight(.bold))
                    Text(launchTitle(summary))
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    canLaunch ? AnyShapeStyle(Color.teal.gradient) : AnyShapeStyle(Color(.tertiarySystemFill)),
                    in: .rect(cornerRadius: 12)
                )
                .foregroundStyle(canLaunch ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.secondary))
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(!canLaunch)
            .sensoryFeedback(.impact(weight: .heavy), trigger: vm.isRunning)

            secondaryActions
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var secondaryActions: some View {
        HStack(spacing: 10) {
            Button {
                vm.requeueCards(ids: selection)
                selection.removeAll()
                editMode = .inactive
            } label: {
                Label("Requeue", systemImage: "arrow.uturn.backward")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.teal.opacity(0.15))
                    .foregroundStyle(.teal)
                    .clipShape(.rect(cornerRadius: 12))
            }
            .buttonStyle(PressableButtonStyle())

            Button {
                showDeleteConfirmation = true
            } label: {
                Label("Delete", systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.red.opacity(0.15))
                    .foregroundStyle(.red)
                    .clipShape(.rect(cornerRadius: 12))
            }
            .buttonStyle(PressableButtonStyle())
        }
    }

    private func sortFilterBar(visibleCount: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(SortOption.allCases) { option in
                        Button {
                            withAnimation(.snappy) {
                                if sortOption == option {
                                    sortAscending.toggle()
                                } else {
                                    sortOption = option
                                    sortAscending = false
                                }
                            }
                        } label: {
                            HStack {
                                Text(option.rawValue)
                                if sortOption == option {
                                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.caption2)
                        Text(sortOption.rawValue)
                            .font(.subheadline.weight(.medium))
                        Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.teal.opacity(0.15))
                    .foregroundStyle(.teal)
                    .clipShape(Capsule())
                }

                Text("\(visibleCount) cards")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(Capsule())

                if !vm.orderedQueue.isEmpty {
                    Button {
                        vm.showQueue = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "list.number")
                                .font(.caption2)
                            Text("Waiting \(vm.orderedQueue.count)")
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.teal.opacity(0.15))
                        .foregroundStyle(.teal)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the queue")
                }

                if !vm.tokenisationRecords.isEmpty {
                    Button {
                        showTokeniseResults = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "creditcard.viewfinder")
                                .font(.caption2)
                            Text("Tokenised \(vm.tokenisationRecords.count)")
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.mint.opacity(0.15))
                        .foregroundStyle(.mint)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the tokenise results")
                }

                if filterBrand != nil || filterStatus != nil || filterType != nil || isFilteringStored {
                    Button {
                        withAnimation(.snappy) {
                            filterBrand = nil
                            filterStatus = nil
                            filterType = nil
                            isFilteringStored = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark")
                                .font(.caption2)
                            Text("Clear")
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.red.opacity(0.12))
                        .foregroundStyle(.red)
                        .clipShape(Capsule())
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
        }
    }

    private var filterSection: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Text("Brand")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .leading)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        FilterChipSmall(title: "All", isSelected: filterBrand == nil) {
                            withAnimation(.snappy) { filterBrand = nil }
                        }
                        ForEach(availableBrands, id: \.self) { brand in
                            FilterChipSmall(title: brand.rawValue, isSelected: filterBrand == brand) {
                                withAnimation(.snappy) { filterBrand = brand }
                            }
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                Text("Status")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .leading)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        FilterChipSmall(title: "All", isSelected: filterStatus == nil && !isFilteringStored) {
                            withAnimation(.snappy) {
                                filterStatus = nil
                                isFilteringStored = false
                            }
                        }
                        FilterChipSmall(title: "Working", isSelected: filterStatus == .working) {
                            withAnimation(.snappy) { filterStatus = .working }
                        }
                        FilterChipSmall(title: "Untested", isSelected: filterStatus == .untested) {
                            withAnimation(.snappy) { filterStatus = .untested }
                        }
                        FilterChipSmall(title: "Failed", isSelected: filterStatus == .dead) {
                            withAnimation(.snappy) {
                                filterStatus = .dead
                                filter.includesDead = true
                            }
                        }
                        // Separated by a divider because it is a different kind
                        // of question: the four above are the card's result,
                        // this one is a badge it happens to carry.
                        Divider().frame(height: 18)
                        FilterChipSmall(title: "Stored", isSelected: isFilteringStored) {
                            withAnimation(.snappy) { isFilteringStored.toggle() }
                        }
                    }
                }
            }

            // Country moved to the shared filter bar above, where it counts the
            // values present and can hold several at once.
            // Worth filtering by now that the lookup actually returns a type for
            // most ranges rather than leaving it blank.
            if !availableTypes.isEmpty {
                HStack(spacing: 8) {
                    Text("Type")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .leading)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            FilterChipSmall(title: "All", isSelected: filterType == nil) {
                                withAnimation(.snappy) { filterType = nil }
                            }
                            ForEach(availableTypes, id: \.self) { type in
                                FilterChipSmall(title: type.capitalized, isSelected: filterType == type) {
                                    withAnimation(.snappy) { filterType = type }
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 10)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func cardsList(_ cards: [TestCard]) -> some View {
        Group {
            if cards.isEmpty {
                ContentUnavailableView {
                    Label("No Cards", systemImage: "creditcard.trianglebadge.exclamationmark")
                } description: {
                    if vm.cards.isEmpty {
                        Text("Import cards to get started.\nSupports many formats automatically.")
                    } else if filter.isActive {
                        Text("Hidden by \(filter.activeSummary).")
                    } else {
                        Text("No cards match your filters.")
                    }
                } actions: {
                    if vm.cards.isEmpty {
                        Button("Import Cards") {
                            showImportSheet = true
                        }
                    }
                }
            } else {
                List(selection: $selection) {
                    ForEach(cards) { card in
                        row(for: card)
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
    }

    /// One row of the saved list.
    ///
    /// The link wraps the whole row and the row claims its own hit area, so a tap
    /// anywhere on it opens the card. Identity is pinned to the card id rather than
    /// left to the branch, because the row used to change shape when Select mode
    /// flipped — which, combined with rows that each fired their own BIN lookup and
    /// rebuilt the list mid-press, is why taps here landed on nothing.
    @ViewBuilder
    private func row(for card: TestCard) -> some View {
        let content = SavedCardRow(vm: vm, card: card)
            .contentShape(.rect)

        Group {
            if editMode.isEditing {
                content
            } else {
                NavigationLink(value: CardRoute(card.id)) {
                    content
                }
            }
        }
        .id(card.id)
        .pointerHighlight(.highlight)
        // Test moved to the leading edge to match every other list, which also
        // leaves Delete alone on its own side: the two used to sit a thumb-width
        // apart on the same swipe.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                vm.deleteCard(card)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .cardTestSwipe(vm: vm) { vm.testSingleCard(card) }
        .contextMenu {
            BINCompatibilityMenu(vm: vm, card: card)
        }
        .listRowBackground(CardPrestigeRowBackground(prestige: card.prestige, cardID: card.id))
    }

}

struct SavedCardRow: View {
    let vm: AutomationViewModel
    let card: TestCard

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                brandBadge

                VStack(alignment: .leading, spacing: 2) {
                    Text(card.brand.rawValue)
                        .font(.subheadline.bold())
                        .foregroundStyle(card.prestigeInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    Text(card.displayNumber)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(card.prestige == .none ? Color.secondary : CardPrestigePalette.lettering.opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Spacer(minLength: 6)

                // The three quiet buttons every card carries, on every screen.
                CardActionButtons(vm: vm, card: card)
            }

            // Gives a long imported list something human to scan by.
            if let subtitle = card.billing?.listSubtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            FlowLayout(spacing: 6, lineSpacing: 4) {
                statusDot

                if card.status == .testing {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.teal)
                }

                if card.isFailConfirmed {
                    FailConfirmedBadge()
                }

                Text(card.formattedExpiry)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if card.needsRetest {
                    RetestBadge()
                }

                if let binData = card.binData, binData.isLoaded {
                    if !binData.country.isEmpty {
                        Text(binData.flag.isEmpty ? binData.country : "\(binData.flag) \(binData.country)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(Capsule())
                    }
                    if !binData.type.isEmpty {
                        Text(binData.category.isEmpty
                             ? binData.type.capitalized
                             : "\(binData.type.capitalized) · \(binData.category.capitalized)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(Capsule())
                    }
                }
            }

            // Quiet capsules under the row's own details, never up beside
            // the status dot: a badge level with a result gets read as one.
            CardOutcomeBadgeRow(card: card, vm: vm)

            FlowLayout(spacing: 8, lineSpacing: 4) {
                Text("BIN \(card.binPrefix)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if !card.combinedTallyText.isEmpty {
                    Text(card.combinedTallyText)
                        .font(.caption2.bold())
                        .foregroundStyle(card.combinedSuccessCount > 0 ? .green : .red)
                        .lineLimit(1)
                }

                BINIncompatibilityBadge(bin: card.binPrefix)

                // Surfaces attempts that cost a search but produced no answer.
                if card.requeueCount > 0 {
                    Label("\(card.requeueCount)", systemImage: "arrow.uturn.backward")
                        .font(.caption2.bold())
                        .foregroundStyle(card.isStuckInRequeueLoop ? .red : .orange)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if let last = card.lastTestedAt {
                    Text(CardAge.text(since: last))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.vertical, 4)
        // Cache only. A row that started its own network lookup mutated the card
        // when the answer landed, which rebuilt the list and took any open card
        // page — and any half-typed edit — down with it.
        .task {
            await card.adoptCachedBINData()
        }
    }

    private var brandBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(card.brand.color.opacity(0.12))
                .frame(width: 36, height: 36)
            Image(systemName: card.brand.iconName)
                .font(.subheadline.bold())
                .foregroundStyle(card.brand.color)
        }
    }

    private var statusDot: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(card.status.color)
                .frame(width: 6, height: 6)
            Text(card.status.rawValue)
                .font(.system(.caption2, design: .monospaced, weight: .semibold))
                .foregroundStyle(card.status.color)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct FilterChipSmall: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isSelected ? Color.teal : Color(.tertiarySystemFill))
                .foregroundStyle(isSelected ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
