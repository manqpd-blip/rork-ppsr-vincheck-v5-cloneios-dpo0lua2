import SwiftUI

/// Every PPSR verdict this app has ever reached, kept for good.
///
/// The one screen that outlives the card list. A card deleted, swept with the
/// dead ones or emptied out of Removed still has its row here, which is what
/// stops the same dead number being bought again out of next month's
/// spreadsheet — and what lets you check whether a card was ever tried at all.
///
/// Paid registers only (PPSR and BoatFacts). Bank declines and stored-card
/// outcomes used to be written here on equal footing with paid reports, which
/// meant a card the bank happened to refuse at zero dollars was struck out of
/// every future spreadsheet on evidence that says nothing about a register.
/// Those rows are gone and no longer
/// accepted — see `CardLedger.record`.
struct CardHistoryView: View {
    let vm: AutomationViewModel

    /// Which verdicts the list is showing.
    private enum Filter: String, CaseIterable, Identifiable {
        case all
        case failed
        case passed
        case unclear

        var id: String { rawValue }

        var label: String {
            switch self {
            case .all: "All"
            case .failed: "Failed"
            case .passed: "Worked"
            case .unclear: "Unclear"
            }
        }

        func keeps(_ entry: CardLedgerEntry) -> Bool {
            switch self {
            case .all: true
            case .failed: entry.verdict.isFailure
            case .passed: entry.verdict.isSuccess
            case .unclear: entry.verdict == .unclear
            }
        }
    }

    @State private var searchTerm: String = ""
    @State private var filter: Filter = .all
    @State private var entries: [CardLedgerEntry] = []
    @State private var summary: CardLedgerSummary = CardLedgerSummary()
    @State private var forgetting: CardLedgerEntry?

    /// What the last swipe did, when it could not do all of it.
    @State private var notice: String?
    @State private var noticeTask: Task<Void, Never>?

    private var visibleEntries: [CardLedgerEntry] {
        let term = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            guard filter.keeps(entry) else { return false }
            guard !term.isEmpty else { return true }
            return entry.matches(searchTerm: term)
        }
    }

    var body: some View {
        List {
            if summary.isEmpty {
                ContentUnavailableView {
                    Label("No History Yet", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("Every card that reaches a PPSR verdict is recorded here for good, whatever happens to the card itself.")
                }
            } else {
                summarySection
                if visibleEntries.isEmpty {
                    ContentUnavailableView {
                        Label("No Matches", systemImage: "magnifyingglass")
                    } description: {
                        Text("Nothing in the history matches what you are looking for.")
                    }
                } else {
                    Section {
                        ForEach(visibleEntries) { entry in
                            row(entry)
                        }
                    } header: {
                        Text(headerText)
                    } footer: {
                        Text("PPSR results only — a payment or a stored card is never recorded here, and can never keep a number out of an import. Nothing here is ever deleted on its own. Swipe a row to let that card be imported again.")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(
            text: $searchTerm,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Card digits, brand or reason"
        )
        .navigationTitle("Card History")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .onDisappear { noticeTask?.cancel() }
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice)
                    .font(.footnote.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.thinMaterial, in: .rect(cornerRadius: 12))
                    .padding(.horizontal, 24)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: notice)
        .confirmationDialog(
            "Let this card be imported again?",
            isPresented: Binding(
                get: { forgetting != nil },
                set: { if !$0 { forgetting = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Allow It Back In", role: .destructive) {
                guard let forgetting else { return }
                CardLedger.shared.forget(number: forgetting.number)
                self.forgetting = nil
                reload()
            }
            Button("Keep The History", role: .cancel) { forgetting = nil }
        } message: {
            Text("Its record is removed, so the next import brings the card in as if it had never been tried. The search it already cost is not refunded.")
        }
    }

    private var headerText: String {
        let shown = visibleEntries.count
        guard shown != summary.total else { return "\(summary.total) cards" }
        return "\(shown) of \(summary.total) cards"
    }

    // MARK: - Summary

    private var summarySection: some View {
        Section {
            HStack(spacing: 10) {
                tile(count: summary.total, label: "Recorded", tint: .teal)
                tile(count: summary.failed, label: "Failed", tint: .red)
                tile(count: summary.passed, label: "Worked", tint: .mint)
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))

            Picker("Show", selection: $filter) {
                ForEach(Filter.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)
        } footer: {
            Text("Cards that failed a PPSR check are left out of future imports by default. Each import screen has a switch to bring them in anyway.")
        }
    }

    private func tile(count: Int, label: String, tint: Color) -> some View {
        VStack(spacing: 4) {
            Text(count.formatted())
                .font(.system(.title2, design: .rounded).weight(.bold))
                .monospacedDigit()
                .foregroundStyle(count == 0 ? Color.secondary : tint)
                .contentTransition(.numericText())
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(tint.opacity(count == 0 ? 0.06 : 0.14), in: .rect(cornerRadius: 10))
    }

    // MARK: - Rows

    private func row(_ entry: CardLedgerEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                verdictBadge(entry.verdict)
                Text(entry.displayNumber)
                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                if !entry.formattedExpiry.isEmpty {
                    Text(entry.formattedExpiry)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            HStack(spacing: 8) {
                if !entry.brand.isEmpty {
                    Text(entry.brand)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text(entry.source.label)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 8)
                Text(attemptSummary(entry))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            if !entry.note.isEmpty {
                Text(entry.note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Text(entry.lastResultAt.formatted(DateFormatting.mediumDateTime))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
        .swipeActions(edge: .trailing) {
            Button {
                forgetting = entry
            } label: {
                Label("Allow Again", systemImage: "arrow.uturn.backward")
            }
            .tint(.orange)
        }
        // No confirmation on this one, unlike Allow Again beside it: this swipe
        // says what it does, and a retest that stops to ask is a retest you have
        // to press twice.
        .cardTestSwipe(vm: vm, title: "Allow & Test") { allowAgainAndTest(entry) }
    }

    /// Clears the block on a card and sends it straight back for testing.
    ///
    /// The history outlives the card list, so plenty of rows here have no card
    /// left to test. That is not a failure — the block is still lifted, and the
    /// row says so rather than appearing to do nothing.
    private func allowAgainAndTest(_ entry: CardLedgerEntry) {
        CardLedger.shared.forget(number: entry.number)
        reload()
        guard let card = vm.cards.first(where: { CardDigits.sameNumber($0.number, entry.number) }) else {
            showNotice("Allowed back in. That card is not in your library, so there was nothing to test.")
            return
        }
        vm.retestCard(card)
        showNotice("Allowed back in and sent for testing.")
    }

    private func showNotice(_ message: String) {
        noticeTask?.cancel()
        notice = message
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }

    private func attemptSummary(_ entry: CardLedgerEntry) -> String {
        var parts: [String] = []
        if entry.passes > 0 { parts.append("\(entry.passes) ok") }
        if entry.fails > 0 { parts.append("\(entry.fails) fail") }
        if entry.unclears > 0 { parts.append("\(entry.unclears) unclear") }
        return parts.isEmpty ? "" : parts.joined(separator: " \u{2022} ")
    }

    private func verdictBadge(_ verdict: CardLedgerVerdict) -> some View {
        HStack(spacing: 4) {
            Image(systemName: verdict.symbol)
            Text(verdict.label)
        }
        .font(.caption2.bold())
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tint(for: verdict).opacity(0.14), in: Capsule())
        .foregroundStyle(tint(for: verdict))
    }

    private func tint(for verdict: CardLedgerVerdict) -> Color {
        switch verdict {
        case .passed: .mint
        case .tokenised: .teal
        case .failed: .red
        case .declined: .pink
        case .unclear: .yellow
        }
    }

    /// Reads the ledger into local state.
    ///
    /// Copied out once rather than read through the store on every redraw: the
    /// history is the one store that only grows, and sorting a hundred thousand
    /// rows inside a body would be felt.
    private func reload() {
        entries = CardLedger.shared.entriesNewestFirst
        summary = CardLedger.shared.summary
    }
}
