import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Tests the payment path one piece at a time and names whichever piece gave way.
///
/// The point is the granularity. A single "it didn't work" sends you looking at
/// everything; a failed line at "a payment session opens" with the service's own
/// words beside it, the suspect named, and the same step's result on the phone's
/// own network sends you to one place.
///
/// The rows stay deliberately short. Everything a repair needs — every request,
/// every answer, in full — lives in the export rather than on a phone screen
/// nobody can read a JSON body on.
struct PayWayTroubleshootView: View {
    let vm: AutomationViewModel

    @State private var runner = PayWayTroubleshooter()
    @State private var didCopy = false
    @State private var report = ""
    /// The machine-readable half on its own, so the file share can send it
    /// without re-encoding the run every time the screen redraws.
    @State private var reportJSON = ""
    @State private var isSavingFile = false
    @State private var isShowingTrace = false
    /// The card-picking sheet for a proving payment.
    @State private var isChoosingProvingCard = false
    /// True while the one real payment is in flight.
    @State private var isProving = false

    var body: some View {
        List {
            summarySection
            checksSection
            proveSection
            if !runner.trace.isEmpty {
                traceSection
            }
            if runner.comparison.canBeForced && !runner.isRunning && !runner.isComparing {
                comparisonOfferSection
            }
            if !runner.checks.isEmpty && !runner.isRunning && !runner.isComparing {
                reportSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Troubleshoot PayWay")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { runBar }
        .animation(.snappy(duration: 0.25), value: runner.checks.count)
        .animation(.snappy(duration: 0.25), value: runner.isRunning)
        .animation(.snappy(duration: 0.25), value: runner.isComparing)
        .onChange(of: runner.lastRunAt) { _, _ in
            // Built once when a run lands rather than on every redraw: the
            // report carries every body in full and is not cheap. The JSON is
            // built first and handed to the prose report, so the encode that
            // dominates the cost happens once instead of twice.
            reportJSON = runner.reportJSON()
            report = runner.report(dataBlock: reportJSON)
        }
        .fileExporter(
            isPresented: $isSavingFile,
            document: CardExportDocument(text: report),
            contentType: .plainText,
            defaultFilename: runner.reportFileName
        ) { _ in
            isSavingFile = false
        }
        .sheet(isPresented: $isChoosingProvingCard) {
            WayProvingCardPicker(
                cards: vm.provingCandidates,
                onChoose: { card in
                    isChoosingProvingCard = false
                    prove(with: card)
                },
                onCancel: { isChoosingProvingCard = false }
            )
        }
    }

    // MARK: - Proving it for real

    /// The only thing on this screen that spends money, and the only thing
    /// that can answer the question the rest of it cannot.
    ///
    /// Every check above stops before the confirmation call — deliberately, so
    /// a diagnostic never charges anybody — which also means not one of them
    /// can show that a payment completes. This can, by making one.
    @ViewBuilder
    private var proveSection: some View {
        Section {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: runner.proof.isProven ? "checkmark.seal.fill" : "questionmark.circle.fill")
                    .font(.body)
                    .foregroundStyle(runner.proof.isProven ? .teal : .orange)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 4) {
                    Text(runner.proof.isProven ? "Proven" : "Never proven")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(runner.proof.isProven ? .teal : .orange)
                    Text(runner.proof.line)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 3)

            if isProving {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Paying — do not close the app")
                        .font(.subheadline.weight(.medium))
                }
            } else {
                Button {
                    isChoosingProvingCard = true
                } label: {
                    Label("Prove It For Real…", systemImage: "dollarsign.circle.fill")
                        .foregroundStyle(.red)
                }
                .disabled(vm.isRunning || vm.provingCandidates.isEmpty)
            }
        } header: {
            Text("Proof a payment can complete")
        } footer: {
            Text(
                vm.provingCandidates.isEmpty
                    ? "Add a card to the library and this can put one real payment through to prove the path works end to end."
                    : "This sends one real \(WayAmount.fifty.label) payment to the biller, the same way a run does. Real money leaves the account. A decline proves the path just as well as a receipt — either is a definite answer, which is the only thing that can prove a payment completes. It has no bearing on any card's result."
            )
        }
    }

    private func prove(with card: TestCard) {
        isProving = true
        vm.provePaymentCompletes(with: card) {
            isProving = false
            runner.refreshProof()
            report = ""
            reportJSON = ""
        }
    }

    // MARK: - Summary

    private var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: statusIcon)
                        .font(.title2)
                        .foregroundStyle(statusTint)
                        .symbolEffect(.pulse, isActive: runner.isRunning || runner.isComparing)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(runner.headline)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(statusTint)
                        Text(runner.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }

                if runner.isRunning || runner.isComparing {
                    ProgressView(value: runner.progress)
                        .tint(statusTint)
                } else if !runner.checks.isEmpty {
                    tallyRow
                }
            }
            .padding(.vertical, 4)
        } footer: {
            Text("The checks themselves pay nothing: they stop at the confirmation step, and the one call that could move money is never made by them. That is also their limit — stopping before the money boundary cannot prove a payment completes, which is what the last check and Prove It For Real are for. The sequence runs twice, so an intermittent fault can be told from a broken one.")
        }
    }

    private var tallyRow: some View {
        FlowLayout(spacing: 8, lineSpacing: 6) {
            tally(count: runner.passedCount, label: "passed", tint: .teal)
            if runner.failedCount > 0 {
                tally(count: runner.failedCount, label: "failed", tint: .red)
            }
            if runner.unreliableCount > 0 {
                tally(count: runner.unreliableCount, label: "flaky", tint: .orange)
            }
            if runner.unprovenCount > 0 {
                tally(count: runner.unprovenCount, label: "unproven", tint: .orange)
            }
            if runner.skippedCount > 0 {
                tally(count: runner.skippedCount, label: "not reached", tint: .secondary)
            }
        }
    }

    private func tally(count: Int, label: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Text("\(count)")
                .font(.subheadline.weight(.bold).monospacedDigit())
            Text(label)
                .font(.caption2)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(tint.opacity(0.12)))
    }

    private var statusIcon: String {
        if runner.isComparing { return "arrow.triangle.branch" }
        if runner.isRunning { return "circle.dotted" }
        guard !runner.checks.isEmpty else { return "stethoscope" }
        if runner.failedCount > 0 { return "xmark.octagon.fill" }
        if runner.unreliableCount > 0 { return "exclamationmark.triangle.fill" }
        if runner.unprovenCount > 0 { return "questionmark.circle.fill" }
        return runner.skippedCount > 0 ? "checkmark.circle" : "checkmark.seal.fill"
    }

    private var statusTint: Color {
        if runner.isRunning || runner.isComparing { return .teal }
        guard !runner.checks.isEmpty else { return .teal }
        if runner.failedCount > 0 { return .red }
        if runner.unreliableCount > 0 { return .orange }
        return runner.unprovenCount > 0 ? .orange : .teal
    }

    // MARK: - Checks

    private var checksSection: some View {
        Section("The payment path") {
            ForEach(PayWayCheckStep.allCases) { step in
                row(for: step)
            }
        }
    }

    // MARK: - Trace

    /// Everything the run said, unmerged.
    ///
    /// The rows above are two passes folded into one answer, which is what
    /// makes them readable and also what hides the fact that the passes
    /// differed. This is the raw sequence, and it is the first thing worth
    /// reading when every check looks fine and a payment still will not go
    /// through. Collapsed by default — it is long, and most runs never need it.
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
                                .font(.system(size: 11, design: line.level == .phase ? .default : .monospaced))
                                .foregroundStyle(traceTint(line.level))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.vertical, 4)
            } label: {
                Label("Trace — \(runner.trace.count) lines", systemImage: "text.alignleft")
                    .font(.subheadline)
            }
        } header: {
            Text("Everything it did")
        } footer: {
            Text("Each pass separately, before the two are merged into the results above, timed from the start of the run. This is where a step that passed slowly, or a pass that behaved differently from the other, becomes visible.")
        }
    }

    private func traceTint(_ level: WayTraceLine.Level) -> Color {
        switch level {
        case .note: .secondary
        case .phase: .primary
        case .warning: .orange
        case .failure: .red
        }
    }

    @ViewBuilder
    private func row(for step: PayWayCheckStep) -> some View {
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

                if let check, let change = check.change {
                    changedBadge(change)
                }

                if let check, let detail = check.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(detailTint(for: check))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(step.proves)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let check, let suspect = check.suspect {
                    Text("Suspect: \(suspect.label)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                if let check, let bypass = check.bypass, bypass.verdict != .notRun {
                    Text(bypass.line)
                        .font(.caption2)
                        .foregroundStyle(bypass.verdict == .passedOffRoute ? Color.orange : Color.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 3)
    }

    /// The one badge on a row: this answer is not the answer it gave last time.
    private func changedBadge(_ change: PayWayCheckChange) -> some View {
        let tint: Color = change.isRegression ? .orange : .teal
        return HStack(spacing: 4) {
            Image(systemName: change.isRegression ? "arrow.down.right.circle.fill" : "arrow.up.right.circle.fill")
            Text(change.isRegression ? "was passing" : "changed")
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.14)))
    }

    private func detailTint(for check: PayWayCheck) -> Color {
        switch check.state {
        case .failed: .red
        case .unreliable: .orange
        // Amber, deliberately apart from both a pass and a failure: a gap in
        // what has been shown is not a fault, and must not read as one.
        case .unproven: .orange
        case .passed, .skipped: .secondary
        }
    }

    @ViewBuilder
    private func icon(for check: PayWayCheck?) -> some View {
        if let check {
            switch check.state {
            case .passed:
                Image(systemName: "checkmark.circle.fill")
                    .font(.body)
                    .foregroundStyle(.teal)
            case .failed:
                Image(systemName: "xmark.circle.fill")
                    .font(.body)
                    .foregroundStyle(.red)
            case .unreliable:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.body)
                    .foregroundStyle(.orange)
            case .unproven:
                Image(systemName: "questionmark.circle.fill")
                    .font(.body)
                    .foregroundStyle(.orange)
            case .skipped:
                Image(systemName: "minus.circle")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        } else if runner.isRunning {
            ProgressView()
                .controlSize(.small)
        } else {
            Image(systemName: "circle.dotted")
                .font(.body)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - The comparison that did not happen

    /// Strict says traffic never touches the phone's own network. The
    /// comparison needs exactly that, so it asks rather than quietly deciding
    /// the promise was less important than the diagnosis. The same offer stands
    /// when a comparison was started and then stopped.
    private var comparisonOfferSection: some View {
        let wasRefused = runner.comparison == .refusedByStrict
        return Section {
            Button {
                runner.runComparisonAnyway()
            } label: {
                Label(
                    wasRefused ? "Compare on the Phone's Network Anyway" : "Run the Comparison Again",
                    systemImage: "arrow.triangle.branch"
                )
            }
            .tint(.orange)
        } header: {
            Text(wasRefused ? "The comparison Strict blocked" : "The comparison that was stopped")
        } footer: {
            Text(
                wasRefused
                    ? "Running the failed steps on the phone's own network is what tells you whether the route or the biller is at fault. Strict forbids that network, so it was not done without asking. This sends the test card's details step only — no payment, and nothing that could move money."
                    : "The comparison was stopped before it could answer, so nothing was compared. Running it again tests the failed steps on the phone's own network — the test card's details step only, no payment."
            )
        }
    }

    // MARK: - Report

    private var reportSection: some View {
        Section {
            Button {
                UIPasteboard.general.string = currentReport()
                didCopy = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } label: {
                Label(didCopy ? "Copied" : "Copy Full Report", systemImage: didCopy ? "checkmark" : "doc.on.doc")
            }

            ShareLink(item: currentReport()) {
                Label("Share Full Report", systemImage: "square.and.arrow.up")
            }

            // The data block on its own, as a real `.json` attachment. Text
            // pasted into a message is what a person reads; a typed file is
            // what a repair tool opens, and at this size it is also the only
            // form that reliably arrives whole.
            ShareLink(
                item: jsonFile,
                preview: SharePreview(jsonFile.fileName)
            ) {
                Label("Share the Data as a JSON File", systemImage: "curlybraces.square")
            }

            Button {
                report = currentReport()
                isSavingFile = true
            } label: {
                Label("Save Report as a File", systemImage: "doc.badge.arrow.up")
            }
        } header: {
            Text("The report")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Plain English first, then the trace of everything the run did, then every request and answer in full for a repair tool to read. The JSON file carries the data block alone, typed and whole. The card number, the security code, the cardholder and the session token are removed before anything leaves this screen.")
                if let last = runner.lastRunAt {
                    Text("Last checked \(last.formatted(DateFormatting.mediumDateTime)).")
                }
                if runner.history.count > 1 {
                    Text("The last \(runner.history.count) runs are remembered, so a check that stops passing says when it last worked.")
                }
            }
        }
    }

    /// The report text, built once per run and reused.
    private func currentReport() -> String {
        report.isEmpty ? runner.report() : report
    }

    /// The data block as a shareable file.
    private var jsonFile: PayWayReportFile {
        PayWayReportFile(
            name: runner.reportFileName,
            json: reportJSON.isEmpty ? runner.reportJSON() : reportJSON
        )
    }

    // MARK: - Run bar

    private var runBar: some View {
        Button {
            if runner.isRunning || runner.isComparing {
                runner.stop()
            } else {
                didCopy = false
                report = ""
                reportJSON = ""
                runner.run()
            }
        } label: {
            Label(
                runner.isRunning || runner.isComparing ? "Stop" : "Run the Checks",
                systemImage: runner.isRunning || runner.isComparing ? "stop.fill" : "play.fill"
            )
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
        .tint(runner.isRunning || runner.isComparing ? .red : .teal)
        .sensoryFeedback(.impact(weight: .medium), trigger: runner.isRunning)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.bar)
    }
}
