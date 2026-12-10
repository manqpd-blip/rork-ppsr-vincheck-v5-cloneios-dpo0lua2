import SwiftUI

/// The upcoming work as a real queue: the mix coming next, then **This wave**
/// (what the next start will actually check) and **Waiting** (the rest).
///
/// One screen, reachable from the front page, the run button and the Cards tab,
/// so every way in finds the same numbers and the same order.
struct QueueView: View {
    let vm: AutomationViewModel

    @State private var pendingDelete: TestCard?

    private var isManual: Bool { vm.queueSort == .manual }

    var body: some View {
        Group {
            if vm.orderedQueue.isEmpty {
                ContentUnavailableView {
                    Label("Nothing Queued", systemImage: "list.bullet")
                } description: {
                    Text("Cards waiting to run will show up here.")
                }
            } else {
                List {
                    mixSection

                    sortSection

                    if isManual {
                        manualSection
                    } else {
                        waveSection
                        if !vm.waitingCards.isEmpty {
                            waitingSection
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Queue")
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.editMode, .constant(isManual ? .active : .inactive))
        .safeAreaInset(edge: .bottom) { startBar }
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
            }
            Button("Cancel", role: .cancel) {}
        } message: { card in
            Text("\(card.brand.rawValue) \(card.displayNumber) moves to Removed and can be restored. Test history stays with it.")
        }
    }

    // MARK: - The mix

    private var mixSection: some View {
        Section {
            QueueMixDiagram(vm: vm)
                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                .listRowBackground(Color.clear)
        } header: {
            Text("What is coming next")
        } footer: {
            Text("The shape of the work before a single search is spent. This wave uses the process accent; the waiting list is grey.")
        }
    }

    // MARK: - Reorder

    private var sortSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(QueueSort.allCases) { sort in
                        sortChip(sort)
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            .listRowBackground(Color.clear)

            Text(vm.queueSort.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
        } header: {
            Text("Order")
        }
    }

    private func sortChip(_ sort: QueueSort) -> some View {
        let isSelected = vm.queueSort == sort
        return Button {
            withAnimation(.snappy(duration: 0.25)) {
                vm.queueSort = sort
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: sort.icon)
                    .font(.system(size: 10, weight: .bold))
                Text(sort.label)
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(isSelected ? ConsoleTheme.process : Color.primary.opacity(0.05), in: Capsule())
            .foregroundStyle(isSelected ? .white : .secondary)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: vm.queueSort)
    }

    // MARK: - The two lists

    private var waveSection: some View {
        Section {
            ForEach(vm.thisWaveCards) { card in
                queueRow(card, accent: ConsoleTheme.process)
            }
        } header: {
            Text("This wave · \(vm.thisWaveCards.count)")
        } footer: {
            if vm.waitingCards.isEmpty {
                Text("Everything waiting runs in one wave.")
            } else {
                Text("These run the moment the queue starts. The rest wait their turn.")
            }
        }
    }

    private var waitingSection: some View {
        Section {
            ForEach(vm.waitingCards) { card in
                queueRow(card, accent: .secondary)
            }
        } header: {
            Text("Waiting · \(vm.waitingCards.count)")
        } footer: {
            Text("Still in this run — later waves. Skip a card to send it to the back.")
        }
    }

    /// Manual mode: one draggable list, because the wave split is just the cap and
    /// a drag should be able to move a card across it.
    private var manualSection: some View {
        Section {
            ForEach(vm.orderedQueue) { card in
                queueRow(card, accent: ConsoleTheme.process)
            }
            .onMove { offsets, destination in
                vm.moveQueueCards(from: offsets, to: destination)
            }
        } header: {
            Text("My order · \(vm.orderedQueue.count)")
        } footer: {
            Text("Drag into the order they should run. The first \(min(vm.orderedQueue.count, vm.batchCap.rawValue)) are this wave.")
        }
    }

    private func queueRow(_ card: TestCard, accent: Color) -> some View {
        NavigationLink(value: CardRoute(card.id)) {
            QueueCardRow(vm: vm, card: card, accent: accent)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingDelete = card
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            CardTestSwipeButton(vm: vm, title: "Test Now") {
                vm.testCardNow(card)
            }
            Button {
                vm.skipCardToBackOfQueue(card)
            } label: {
                Label("Skip", systemImage: "arrowshape.turn.up.backward.2.fill")
            }
            .tint(ConsoleTheme.process)
        }
        .contextMenu {
            NavigationLink(value: CardRoute(card.id)) {
                Label("Open card", systemImage: "creditcard")
            }
            Button {
                vm.testCardNow(card)
            } label: {
                Label(vm.tokeniseModeActive ? "Tokenise now" : "Test now", systemImage: "arrow.clockwise")
            }
            Button {
                vm.skipCardToBackOfQueue(card)
            } label: {
                Label("Skip to the back", systemImage: "arrowshape.turn.up.backward.2.fill")
            }
            Button(role: .destructive) {
                pendingDelete = card
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .listRowBackground(Color(.secondarySystemGroupedBackground))
    }

    // MARK: - Start

    private var startBar: some View {
        VStack(spacing: 6) {
            Button {
                vm.testQueue()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: vm.isRunning ? "hourglass" : "play.fill")
                        .font(.subheadline.weight(.bold))
                    Text(startTitle)
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    canStart ? AnyShapeStyle(ConsoleTheme.processGradient) : AnyShapeStyle(Color(.tertiarySystemFill)),
                    in: .rect(cornerRadius: 14)
                )
                .foregroundStyle(canStart ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.secondary))
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(!canStart)
            .sensoryFeedback(.impact(weight: .heavy), trigger: vm.isRunning)

            Text(startNote)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var canStart: Bool {
        !vm.isRunning && !vm.orderedQueue.isEmpty
    }

    private var startTitle: String {
        guard canStart else {
            return vm.isRunning ? "A run is already going" : "Nothing waiting to check"
        }
        let queued = vm.orderedQueue.count
        let cap = vm.batchCap.rawValue
        return queued > cap ? "Start — first \(cap) of \(queued)" : "Start the queue — \(queued)"
    }

    private var startNote: String {
        guard canStart else { return "Open a card, skip it, or reorder — the next run takes this exact list." }
        let queued = vm.orderedQueue.count
        let cap = vm.batchCap.rawValue
        guard queued > cap else {
            return queued == 1 ? "One card, one wave, one paid search." : "All \(queued) run in one wave."
        }
        let waves = Int((Double(queued) / Double(cap)).rounded(.up))
        return "\(waves) waves of \(cap), with a checkpoint between each."
    }
}

// MARK: - The mix diagram

/// A compact brand-and-bank grid of what is coming next, not a chart to decode.
///
/// The bar is proportional — this wave in teal, waiting in grey — and the rows
/// under it carry the same numbers as words, so the shape is readable by
/// VoiceOver as well as by eye.
private struct QueueMixDiagram: View {
    let vm: AutomationViewModel

    private struct MixSlice: Identifiable {
        let id: String
        let label: String
        let icon: String?
        let tint: Color
        let wave: Int
        let waiting: Int

        var total: Int { wave + waiting }
    }

    private var brandSlices: [MixSlice] {
        let brands: [CardBrand] = [.visa, .mastercard, .amex, .jcb, .discover, .dinersClub, .unionPay, .unknown]
        return brands.compactMap { brand in
            let wave = vm.thisWaveCards.count { $0.brand == brand }
            let waiting = vm.waitingCards.count { $0.brand == brand }
            guard wave + waiting > 0 else { return nil }
            return MixSlice(
                id: brand.rawValue,
                label: brand.rawValue,
                icon: brand.iconName,
                tint: brand.color,
                wave: wave,
                waiting: waiting
            )
        }
    }

    private var bankSlices: [MixSlice] {
        var tallies: [String: (wave: Int, waiting: Int)] = [:]
        for card in vm.thisWaveCards {
            let bank = bank(of: card)
            if !bank.isEmpty { tallies[bank, default: (0, 0)].wave += 1 }
        }
        for card in vm.waitingCards {
            let bank = bank(of: card)
            if !bank.isEmpty { tallies[bank, default: (0, 0)].waiting += 1 }
        }
        return tallies
            .map { key, value in
                MixSlice(id: key, label: key, icon: nil, tint: ConsoleTheme.process, wave: value.wave, waiting: value.waiting)
            }
            .sorted { lhs, rhs in
                if lhs.total != rhs.total { return lhs.total > rhs.total }
                return lhs.label < rhs.label
            }
            .prefix(4)
            .map { $0 }
    }

    private func bank(of card: TestCard) -> String {
        let typed = card.billing?.bank ?? ""
        return typed.isEmpty ? (card.binData?.issuer ?? "") : typed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            mixBar

            VStack(spacing: 8) {
                ForEach(brandSlices) { slice in
                    mixRow(slice)
                }
            }

            if !bankSlices.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "building.columns.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("Top banks")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                VStack(spacing: 8) {
                    ForEach(bankSlices) { slice in
                        mixRow(slice)
                    }
                }
            }
        }
        .padding(12)
    }

    /// One proportional bar: teal for this wave, grey for waiting.
    private var mixBar: some View {
        GeometryReader { proxy in
            let total = max(1, brandSlices.reduce(0) { $0 + $1.total })
            HStack(spacing: 1.5) {
                ForEach(brandSlices) { slice in
                    HStack(spacing: 1.5) {
                        Rectangle()
                            .fill(slice.tint.gradient)
                            .frame(width: segmentWidth(proxy, total: total, count: slice.wave))
                        Rectangle()
                            .fill(Color.gray.opacity(0.35))
                            .frame(width: segmentWidth(proxy, total: total, count: slice.waiting))
                    }
                }
            }
        }
        .frame(height: 8)
        .clipShape(.rect(cornerRadius: 4))
        .accessibilityLabel("Queue mix")
    }

    private func segmentWidth(_ proxy: GeometryProxy, total: Int, count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return (proxy.size.width - 1.5 * CGFloat(max(0, brandSlices.count * 2 - 1))) * CGFloat(count) / CGFloat(total)
    }

    private func mixRow(_ slice: MixSlice) -> some View {
        HStack(spacing: 8) {
            if let icon = slice.icon {
                Image(systemName: icon)
                    .font(.caption.bold())
                    .foregroundStyle(slice.tint)
                    .frame(width: 18)
            } else {
                Circle()
                    .fill(slice.tint.opacity(0.35))
                    .frame(width: 8, height: 8)
                    .padding(.horizontal, 5)
            }

            Text(slice.label)
                .font(.caption.weight(.medium))
                .lineLimit(1)

            Spacer(minLength: 8)

            HStack(spacing: 10) {
                Text("\(slice.wave)")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(ConsoleTheme.process)
                    .frame(minWidth: 16, alignment: .trailing)
                Text("\(slice.waiting)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 16, alignment: .trailing)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(slice.label): \(slice.wave) in this wave, \(slice.waiting) waiting")
    }
}

// MARK: - One queue row

private struct QueueCardRow: View {
    let vm: AutomationViewModel
    let card: TestCard
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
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

                Spacer(minLength: 6)

                // The quiet buttons every card carries, on every screen.
                CardActionButtons(vm: vm, card: card)
            }

            FlowLayout(spacing: 8, lineSpacing: 4) {
                Text(card.formattedExpiry)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if card.needsRetest {
                    RetestBadge()
                }

                BINIncompatibilityBadge(bin: card.binPrefix)

                if !card.combinedTallyText.isEmpty {
                    Text(card.combinedTallyText)
                        .font(.caption2.bold())
                        .foregroundStyle(card.combinedSuccessCount > 0 ? ConsoleTheme.success : ConsoleTheme.danger)
                        .lineLimit(1)
                }

                if let bank = queueBank, !bank.isEmpty {
                    Text(bank)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if card.totalTests > 0 {
                    Text("\(card.totalTests) tr\(card.totalTests == 1 ? "y" : "ies")")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            CardOutcomeBadgeRow(card: card, vm: vm)
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
    }

    private var queueBank: String? {
        let typed = card.billing?.bank ?? ""
        return typed.isEmpty ? (card.binData?.issuer ?? "") : typed
    }
}
