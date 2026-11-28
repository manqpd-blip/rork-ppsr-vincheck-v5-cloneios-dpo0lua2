import SwiftUI
import UniformTypeIdentifiers

/// Tests the BoatFacts path one piece at a time (no charge), and lets the user
/// select a card to run a real $15.00 end-to-end BoatFacts check with live watch
/// and exportable trace.
struct BoatFactsTroubleshootView: View {
    let vm: AutomationViewModel

    @State private var runner = BoatFactsTroubleshooter()
    @State private var isShowingTrace = false
    @State private var isShowingProvingTrace = true
    @State private var isChoosingProvingCard = false
    @State private var isProving = false
    /// The exportable report, built once when a run lands rather than on
    /// every redraw.
    @State private var report = ""
    @State private var isSavingFile = false

    var body: some View {
        List {
            summarySection
            proveSection
            if isProving || vm.isBoatFactsRun || (!vm.boatFactsTrace.isEmpty && vm.boatFactsTestCheckCard != nil) {
                provingLiveOrResultSection
            }
            checksSection
            if !runner.trace.isEmpty {
                traceSection
            }
            if !runner.checks.isEmpty && !runner.isRunning {
                reportSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Troubleshoot BoatFacts")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { runBar }
        .animation(.snappy(duration: 0.25), value: runner.checks.count)
        .animation(.snappy(duration: 0.25), value: runner.isRunning)
        .animation(.snappy(duration: 0.25), value: vm.isBoatFactsRun)
        .onAppear {
            runner.refreshProof()
        }
        .onChange(of: runner.lastRunAt) { _, _ in
            report = runner.reportText()
        }
        .onChange(of: vm.boatFactsRecords.count) { _, _ in
            runner.refreshProof()
        }
        .sheet(isPresented: $isChoosingProvingCard) {
            BoatFactsProvingCardPicker(
                cards: vm.provingCandidates,
                onChoose: { card in
                    isChoosingProvingCard = false
                    prove(with: card)
                },
                onCancel: {
                    isChoosingProvingCard = false
                }
            )
        }
        .fileExporter(
            isPresented: $isSavingFile,
            document: CardExportDocument(text: report),
            contentType: .plainText,
            defaultFilename: runner.reportFileName
        ) { _ in
            isSavingFile = false
        }
    }

    // MARK: - Proving end-to-end with a selected card

    @ViewBuilder
    private var proveSection: some View {
        Section {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: runner.proof.isProven ? "checkmark.seal.fill" : "questionmark.circle.fill")
                    .font(.body)
                    .foregroundStyle(runner.proof.isProven ? .teal : .orange)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 4) {
                    Text(runner.proof.isProven ? "End-to-end proven" : "Never proven end to end")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(runner.proof.isProven ? .teal : .orange)
                        .lineLimit(1)
                    Text(runner.proof.line)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 3)

            if isProving || vm.isBoatFactsRun {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(vm.boatFactsPhase.isEmpty ? "Running BoatFacts check — do not close the app" : vm.boatFactsPhase)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Button("Stop", role: .destructive) {
                        vm.stopQueue()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
            } else {
                Button {
                    isChoosingProvingCard = true
                } label: {
                    Label("Select a Card to Run Real Test…", systemImage: "creditcard.and.123")
                        .foregroundStyle(.red)
                }
                .disabled(vm.isRunning || runner.isRunning || vm.provingCandidates.isEmpty)
            }
        } header: {
            Text("End-to-end BoatFacts run (select a card)")
        } footer: {
            Text(
                vm.provingCandidates.isEmpty
                    ? "Import or paste a card first, then select a card here to run one real \(BoatFactsRunner.amountLabel) BoatFacts hull report end to end."
                    : "Select any card from your library to run one genuine \(BoatFactsRunner.amountLabel) BoatFacts hull report end to end. Real money is charged if approved; a bank decline proves completion just as conclusively. The selected card's status is left untouched."
            )
        }
    }

    @ViewBuilder
    private var provingLiveOrResultSection: some View {
        Section {
            if vm.isBoatFactsRun && vm.boatFactsHeadless {
                Label("Headless run — the page is driven invisibly. Turn headful on from the mode bar or Settings to watch it.", systemImage: "eye.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.vertical, 4)
            } else if vm.isBoatFactsRun {
                BoatFactsWatchView(vm: vm)
                    .padding(.vertical, 4)
            } else if let record = vm.boatFactsRunRecords.first {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "sailboat.fill")
                            .foregroundStyle(.teal)
                        Text("Last E2E test — \(record.outcome.rawValue.capitalized)")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(BoatFactsRunner.amountLabel)
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text("\(record.brand) \(record.number) · Hull \(record.hin) · ref \(record.reference)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if let detail = record.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }

            if !vm.boatFactsTrace.isEmpty {
                DisclosureGroup(isExpanded: $isShowingProvingTrace) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(vm.boatFactsTrace) { line in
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
                    }
                    .padding(.vertical, 4)
                } label: {
                    Label("E2E Run Trace — \(vm.boatFactsTrace.count) lines", systemImage: "list.bullet.rectangle")
                        .font(.subheadline)
                }
            }

            if !vm.isBoatFactsRun, !vm.boatFactsTrace.isEmpty {
                ShareLink(item: flowLogFile, preview: SharePreview(flowLogFile.fileName)) {
                    Label("Export E2E Flow Report", systemImage: "square.and.arrow.up")
                }
            }
        } header: {
            Text(vm.isBoatFactsRun ? "Live BoatFacts E2E watch" : "Latest E2E run result")
        }
    }

    private var flowLogFile: BoatFactsFlowLogFile {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        return BoatFactsFlowLogFile(
            name: "boatfacts-flow-\(stamp.string(from: Date()))",
            text: vm.makeBoatFactsFlowReport()
        )
    }

    private func prove(with card: TestCard) {
        isProving = true
        vm.proveBoatFactsCompletes(with: card) {
            isProving = false
            runner.refreshProof()
            report = runner.reportText()
        }
    }

    // MARK: - Summary

    private var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(runner.headline)
                    .font(.headline)
                    .contentTransition(.opacity)
                Text(runner.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !runner.isRunning, runner.checks.isEmpty {
                    Label(
                        vm.isRunning
                            ? "Wait for the active run to finish before starting the non-charging diagnostic checks."
                            : "The 7 diagnostic checks below use test values and never press submit. To test a real end-to-end submission, select a card in the section below.",
                        systemImage: "info.circle"
                    )
                    .font(.caption2)
                    .foregroundStyle(.teal)
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Checks

    private var checksSection: some View {
        Section("The hull-report path (dry-run checks)") {
            ForEach(BoatFactsTroubleshooter.Step.allCases, id: \.self) { step in
                row(for: step)
            }
        }
    }

    @ViewBuilder
    private func row(for step: BoatFactsTroubleshooter.Step) -> some View {
        let check = runner.checks.first { $0.step == step }
        HStack(alignment: .top, spacing: 11) {
            icon(for: check)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(step.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(check == nil && !runner.isRunning ? .secondary : .primary)
                    Spacer(minLength: 6)
                    if let check, check.milliseconds > 0 {
                        Text("\(check.milliseconds)ms")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                if let check {
                    Text(check.detail)
                        .font(.caption)
                        .foregroundStyle(check.state == .failed ? .orange : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if check.state == .failed {
                        Text(check.step.meaning)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if runner.isRunning {
                    Text("Waiting…")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func icon(for check: BoatFactsTroubleshooter.Check?) -> some View {
        switch check?.state {
        case .passed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.teal)
        case .failed:
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(.red)
        case .skipped:
            Image(systemName: "pause.circle")
                .foregroundStyle(.secondary)
        case nil:
            Image(systemName: "circle.dashed")
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Trace

    private var traceSection: some View {
        Section {
            DisclosureGroup(isExpanded: $isShowingTrace) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(runner.trace) { line in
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
                }
                .padding(.vertical, 4)
            } label: {
                Label("Dry-Run Trace — \(runner.trace.count) lines", systemImage: "text.alignleft")
                    .font(.subheadline)
            }
        } header: {
            Text("Everything the dry-run did")
        } footer: {
            Text("Timed from the start of the dry-run diagnostic. A fill that answered slowly, or a page that behaved differently from the check's verdict, is visible here first.")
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

    // MARK: - Report

    private var reportSection: some View {
        Section {
            Button {
                report = runner.reportText()
                isSavingFile = true
            } label: {
                Label("Save the Diagnostic Report as a File", systemImage: "doc.badge.arrow.up")
            }
        } header: {
            Text("For the repair")
        } footer: {
            Text("Every check's verdict, completion proof, and the dry-run trace — enough to inspect selectors and wording without spending on another report.")
        }
    }

    // MARK: - Run bar

    private var runBar: some View {
        HStack(spacing: 12) {
            if runner.isRunning {
                ProgressView().controlSize(.small)
                Text(runner.currentTitle ?? "Checking…")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(role: .destructive) {
                    runner.stop()
                } label: {
                    Label("Stop", systemImage: "stop.circle.fill")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    runner.run()
                } label: {
                    Label(runner.checks.isEmpty ? "Run Dry Checks" : "Run Dry Checks Again", systemImage: "stethoscope")
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.isRunning)

                Button {
                    isChoosingProvingCard = true
                } label: {
                    Label("Select a Card", systemImage: "creditcard")
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .buttonStyle(.bordered)
                .disabled(vm.isRunning || vm.provingCandidates.isEmpty)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
