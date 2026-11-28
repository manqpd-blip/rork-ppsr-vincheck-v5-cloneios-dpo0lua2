import SwiftUI
import UniformTypeIdentifiers

/// The one-tap copy list: every working card as a line you can tap to copy.
///
/// Used in two places from one definition — pushed as its own screen from the
/// dashboard and the standby pill, and embedded in the Working tab when that tab is
/// flipped into one-tap mode. Sharing the view is what guarantees the promise that
/// all three entry points reach the same lines.
struct OneTapListView: View {
    let vm: AutomationViewModel

    /// True when hosted inside the Working tab rather than presented on its own.
    let isEmbedded: Bool

    /// Dismisses the presented copy. Unused when embedded.
    let onDone: (() -> Void)?

    /// The one list, owned by the view model.
    ///
    /// Not `@State`: this screen exists twice over when the Working tab is in one-tap
    /// mode and the cover is open on top of it, and two copies of the state meant two
    /// sets of marks, two orders and two sorts that only agreed at launch.
    @Bindable private var model: OneTapListModel

    @State private var openedCard: OpenedCardID?
    @State private var exportDocument: CardExportDocument?
    @State private var showFileExporter: Bool = false
    @State private var showRequeueConfirmation: Bool = false
    @State private var requeueTargets: [String] = []
    @State private var pendingDelete: TestCard?

    /// A card id in the shape `sheet(item:)` needs.
    private struct OpenedCardID: Identifiable, Hashable {
        let id: String
    }

    init(vm: AutomationViewModel, isEmbedded: Bool = false, onDone: (() -> Void)? = nil) {
        self.vm = vm
        self.isEmbedded = isEmbedded
        self.onDone = onDone
        self._model = Bindable(vm.oneTapList)
    }

    var body: some View {
        // Computed once per redraw and handed down, so the sort never runs three
        // times for one pass over the list.
        let all = model.lines(from: vm.workingCards)
        let visible = model.visibleLines(from: all)

        return VStack(spacing: 0) {
            if all.isEmpty {
                emptyState
            } else {
                if !isEmbedded {
                    // The same third toggle the Working tab shows, so the one-tap
                    // list opened on its own cannot quietly sit in a different
                    // mode from the tab it also lives in.
                    RunModeBar(vm: vm)
                }
                summaryBar(all: all, visible: visible)
                filterBar(all: all)
                lineList(visible: visible)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(isEmbedded ? "Working Cards" : "One Tap List")
        .searchable(text: $model.search, prompt: "Search lines")
        .toolbar { toolbarContent(all: all, visible: visible) }
        .environment(\.editMode, .constant(model.isReordering ? .active : .inactive))
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if let toast = model.toast {
                    toastCapsule(toast)
                }
                if model.isSelecting {
                    selectionBar(visible: visible)
                }
            }
            .padding(.bottom, 12)
            .animation(.spring(response: 0.34, dampingFraction: 0.8), value: model.toast)
            .animation(.spring(response: 0.34, dampingFraction: 0.8), value: model.isSelecting)
        }
        // A sheet rather than a pushed screen: embedded in the Working tab this view
        // sits inside a stack that already routes card ids of its own, and the two
        // destinations competed — Open card could land on nothing at all. A sheet
        // belongs to this view wherever it is hosted, so all three entry points behave
        // the same.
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
            } else {
                // Deleted or purged between the tap and the sheet appearing.
                ContentUnavailableView {
                    Label("Card Is No Longer Here", systemImage: "creditcard.trianglebadge.exclamationmark")
                } description: {
                    Text("It was deleted or purged while this page was opening.")
                } actions: {
                    Button("Close") { openedCard = nil }
                }
            }
        }
        .fileExporter(
            isPresented: $showFileExporter,
            document: exportDocument,
            contentType: .plainText,
            defaultFilename: "one_tap_list_\(CardExportDocument.fileStamp()).txt"
        ) { result in
            switch result {
            case .success:
                vm.log("Exported the one tap list as a text file", level: .success)
            case .failure(let error):
                vm.log("One tap list export failed: \(error.localizedDescription)", level: .error)
            }
        }
        .confirmationDialog(
            requeueTitle,
            isPresented: $showRequeueConfirmation,
            titleVisibility: .visible
        ) {
            Button("Requeue", role: .destructive) { performRequeue() }
            Button("Cancel", role: .cancel) { requeueTargets = [] }
        } message: {
            Text(requeueMessage)
        }
        // A working card is one that passed — deleting it throws away a paid
        // result and a line the user can copy, so it always asks first.
        .alert(
            "Delete this card?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { card in
            Button("Delete", role: .destructive) {
                vm.deleteCard(card)
                model.prune(keeping: Set(vm.cards.map(\.id)))
            }
            Button("Cancel", role: .cancel) {}
        } message: { card in
            Text("\(card.brand.rawValue) \(card.displayNumber) passed its check and is removed from the app along with its test history. Export it first if you want to keep the line.")
        }
        .sensoryFeedback(.success, trigger: model.copyCount)
        .sensoryFeedback(.selection, trigger: model.filter)
        .sensoryFeedback(.selection, trigger: model.columnMode)
        .onChange(of: all.map(\.id)) { _, _ in
            model.reconcile(with: all)
        }
        .onAppear {
            model.prune(keeping: Set(vm.cards.map(\.id)))
            model.reconcile(with: all)
        }
    }

    // MARK: - Summary

    private func summaryBar(all: [CardLine], visible: [CardLine]) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.tap.fill")
                .font(.footnote)
                .foregroundStyle(.teal)

            Text(countLabel(all: all, visible: visible))
                .font(.subheadline.weight(.semibold))
                .contentTransition(.numericText())

            Spacer(minLength: 0)

            Button {
                model.columnMode.toggle()
            } label: {
                Label(
                    model.columnMode ? "Columns" : "Whole line",
                    systemImage: model.columnMode ? "rectangle.split.3x1.fill" : "rectangle.fill"
                )
                .font(.caption.weight(.semibold))
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    model.columnMode ? Color.teal.opacity(0.16) : Color.primary.opacity(0.06),
                    in: Capsule()
                )
                .foregroundStyle(model.columnMode ? Color.teal : Color.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func countLabel(all: [CardLine], visible: [CardLine]) -> String {
        if visible.count == all.count {
            return "\(all.count) line\(all.count == 1 ? "" : "s") · tap to copy"
        }
        return "\(visible.count) of \(all.count) lines"
    }

    // MARK: - Filter bar

    /// Shown only once something is marked, so an untouched list carries no controls
    /// that cannot do anything yet.
    @ViewBuilder
    private func filterBar(all: [CardLine]) -> some View {
        let counts = model.markCounts(in: all)
        if !counts.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filterChip(nil, count: all.count)
                    ForEach(LineMark.allCases) { mark in
                        if let count = counts[mark], count > 0 {
                            filterChip(mark, count: count)
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .background(Color(.secondarySystemGroupedBackground))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func filterChip(_ mark: LineMark?, count: Int) -> some View {
        let isActive = model.filter == mark
        let tint: Color = mark?.tint ?? .teal
        return Button {
            model.filter = mark
        } label: {
            HStack(spacing: 5) {
                if let mark {
                    Image(systemName: mark.icon)
                        .font(.system(size: 10, weight: .bold))
                }
                Text(mark?.label ?? "All")
                    .font(.caption.weight(.semibold))
                Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .opacity(0.7)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isActive ? tint.opacity(0.18) : Color.primary.opacity(0.05), in: Capsule())
            .foregroundStyle(isActive ? tint : Color.secondary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - The list

    @ViewBuilder
    private func lineList(visible: [CardLine]) -> some View {
        if visible.isEmpty {
            ContentUnavailableView(
                "Nothing matches",
                systemImage: "line.3.horizontal.decrease.circle",
                description: Text("No line matches the current search or filter.")
            )
        } else {
            List {
                ForEach(Array(visible.enumerated()), id: \.element.id) { pair in
                    row(index: pair.offset + 1, line: pair.element)
                }
                .onMove { offsets, destination in
                    model.move(from: offsets, to: destination, in: visible)
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func row(index: Int, line: CardLine) -> some View {
        let mark = model.mark(for: line.id)
        let card = vm.cards.first(where: { $0.id == line.id })
        let showsSplitColumns = model.columnMode && line.columns != nil && !model.isSelecting
        let hasWarningBadges: Bool = {
            guard let card else { return false }
            return BINCompatibilityStore.shared.badgeLabel(for: card.binPrefix) != nil
                || card.registerConflict != nil
        }()

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                OneTapLineRow(
                    index: index,
                    line: line,
                    mark: mark,
                    columnMode: model.columnMode,
                    isFlashing: model.flashedLineID == line.id,
                    flashedColumn: model.flashedColumn,
                    isSelecting: model.isSelecting,
                    isSelected: model.selection.contains(line.id),
                    onCopyLine: { model.copyLine(line) },
                    onCopyColumn: { model.copyColumn($0, of: line) },
                    onCopyWholeLine: { model.copyWholeLine(from: line) },
                    onToggleSelection: { model.toggleSelection(line.id) }
                )

                if !showsSplitColumns, let card {
                    CardActionButtons(vm: vm, card: card)
                }
            }

            if let card, showsSplitColumns || hasWarningBadges {
                HStack(spacing: 8) {
                    FlowLayout(spacing: 6, lineSpacing: 4) {
                        BINIncompatibilityBadge(bin: card.binPrefix)
                        RegisterConflictBadge(vm: vm, card: card, style: .compact)
                    }

                    Spacer(minLength: 4)

                    if showsSplitColumns {
                        CardActionButtons(vm: vm, card: card)
                    }
                }
                .padding(.leading, 35)
                .padding(.bottom, 2)
            }
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 14))
        .listRowBackground(rowBackground(mark: mark, isFlashing: model.flashedLineID == line.id))
        // The test action leads, ahead of the marks. This was the one list with
        // no way to retest at all, and it is the list the work is actually done
        // from — a line copied out of here and refused at a checkout is exactly
        // the moment you want to try it again.
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if let card = vm.cards.first(where: { $0.id == line.id }) {
                CardTestSwipeButton(vm: vm) { vm.retestCard(card) }
            }
            ForEach(LineMark.leadingSwipe) { swipeButton($0, for: line) }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            ForEach(LineMark.trailingSwipe) { swipeButton($0, for: line) }
        }
        .contextMenu { rowMenu(line) }
    }

    private func rowBackground(mark: LineMark?, isFlashing: Bool) -> some View {
        ZStack {
            Color(.secondarySystemGroupedBackground)
            if let mark {
                mark.tint.opacity(0.08)
            }
            if isFlashing {
                Color.teal.opacity(0.16)
            }
        }
    }

    private func swipeButton(_ mark: LineMark, for line: CardLine) -> some View {
        Button {
            model.toggle(mark, on: line.id)
        } label: {
            Label(mark.label, systemImage: mark.icon)
        }
        .tint(mark.tint)
    }

    @ViewBuilder
    private func rowMenu(_ line: CardLine) -> some View {
        Button {
            model.copyLine(line)
        } label: {
            Label("Copy line", systemImage: "doc.on.doc")
        }

        if let columns = line.columns {
            Menu {
                ForEach(CardLineColumn.allCases, id: \.self) { column in
                    Button {
                        model.copyColumn(column, of: line)
                    } label: {
                        Label("\(column.label) · \(columns.value(for: column))", systemImage: "doc.on.doc")
                    }
                }
            } label: {
                Label("Copy part", systemImage: "rectangle.split.3x1")
            }
        }

        Menu {
            ForEach(LineMark.allCases) { mark in
                Button {
                    model.apply(mark, to: [line.id])
                } label: {
                    Label(mark.label, systemImage: mark.icon)
                }
            }
            if model.mark(for: line.id) != nil {
                Divider()
                Button {
                    model.apply(nil, to: [line.id])
                } label: {
                    Label("Clear mark", systemImage: "xmark.circle")
                }
            }
        } label: {
            Label("Mark", systemImage: "bookmark")
        }

        Divider()

        Button {
            openedCard = OpenedCardID(id: line.id)
        } label: {
            Label("Open card", systemImage: "creditcard")
        }

        if let card = vm.cards.first(where: { $0.id == line.id }) {
            Button {
                vm.retestCard(card)
            } label: {
                Label(vm.tokeniseModeActive ? "Tokenise" : "Retest", systemImage: "arrow.clockwise")
            }
            BINCompatibilityMenu(vm: vm, card: card)
        }

        Button(role: .destructive) {
            requeueTargets = [line.id]
            showRequeueConfirmation = true
        } label: {
            Label("Requeue", systemImage: "arrow.uturn.backward")
        }

        if let card = vm.cards.first(where: { $0.id == line.id }) {
            Button(role: .destructive) {
                pendingDelete = card
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    // MARK: - Selection bar

    private func selectionBar(visible: [CardLine]) -> some View {
        let selected = model.selectedLines(in: visible)
        return HStack(spacing: 16) {
            Text("\(selected.count)")
                .font(.subheadline.bold().monospacedDigit())
                .contentTransition(.numericText())
                .frame(minWidth: 18)

            Button {
                model.copyNumbered(selected)
            } label: {
                Image(systemName: "doc.on.doc.fill")
            }
            .disabled(selected.isEmpty)

            Menu {
                ForEach(LineMark.allCases) { mark in
                    Button {
                        model.apply(mark, to: selected.map(\.id))
                    } label: {
                        Label(mark.label, systemImage: mark.icon)
                    }
                }
                Divider()
                Button {
                    model.apply(nil, to: selected.map(\.id))
                } label: {
                    Label("Clear marks", systemImage: "xmark.circle")
                }
            } label: {
                Image(systemName: "bookmark.fill")
            }
            .disabled(selected.isEmpty)

            Button {
                requeueTargets = selected.map(\.id)
                showRequeueConfirmation = true
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(selected.isEmpty)

            Divider()
                .frame(height: 20)

            Button("Done") {
                model.endSelecting()
            }
            .font(.subheadline.weight(.semibold))
        }
        .font(.body)
        .foregroundStyle(.teal)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func toastCapsule(_ message: String) -> some View {
        Text(message)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.teal.opacity(0.35)))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private func toolbarContent(all: [CardLine], visible: [CardLine]) -> some ToolbarContent {
        if !isEmbedded {
            ToolbarItem(placement: .topBarLeading) {
                Button("Done") { onDone?() }
            }
        }

        if !all.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if model.isSelecting {
                        model.endSelecting()
                    } else {
                        model.isReordering = false
                        model.isSelecting = true
                    }
                } label: {
                    Image(systemName: model.isSelecting ? "checkmark.circle.fill" : "checkmark.circle")
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    listMenu(all: all, visible: visible)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    @ViewBuilder
    private func listMenu(all: [CardLine], visible: [CardLine]) -> some View {
        Picker("Sort", selection: $model.sort) {
            ForEach(OneTapSort.allCases) { option in
                Label(option.label, systemImage: option.icon).tag(option)
            }
        }

        Section {
            Toggle(isOn: $model.columnMode) {
                Label("Split into columns", systemImage: "rectangle.split.3x1")
            }

            // Offered only while a drag would move something: the handles used to
            // stay up over a searched or re-sorted list and quietly refuse every drag.
            if model.canReorder {
                Button {
                    model.isReordering.toggle()
                } label: {
                    Label(
                        model.isReordering ? "Finish reordering" : "Reorder",
                        systemImage: model.isReordering ? "checkmark" : "arrow.up.arrow.down"
                    )
                }
            }

            if !model.manualOrder.isEmpty {
                Button {
                    model.resetOrder()
                } label: {
                    Label("Reset to export order", systemImage: "arrow.counterclockwise")
                }
            }
        }

        Section {
            Button {
                model.copyPlain(visible, label: "Copied what you can see")
            } label: {
                Label("Copy All (\(visible.count))", systemImage: "doc.on.doc")
            }

            // An export is the list, not a view of it, so this one ignores both the
            // search box and the filter bar on purpose.
            Button {
                model.copyPlain(all, label: "Copied the entire list")
            } label: {
                Label("Copy Entire List (\(all.count))", systemImage: "doc.on.clipboard")
            }

            Button {
                exportDocument = CardExportDocument(text: model.exportText(for: all))
                showFileExporter = true
            } label: {
                Label("Share as .txt", systemImage: "square.and.arrow.up")
            }
        }

        Section {
            // Lowering is always allowed — only raising can be blocked, and when it is,
            // the reason names the switch that has to change. Accepting the tap and
            // doing nothing would read as a bug in the app rather than a setting.
            if let reason = vm.standbyPillBlockedReason, !vm.standbyPillEnabled {
                Button {} label: {
                    Label(reason, systemImage: "bell.slash")
                }
                .disabled(true)
            } else {
                Button {
                    vm.setStandbyPill(!vm.standbyPillEnabled)
                } label: {
                    Label(
                        vm.standbyPillEnabled ? "Hide from Lock Screen" : "Show on Lock Screen",
                        systemImage: vm.standbyPillEnabled ? "bell.slash" : "bell.badge"
                    )
                }
            }
        }

        Section {
            Button {
                model.undo()
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward.circle")
            }
            .disabled(!model.canUndo)

            Button {
                model.redo()
            } label: {
                Label("Redo", systemImage: "arrow.uturn.forward.circle")
            }
            .disabled(!model.canRedo)
        }
    }

    // MARK: - Requeue

    private var requeueTitle: String {
        let count = requeueTargets.count
        return count == 1 ? "Requeue this card?" : "Requeue \(count) cards?"
    }

    private var requeueMessage: String {
        requeueTargets.count == 1
            ? "It goes back to the untested queue and leaves this list. Testing it again costs another paid search."
            : "They go back to the untested queue and leave this list. Each retest costs another paid search."
    }

    private func performRequeue() {
        let ids = Set(requeueTargets)
        guard !ids.isEmpty else { return }
        vm.requeueCards(ids: ids)
        model.selection.subtract(ids)
        if model.selection.isEmpty { model.endSelecting() }
        model.showToast(ids.count == 1 ? "Card requeued" : "\(ids.count) cards requeued")
        requeueTargets = []
    }

    // MARK: - Empty

    private var emptyState: some View {
        ContentUnavailableView(
            "Nothing to copy yet",
            systemImage: "hand.tap",
            description: Text("Cards that pass a PPSR check land here as ready-to-copy lines.")
        )
    }
}
