import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct WorkingCardsView: View {
    let vm: AutomationViewModel

    @State private var showExportMenu: Bool = false
    @State private var showCopiedToast: Bool = false
    @State private var showTxtExporter: Bool = false
    @State private var showCSVExporter: Bool = false
    @State private var txtDocument: CardExportDocument?
    @State private var csvDocument: CardCSVDocument?
    /// The toast's own timer, so it dies with the screen instead of waking up a
    /// second and a half later to animate a view that has gone.
    @State private var toastTask: Task<Void, Never>?

    @State private var selection = Set<String>()
    @State private var editMode: EditMode = .inactive
    @State private var showDeleteConfirmation: Bool = false
    @State private var pendingSingleDelete: TestCard?

    /// Which of the two builders is open, if either.
    @State private var exportBuilder: CardExportMode?

    /// Narrowing of the review list. Deliberately view state rather than stored:
    /// a filter you cannot see is a bug report waiting to happen.
    @State private var filter = CardFilterState()

    /// Where the export bar ends, so the menu hangs off the button that opened it
    /// rather than off a hardcoded distance from the top of the screen.
    @State private var exportBarBottom: CGFloat = 0

    /// The coordinate space the export bar and its menu are both measured in.
    private static let rootSpace = "workingCardsRoot"

    /// Which of the two segments this tab is showing: the merged card list, or
    /// the Needs PayWay Verify list.
    @State private var segment: WorkingSegment

    /// The card opened from the merged list's chevron. A sheet rather than a
    /// push, for the same reason the one-tap list opens its cards in one: this
    /// stack routes card ids of its own, and the two destinations compete.
    @State private var openedCard: OpenedCardID?

    init(vm: AutomationViewModel) {
        self.vm = vm
        var initialSegment: WorkingSegment = .cards
        #if DEBUG && targetEnvironment(simulator)
        if let seg = ScreenshotMode.initialWorkingSegment {
            initialSegment = seg
        }
        #endif
        _segment = State(initialValue: initialSegment)
    }

    var body: some View {
        // Filtered once per pass and handed down, rather than recomputed by every
        // reader in the same body evaluation.
        let filtered = filter.apply(to: vm.workingCards)
        let mergedVisible = vm.oneTapList.lines(from: filtered)

        VStack(spacing: 0) {
            if vm.workingCards.isEmpty && vm.needsPayWayVerifyCards.isEmpty {
                ContentUnavailableView(
                    "No Working Cards",
                    systemImage: "checkmark.shield",
                    description: Text("Cards that pass PPSR or BoatFacts checks will appear here.")
                )
            } else {
                compactHeaderBar
                if segment == .verify {
                    NeedsPayWayVerifyView(vm: vm)
                } else {
                    if vm.isWayRun || vm.isBoatFactsRun {
                        RunModeBar(vm: vm, isCompact: true, showsModePicker: false)
                    }
                    CardFilterBar(
                        filter: $filter,
                        cards: vm.workingCards,
                        visibleCount: mergedVisible.count,
                        exportCount: vm.workingCards.count,
                        isExportOpen: showExportMenu,
                        onExport: {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                                showExportMenu.toggle()
                            }
                        }
                    )
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named(Self.rootSpace)).maxY
                    } action: { bottom in
                        exportBarBottom = bottom
                    }
                    mergedList(visible: mergedVisible)
                }
            }
        }
        .coordinateSpace(.named(Self.rootSpace))
        .overlay(alignment: .topLeading) {
            #if DEBUG && targetEnvironment(simulator)
            ScreenshotMode.targetMarker("working-cards")
            ScreenshotMode.targetMarker("verify-cards")
            #endif
        }
        // Lets the iPad split view step through exactly what is on screen — after
        // the filter and the search, in the order they left the rows in.
        .publishesCardOrder(segment == .verify ? vm.needsPayWayVerifyCards.map(\.id) : mergedVisible.map(\.id))
        .background(Color(.systemGroupedBackground))
        .onChange(of: vm.pendingFocusCardID) { _, id in
            guard id != nil, segment == .verify else { return }
            withAnimation(.snappy) { segment = .cards }
        }
        .onChange(of: vm.pendingWorkingSegment) { _, pending in
            adoptPendingWorkingSegment(pending)
        }
        // The return can land on a tab that was not alive when the card was
        // chosen, so the change above never fired. Picked up on arrival instead;
        // the merged list's own appearance then does the scroll.
        .onAppear {
            adoptPendingWorkingSegment(vm.pendingWorkingSegment)
            guard vm.pendingFocusCardID != nil, segment == .verify else { return }
            segment = .cards
        }
        .navigationTitle(editMode.isEditing ? "\(selection.count) Selected" : "Working Cards")
        .environment(\.editMode, $editMode)
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom) {
            if editMode.isEditing && !selection.isEmpty {
                bulkActionBar
            }
        }
        .overlay {
            if showExportMenu {
                exportMenuOverlay
            }
        }
        .overlay(alignment: .bottom) {
            if showCopiedToast {
                Text("Copied to clipboard")
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(.green.gradient, in: Capsule())
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, 20)
            }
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
        // A working card is one that passed — deleting it throws away a paid
        // result and a line the user can copy, so it always asks first.
        .alert(
            "Delete this card?",
            isPresented: Binding(
                get: { pendingSingleDelete != nil },
                set: { if !$0 { pendingSingleDelete = nil } }
            ),
            presenting: pendingSingleDelete
        ) { card in
            Button("Delete", role: .destructive) {
                vm.deleteCard(card)
            }
            Button("Cancel", role: .cancel) {}
        } message: { card in
            Text("\(card.brand.rawValue) \(card.displayNumber) moves to Removed and can be restored. Test history stays with it.")
        }
        .fileExporter(
            isPresented: $showTxtExporter,
            document: txtDocument,
            contentType: .plainText,
            defaultFilename: "working_cards_\(CardExportDocument.fileStamp()).txt"
        ) { result in
            report(result, kind: "text")
        }
        .fileExporter(
            isPresented: $showCSVExporter,
            document: csvDocument,
            contentType: .commaSeparatedText,
            defaultFilename: "working_cards_\(CardExportDocument.fileStamp()).csv"
        ) { result in
            report(result, kind: "CSV")
        }
        .sheet(item: $exportBuilder) { mode in
            CardExportBuilderView(mode: mode, vm: vm)
        }
        // The chevron's card, opened over the list rather than pushed onto the
        // stack: the stack routes card ids of its own and the two compete.
        .sheet(item: $openedCard) { opened in
            if let card = vm.cards.first(where: { $0.id == opened.id }) {
                NavigationStack {
                    CardDetailView(card: card, vm: vm)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { openedCard = nil }
                            }
                        }
                }
            }
        }
        // The filter survives drilling into a card and coming back; it is
        // visible in the bar, so nothing lingers invisibly.
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        // Only the merged card list carries selection and sort order.
        if !vm.workingCards.isEmpty, segment == .cards {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("Sort", selection: Binding(
                        get: { vm.oneTapList.sort },
                        set: { vm.oneTapList.sort = $0 }
                    )) {
                        ForEach(OneTapSort.allCases) { sort in
                            Label(sort.label, systemImage: sort.icon).tag(sort)
                        }
                    }
                } label: {
                    Label(vm.oneTapList.sort.label, systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.semibold))
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(editMode.isEditing ? "Done" : "Select") {
                    withAnimation(.snappy) {
                        editMode = editMode.isEditing ? .inactive : .active
                        if !editMode.isEditing { selection.removeAll() }
                    }
                }
                .fontWeight(editMode.isEditing ? .semibold : .regular)
            }
        }
    }

    /// The top row: the Cards/Verify segment toggle on the left and the
    /// PPSR/Tokenise/PayWay mode picker on the right, both at half height so
    /// two controls share one row instead of stacking two full-width bars.
    private var compactHeaderBar: some View {
        Group {
            if segment == .cards {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        segmentPicker
                        runModePicker
                    }
                    VStack(spacing: 5) {
                        segmentPicker
                        runModePicker
                    }
                }
            } else {
                segmentPicker
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 5)
        .padding(.bottom, 4)
        .background(Color(.secondarySystemGroupedBackground))
        .sensoryFeedback(.selection, trigger: segment)
        .sensoryFeedback(.selection, trigger: vm.cardRunMode)
    }

    private var segmentPicker: some View {
        Picker("List", selection: $segment) {
            Text("Cards · \(vm.workingCards.count)").tag(WorkingSegment.cards)
            Text("Verify · \(vm.needsPayWayVerifyCards.count)").tag(WorkingSegment.verify)
        }
        .pickerStyle(.segmented)
        .controlSize(.mini)
    }

    private var runModePicker: some View {
        Picker("Card action", selection: Binding(
            get: { vm.cardRunMode },
            set: { vm.setCardRunMode($0) }
        )) {
            ForEach(CardRunMode.barCases(for: vm)) { mode in
                Text(mode.label).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.mini)
    }

    // MARK: - Export

    /// The five-option popup, floated over the list rather than presented as a sheet.
    ///
    /// Hung off the measured bottom of the filter/export bar instead of a fixed
    /// distance from the top, so it stays attached to its button as the bar's
    /// height changes.
    private var exportMenuOverlay: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture { dismissExportMenu() }

            VStack(spacing: 8) {
                exportOption("- COPY -", icon: "doc.on.doc.fill", isPrimary: true) {
                    copyAllCards()
                }
                exportOption("export csv", icon: "tablecells.fill", isPrimary: false) {
                    csvDocument = CardCSVDocument(text: vm.exportWorkingCardsCSV())
                    showCSVExporter = true
                }
                exportOption("Export txt", icon: "doc.plaintext.fill", isPrimary: false) {
                    txtDocument = CardExportDocument(text: vm.exportWorkingCards())
                    showTxtExporter = true
                }
                exportOption(CardExportMode.custom.menuTitle, icon: CardExportMode.custom.icon, isPrimary: false) {
                    exportBuilder = .custom
                }
                exportOption(CardExportMode.stacked.menuTitle, icon: CardExportMode.stacked.icon, isPrimary: false) {
                    exportBuilder = .stacked
                }
            }
            .padding(10)
            .background(.regularMaterial, in: .rect(cornerRadius: 20))
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color.primary.opacity(0.08))
            )
            .shadow(color: .black.opacity(0.28), radius: 22, y: 10)
            .frame(maxWidth: 300)
            .padding(.horizontal, 24)
            .offset(y: max(0, exportBarBottom) + 6)
            .transition(.scale(scale: 0.88, anchor: .top).combined(with: .opacity))
        }
        .zIndex(1)
    }

    private func exportOption(
        _ title: String,
        icon: String,
        isPrimary: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            dismissExportMenu()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .frame(width: 28)
                Text(title)
                    .font(isPrimary
                          ? .system(.headline, design: .monospaced, weight: .heavy)
                          : .system(.headline, design: .rounded, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isPrimary ? Color.green : Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(
                isPrimary ? Color.green.opacity(0.14) : Color.primary.opacity(0.05),
                in: .rect(cornerRadius: 13)
            )
            .contentShape(.rect)
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func dismissExportMenu() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            showExportMenu = false
        }
    }

    private func report(_ result: Result<URL, Error>, kind: String) {
        switch result {
        case .success:
            vm.log("Exported \(vm.workingCards.count) working cards as \(kind)", level: .success)
        case .failure(let error):
            vm.log("\(kind) export failed: \(error.localizedDescription)", level: .error)
        }
    }

    // MARK: - List

    /// The merged list: the one-tap list's order and instant copy, the review
    /// row's card look, a chevron that opens the card, and the retest swipe on
    /// every card. The two lists it replaces could never disagree again,
    /// because there is only one.
    @ViewBuilder
    private func mergedList(visible: [CardLine]) -> some View {
        if vm.workingCards.isEmpty {
            ContentUnavailableView(
                "No Working Cards",
                systemImage: "checkmark.shield",
                description: Text("Cards that pass PPSR or BoatFacts checks will appear here. Check the Verify segment for cards waiting on PayWay.")
            )
        } else if visible.isEmpty {
            CardFilterEmptyState(filter: $filter)
        } else {
            ScrollViewReader { proxy in
                List(selection: $selection) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { pair in
                        mergedRow(line: pair.element)
                    }
                    .onMove { offsets, destination in
                        vm.oneTapList.move(from: offsets, to: destination, in: visible)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollDismissesKeyboard(.interactively)
                .onAppear {
                    guard let id = vm.pendingFocusCardID else { return }
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                    vm.pendingFocusCardID = nil
                }
                .onChange(of: vm.pendingFocusCardID) { _, id in
                    guard let id else { return }
                    withAnimation {
                        proxy.scrollTo(id, anchor: .center)
                    }
                    vm.pendingFocusCardID = nil
                }
            }
        }
    }

    /// One row of the merged list.
    ///
    /// Tapping the card copies its line — the one-tap behaviour. The chevron
    /// on the right opens the card's page. The two engraved buttons run the
    /// card on its own. In edit mode the tap belongs to the selection, so the
    /// row is laid out plain and the copy button stands down.
    @ViewBuilder
    private func mergedRow(line: CardLine) -> some View {
        if let card = vm.cards.first(where: { $0.id == line.id }) {
            Group {
                if editMode.isEditing {
                    WorkingCardRow(vm: vm, card: card, showsActionButtons: false)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Button {
                                copyLine(line)
                            } label: {
                                WorkingCardHeader(card: card)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)

                            // Sibling to the copy button, never inside its label, so a
                            // tap on the conflict badge, shield, or card symbol acts
                            // without copying the line underneath it.
                            if card.registerConflict != nil {
                                RegisterConflictBadge(vm: vm, card: card, style: .actionIcon)
                            }

                            CardActionButtons(vm: vm, card: card)

                            Button {
                                openedCard = OpenedCardID(id: card.id)
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 20, height: 36)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open \(card.brand.rawValue) \(card.displayNumber)")
                        }

                        Button {
                            copyLine(line)
                        } label: {
                            WorkingCardDetails(
                                vm: vm,
                                card: card,
                                interactiveConflictBadge: false
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)
                }
            }
            .pointerHighlight(.highlight)
            // A hold copies the whole card. The press target on the row now
            // opens the card instead, so the copy that used to live there has
            // to keep a home the user can find without being told.
            .contextMenu {
                Button {
                    copyCard(card)
                } label: {
                    Label("Copy this card", systemImage: "doc.on.doc")
                }
                Button {
                    vm.retestCard(card)
                } label: {
                    Label(
                        vm.tokeniseModeActive ? "Tokenise it again" : "Test it again",
                        systemImage: "arrow.clockwise"
                    )
                }
                BINCompatibilityMenu(vm: vm, card: card)
                Divider()
                Button(role: .destructive) {
                    pendingSingleDelete = card
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button {
                    copyCard(card)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .tint(.green)

                Button(role: .destructive) {
                    pendingSingleDelete = card
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
            // The retest swipe, on every card, whatever the mode.
            .cardTestSwipe(vm: vm) { vm.retestCard(card) }
            .id(card.id)
            .listRowBackground(
                ZStack {
                    CardPrestigeRowBackground(prestige: card.prestige, cardID: card.id)
                    if vm.oneTapList.flashedLineID == card.id {
                        ConsoleTheme.process.opacity(0.18)
                    }
                }
            )
            // Dragged out, a working card is the same pipe-format line the Copy
            // button puts on the clipboard — one behaviour, two ways to reach it.
            .draggable(card.pipeFormat) {
                DraggedCardPreview(card: card)
            }
        }
    }

    /// Copies the row's line through the one-tap list, so the flash and the
    /// marks behave exactly as they do on the standalone screen.
    private func copyLine(_ line: CardLine) {
        vm.oneTapList.copyLine(line)
        flashCopied()
    }

    // MARK: - Bulk actions

    private var bulkActionBar: some View {
        HStack(spacing: 10) {
            Button {
                copySelected()
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.green.opacity(0.15))
                    .foregroundStyle(.green)
                    .clipShape(.rect(cornerRadius: 12))
            }
            .buttonStyle(PressableButtonStyle())

            Button {
                vm.requeueCards(ids: selection)
                selection.removeAll()
                editMode = .inactive
            } label: {
                Label("Requeue", systemImage: "arrow.uturn.backward")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(ConsoleTheme.process.opacity(0.15))
                    .foregroundStyle(ConsoleTheme.process)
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
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: - Copying

    private func copyCard(_ card: TestCard) {
        UIPasteboard.general.string = card.pipeFormat
        CopiedCardActivityController.shared.copied(card.pipeFormat)
        flashCopied()
    }

    private func copyAllCards() {
        guard !vm.workingCards.isEmpty else { return }
        UIPasteboard.general.string = vm.exportWorkingCards()
        CopiedCardActivityController.shared.copiedSomethingElse()
        vm.log("Copied \(vm.workingCards.count) working cards to clipboard", level: .success)
        flashCopied()
    }

    private func copySelected() {
        let lines = vm.workingCards.filter { selection.contains($0.id) }.map(\.pipeFormat)
        guard !lines.isEmpty else { return }
        UIPasteboard.general.string = lines.joined(separator: "\n")
        CopiedCardActivityController.shared.copiedSomethingElse()
        vm.log("Copied \(lines.count) selected card(s) to clipboard", level: .success)
        flashCopied()
    }

    private func flashCopied() {
        toastTask?.cancel()
        withAnimation(.spring(duration: 0.3)) {
            showCopiedToast = true
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation { showCopiedToast = false }
        }
    }

    private func adoptPendingWorkingSegment(_ pending: WorkingSegment?) {
        guard let pending else { return }
        withAnimation(.snappy) { segment = pending }
        vm.pendingWorkingSegment = nil
    }
}

/// Which half of the Working tab is showing: the merged card list, or the
/// Needs PayWay Verify list.
nonisolated enum WorkingSegment: String, CaseIterable, Identifiable, Sendable {
    case cards
    case verify

    var id: String { rawValue }
}

/// A card id in the shape `sheet(item:)` needs.
struct OpenedCardID: Identifiable, Hashable {
    let id: String
}

struct WorkingCardRow: View {
    let vm: AutomationViewModel
    let card: TestCard
    var showsActionButtons: Bool = true
    var interactiveConflictBadge: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                WorkingCardHeader(card: card)

                Spacer(minLength: 4)

                if showsActionButtons {
                    CardActionButtons(vm: vm, card: card)
                }
            }

            WorkingCardDetails(
                vm: vm,
                card: card,
                interactiveConflictBadge: interactiveConflictBadge
            )
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
    }
}

struct WorkingCardHeader: View {
    let card: TestCard

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(card.brand.color.opacity(0.12))
                    .frame(width: 36, height: 36)
                Image(systemName: card.brand.iconName)
                    .font(.subheadline.bold())
                    .foregroundStyle(card.brand.color)
            }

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
                    .minimumScaleFactor(0.72)
            }
        }
    }
}

struct WorkingCardDetails: View {
    let vm: AutomationViewModel
    let card: TestCard
    var interactiveConflictBadge: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FlowLayout(spacing: 8, lineSpacing: 4) {
                Text(card.formattedExpiry)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Text("CVV \(card.cvv)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if !card.combinedTallyText.isEmpty {
                    Text(card.combinedTallyText)
                        .font(.caption2.bold())
                        .foregroundStyle(.green)
                        .lineLimit(1)
                }

                BINIncompatibilityBadge(bin: card.binPrefix)

                if let last = card.lastTestedAt {
                    Text(CardAge.text(since: last))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            CardOutcomeBadgeRow(
                card: card,
                vm: vm,
                interactiveConflictBadge: interactiveConflictBadge
            )
        }
    }
}

/// What a card looks like while it is being dragged out of the app.
///
/// Deliberately not the row itself: a list row dragged onto another app's window
/// carries its list styling with it and looks like a mistake. This is a small
/// self-contained chip that reads as "one card".
struct DraggedCardPreview: View {
    let card: TestCard

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: card.brand.iconName)
                .font(.footnote.weight(.bold))
                .foregroundStyle(card.brand.color)
            Text(card.displayNumber)
                .font(.system(.footnote, design: .monospaced, weight: .semibold))
            Text(card.formattedExpiry)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule().strokeBorder(Color.green.opacity(0.45), lineWidth: 1)
        )
    }
}

struct CardExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    let text: String

    /// Date stamp for an exported filename.
    ///
    /// Lives here rather than in each view so two exports made in the same minute
    /// cannot end up with differently-spelled names.
    static func fileStamp(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmm"
        return formatter.string(from: date)
    }

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// A spreadsheet export, separate from the plain text one so the system save sheet
/// offers the right file type rather than naming a CSV `.txt`.
struct CardCSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    let text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
