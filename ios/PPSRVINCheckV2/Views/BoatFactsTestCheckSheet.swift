import SwiftUI

/// The "Run Test Check" sheet on the BoatFacts results screen.
///
/// One card, one marked proving attempt, and everything the attempt did on
/// the page, live: the fill verdicts, the pre-submit re-check, the press and
/// the wording the result page was read against. The point is not the report
/// bought — it is seeing the fill path and the approval detection work before
/// a real run trusts them, and exporting the whole flow for correction when
/// they do not.
///
/// Three states: a card picker before anything runs, the live watch with the
/// trace while the run is on, and the kept trace with the record and a
/// "Run Another" once it has settled.
struct BoatFactsTestCheckSheet: View {
    let vm: AutomationViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var searchTerm: String = ""
    @State private var chosenCard: TestCard?

    private var isRunning: Bool { vm.isBoatFactsRun }

    /// True once a test check has run this session and its trace is kept.
    private var hasFinishedCheck: Bool {
        !isRunning && vm.boatFactsTestCheckCard != nil
    }

    private var pickerCards: [TestCard] {
        let term = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return vm.cards }
                let lowered = term.lowercased()
        let digitsOnly = CardDigits.plain(term)
        return vm.provingCandidates.filter {
            $0.displayNumber.lowercased().contains(lowered)
                || (!digitsOnly.isEmpty && CardDigits.plain($0.number).contains(digitsOnly))
                || $0.brand.rawValue.lowercased().contains(lowered)
                || $0.status.rawValue.lowercased().contains(lowered)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isRunning {
                    liveView
                } else if hasFinishedCheck {
                    finishedView
                } else if let chosenCard {
                    BoatFactsProvingConfirmStep(
                        card: chosenCard,
                        onConfirm: {
                            let card = chosenCard
                            self.chosenCard = nil
                            vm.startBoatFactsTestCheck(on: card)
                        },
                        onBack: {
                            self.chosenCard = nil
                        }
                    )
                } else {
                    picker
                }
            }
            .navigationTitle(chosenCard != nil && !isRunning && !hasFinishedCheck ? "Confirm Real Check" : "BoatFacts Test Check")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
                }
            }
        }
    }

    // MARK: - Picker

    private var picker: some View {
        List {
            Section {
                ForEach(pickerCards) { card in
                    Button {
                        chosenCard = card
                    } label: {
                        pickerRow(card)
                    }
                }
            } header: {
                Text("Select a card (\(pickerCards.count))")
            } footer: {
                Text(
                    "One card, one \(BoatFactsRunner.amountLabel) report, marked as a proving run. "
                        + "Every fill and the verdict reading are traced; the card's status is never touched."
                )
            }
        }
        .listStyle(.insetGrouped)
        .searchable(
            text: $searchTerm,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Brand or number"
        )
    }

    private func pickerRow(_ card: TestCard) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sailboat")
                .font(.subheadline)
                .foregroundStyle(.teal)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(card.brand.rawValue) \(card.displayNumber)")
                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text("Exp \(card.formattedExpiry) · \(card.status.rawValue.capitalized)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Live

    private var liveView: some View {
        VStack(spacing: 12) {
            // Headless runs say so rather than showing a page they will not
            // photograph.
            if vm.boatFactsHeadless {
                Label("Headless run — the page is driven invisibly. Turn headful on from the mode bar or Settings to watch it.", systemImage: "eye.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal)
            } else {
                BoatFactsWatchView(vm: vm)
                    .padding(.horizontal)
            }

            traceList

            HStack(spacing: 10) {
                ShareLink(item: flowLogFile, preview: SharePreview(flowLogFile.fileName)) {
                    Label("Export Log", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                    vm.stopQueue()
                } label: {
                    Label("Stop", systemImage: "stop.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
    }

    // MARK: - Finished

    private var finishedView: some View {
        VStack(spacing: 12) {
            if let record = vm.boatFactsRunRecords.first {
                resultBanner(record)
                    .padding(.horizontal)
            }

            traceList

            HStack(spacing: 10) {
                ShareLink(item: flowLogFile, preview: SharePreview(flowLogFile.fileName)) {
                    Label("Export Log", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    vm.resetBoatFactsTestCheck()
                } label: {
                    Label("Run Another", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
    }

    private func resultBanner(_ record: BoatFactsRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "sailboat.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.teal)
                Text("Test check — \(record.outcome.rawValue.capitalized)")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if record.isProvingRun {
                    Text("proving")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.teal)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.teal.opacity(0.15)))
                }
            }
            Text("Hull \(record.hin) · ref \(record.reference) · \(BoatFactsRunner.amountLabel)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let detail = record.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("The card's status was not touched — only a PPSR check decides that.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    // MARK: - Trace list

    /// The whole trace, newest at the bottom, following itself as lines land.
    private var traceList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(vm.boatFactsTrace) { line in
                        traceRow(line)
                            .id(line.id)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(.systemGroupedBackground))
            .defaultScrollAnchor(.bottom)
            .onChange(of: vm.boatFactsTrace.count) { _, count in
                guard count > 0, let last = vm.boatFactsTrace.last else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    private func traceRow(_ line: WayTraceLine) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("+\(line.atMs)ms")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 62, alignment: .trailing)
            Text(line.text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(tint(line.level))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func tint(_ level: WayTraceLine.Level) -> Color {
        switch level {
        case .note: .secondary
        case .phase: .primary
        case .warning: .orange
        case .failure: .red
        }
    }

    /// The exportable whole flow, built when the share sheet renders. A
    /// report meant for refinement carries the record, the page trace and
    /// the run log in one readable text file.
    private var flowLogFile: BoatFactsFlowLogFile {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        return BoatFactsFlowLogFile(
            name: "boatfacts-flow-\(stamp.string(from: Date()))",
            text: vm.makeBoatFactsFlowReport()
        )
    }
}
