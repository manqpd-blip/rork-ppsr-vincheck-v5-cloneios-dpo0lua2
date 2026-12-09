import SwiftUI
import UniformTypeIdentifiers

/// The payoff screen for a finished run.
///
/// This replaces a system alert that stacked four numbers on separate lines behind
/// a single OK button, and dead-ended: the working cards it had just found were
/// two taps away in another tab.
struct BatchResultSheet: View {
    let result: BatchResult
    let previous: BatchResult?
    @Bindable var vm: AutomationViewModel
    var onViewFailures: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var animateChart = false
    @State private var didCopy = false
    @State private var isExporting = false

    private var segments: [ResultSegment] {
        [
            ResultSegment(label: "Alive", count: result.working, color: .green, icon: "checkmark.seal.fill"),
            ResultSegment(label: "Dead", count: result.dead, color: .red, icon: "xmark.octagon.fill"),
            ResultSegment(label: "Requeued", count: result.requeued, color: .orange, icon: "arrow.uturn.backward"),
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    donut
                    breakdown
                    if result.hasMeasuredSummary {
                        runSummary
                    }
                    if vm.isDoubleChecking || vm.lastDoubleCheckTally?.didAnything == true {
                        doubleCheckCard
                    }
                    if vm.hasParkedWork {
                        checkpointCard
                    }
                    if let comparison = comparisonText {
                        comparisonCard(comparison)
                    }
                    actions
                }
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.large])
        .presentationContentInteraction(.scrolls)
        .task {
            withAnimation(.spring(response: 0.9, dampingFraction: 0.75).delay(0.15)) {
                animateChart = true
            }
        }
        .sensoryFeedback(.success, trigger: animateChart)
    }

    // MARK: - Donut

    private var donut: some View {
        ZStack {
            ForEach(Array(donutSlices.enumerated()), id: \.offset) { index, slice in
                Circle()
                    .trim(from: animateChart ? slice.start : 0, to: animateChart ? slice.end : 0)
                    .stroke(
                        slice.color.gradient,
                        style: StrokeStyle(lineWidth: 26, lineCap: .butt)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(
                        .spring(response: 0.9, dampingFraction: 0.78).delay(Double(index) * 0.12),
                        value: animateChart
                    )
            }

            Circle()
                .stroke(Color(.tertiarySystemGroupedBackground), lineWidth: 26)
                .opacity(result.total == 0 ? 1 : 0)

            VStack(spacing: 2) {
                Text("\(result.alivePercentage)")
                    .font(.system(size: 62, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                    .foregroundStyle(.green)
                Text("percent alive")
                    .font(.caption)
                    .textCase(.uppercase)
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
                Text("\(result.working) of \(result.total)")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
            }
        }
        .frame(height: 220)
        .padding(.top, 12)
    }

    private struct DonutSlice {
        let start: CGFloat
        let end: CGFloat
        let color: Color
    }

    private var donutSlices: [DonutSlice] {
        guard result.total > 0 else { return [] }
        var slices: [DonutSlice] = []
        var cursor: CGFloat = 0
        for segment in segments where segment.count > 0 {
            let fraction = CGFloat(segment.count) / CGFloat(result.total)
            slices.append(DonutSlice(start: cursor, end: cursor + fraction, color: segment.color))
            cursor += fraction
        }
        return slices
    }

    // MARK: - Breakdown

    private var breakdown: some View {
        VStack(spacing: 0) {
            ForEach(Array(segments.enumerated()), id: \.element.label) { index, segment in
                HStack(spacing: 14) {
                    Image(systemName: segment.icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(segment.color)
                        .frame(width: 26)

                    Text(segment.label)
                        .font(.body.weight(.medium))

                    Spacer()

                    Text("\(segment.count)")
                        .font(.system(.body, design: .rounded).weight(.bold))
                        .contentTransition(.numericText())

                    Text(result.total > 0 ? "\(Int(Double(segment.count) / Double(result.total) * 100))%" : "0%")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                if index < segments.count - 1 {
                    Divider().padding(.leading, 56)
                }
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16))
    }

    // MARK: - The second opinion

    /// What the payment service made of the fails this run produced.
    ///
    /// Sits under the breakdown rather than inside it, because these numbers are
    /// about the *dead* slice above and nothing else: how many of those fails were
    /// questioned, and how many did not survive the question.
    @ViewBuilder
    private var doubleCheckCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Second Opinion")
                        .font(.subheadline.weight(.bold))
                    Text(doubleCheckCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if vm.isDoubleChecking {
                    ProgressView().tint(.orange)
                }
            }

            if let tally = vm.lastDoubleCheckTally, tally.didAnything {
                VStack(spacing: 0) {
                    doubleCheckRow(
                        icon: "arrow.uturn.backward.circle.fill",
                        color: .orange,
                        label: "Contradicted by the bank",
                        count: tally.revived
                    )
                    Divider().padding(.leading, 40)
                    doubleCheckRow(
                        icon: "xmark.octagon.fill",
                        color: .red,
                        label: "Confirmed by the bank",
                        count: tally.confirmed
                    )
                    if tally.unclear > 0 {
                        Divider().padding(.leading, 40)
                        doubleCheckRow(
                            icon: "questionmark.circle.fill",
                            color: .secondary,
                            label: "Could not be told either way",
                            count: tally.unclear
                        )
                    }
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.orange.opacity(0.3), lineWidth: 1)
        )
    }

    private var doubleCheckCaption: String {
        if vm.isDoubleChecking {
            return "Confirming this run's results with the tokenise test, one at a time."
        }
        guard let tally = vm.lastDoubleCheckTally else { return "" }
        let checked = tally.checked
        return "\(checked) result\(checked == 1 ? "" : "s") checked against the bank at a zero amount. Contradicted fails go to Needs PayWay Verify."
    }

    private func doubleCheckRow(icon: String, color: Color, label: String, count: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 22)
            Text(label)
                .font(.subheadline)
            Spacer(minLength: 0)
            Text("\(count)")
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .contentTransition(.numericText())
        }
        .padding(.vertical, 9)
    }

    // MARK: - Checkpoint

    /// A wave has landed and the rest of the run is waiting on a decision.
    ///
    /// Above the comparison and the actions, because it is the only thing here that
    /// is a question rather than a report. Sitting under "copy your working cards"
    /// it would be read after the sheet had already been dismissed.
    private var checkpointCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: vm.resumeSymbolName)
                    .font(.title2)
                    .foregroundStyle(.indigo)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.resumeHeadline)
                        .font(.subheadline.weight(.bold))
                    Text(vm.resumeDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            if result.stoppedEarly {
                // How the wave that just stopped actually ended: what landed and
                // what was cut off, because those are the two numbers a person
                // who pressed Stop wants to see before pressing Resume.
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(.green)
                    Text("\(result.total) finished")
                    if result.cutOff > 0 {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Image(systemName: "bolt.slash")
                            .foregroundStyle(.orange)
                        Text("\(result.cutOff) cut off")
                    }
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button {
                    dismiss()
                    vm.continueNextWave()
                } label: {
                    Label(vm.parkedWorkWasStopped ? "Resume" : "Continue now", systemImage: "play.fill")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .foregroundStyle(.white)
                        .background(Color.indigo, in: .rect(cornerRadius: 12))
                }
                .buttonStyle(PressableButtonStyle())

                Button {
                    dismiss()
                } label: {
                    Text("Later")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .foregroundStyle(.indigo)
                        .background(Color.indigo.opacity(0.14), in: .rect(cornerRadius: 12))
                }
                .buttonStyle(PressableButtonStyle())
            }

            Text(vm.parkedWorkWasStopped
                 ? "Later keeps your place. Resume carries on in the same order, under the same wave, even after you close the app."
                 : "Later keeps your place. The dashboard will offer to carry on, even after you close the app.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.indigo.opacity(0.35), lineWidth: 1)
        )
    }

    private var sheetTitle: String {
        if result.stoppedEarly { return result.cutOff > 0 ? "Run Cut Off" : "Run Stopped" }
        if vm.hasParkedWork, let caption = vm.waveCaption {
            // "Wave 3 of 9" names the wave *about to run*, so the one that just
            // landed is the one before it.
            return caption.replacingOccurrences(of: "Wave \(vm.currentWave + 1)", with: "Wave \(vm.currentWave)")
        }
        return "Run Complete"
    }

    // MARK: - Run summary

    /// The measured half of the scoreboard: timings, routes and the server's
    /// own responses, so a slow run has a reason and a fallback run has a fix.
    private var runSummary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "gauge.with.needle")
                    .font(.title2)
                    .foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Run Health")
                        .font(.subheadline.weight(.bold))
                    Text("Measured, not guessed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            if let median = result.medianSeconds, let slowest = result.slowestSeconds {
                HStack(spacing: 10) {
                    summaryStat(value: String(format: "%.1fs", median), label: "median")
                    summaryStat(value: String(format: "%.1fs", slowest), label: "slowest")
                    Spacer(minLength: 0)
                }
            }

            HStack(spacing: 10) {
                summaryStat(value: "\(result.preferredCount)", label: "chosen route", tint: .pine)
                summaryStat(value: "\(result.fallbackCount)", label: "fallback", tint: .amber)
                summaryStat(value: "\(result.ambiguousSubmits)", label: "ambiguous submits", tint: .amber)
                Spacer(minLength: 0)
            }

            let notable = notableCategories
            if !notable.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 5) {
                    ForEach(notable, id: \.self) { item in
                        Text(item)
                            .font(.system(.caption2, design: .monospaced, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
            }

            if result.fallbackCount > 0 {
                Button {
                    dismiss()
                    vm.requeueFallbackAttempts()
                } label: {
                    Label("Requeue \(result.fallbackCount) fallback attempt\(result.fallbackCount == 1 ? "" : "s")", systemImage: "arrow.triangle.branch")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundStyle(.orange)
                        .background(Color.orange.opacity(0.14), in: .rect(cornerRadius: 12))
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16))
    }

    /// Server-side states worth flagging, as "label · count" chips.
    private var notableCategories: [String] {
        let labels = [
            ("rateLimited", "rate-limited"),
            ("challengeRequired", "challenge"),
            ("forbiddenAccess", "refused"),
            ("maintenance", "maintenance"),
            ("serverError", "server error"),
            ("changedForm", "changed form"),
        ]
        return labels.compactMap { raw, label in
            guard let count = result.categoryCounts[raw], count > 0 else { return nil }
            return "\(label) · \(count)"
        }
    }

    private func summaryStat(value: String, label: String, tint: RunSummaryTint = .grey) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(.body, design: .rounded).weight(.bold))
                .foregroundStyle(tint.color)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private enum RunSummaryTint {
        case pine, amber, grey

        var color: Color {
            switch self {
            case .pine: .green
            case .amber: .orange
            case .grey: .primary
            }
        }
    }

    // MARK: - Comparison

    private var comparisonText: (delta: Int, detail: String)? {
        guard let previous, previous.total > 0 else { return nil }
        let delta = result.alivePercentage - previous.alivePercentage
        let detail = "Previous run: \(previous.working)/\(previous.total) alive (\(previous.alivePercentage)%)"
        return (delta, detail)
    }

    private func comparisonCard(_ comparison: (delta: Int, detail: String)) -> some View {
        let improving = comparison.delta > 0
        let flat = comparison.delta == 0

        // Written as an explicit `Color` because a ternary mixing `.secondary`
        // with `.green`/`.orange` makes the compiler resolve the whole expression
        // as `HierarchicalShapeStyle`, which the concrete colours do not match.
        let trendColor: Color = flat ? .secondary : (improving ? .green : .orange)

        return HStack(spacing: 14) {
            Image(systemName: flat ? "equal.circle.fill" : (improving ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill"))
                .font(.title2)
                .foregroundStyle(trendColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(flat ? "Same hit rate as last run" : "\(improving ? "Up" : "Down") \(abs(comparison.delta)) points")
                    .font(.subheadline.weight(.semibold))
                Text(comparison.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16))
    }

    // MARK: - Actions

    private var actions: some View {
        VStack(spacing: 10) {
            // Clipboard/export dump the full Working library (the post-run handoff),
            // so the label must use that count — not this wave's newly-alive tally.
            let workingLibraryCount = vm.workingCards.count
            if workingLibraryCount > 0 {
                Button {
                    UIPasteboard.general.string = vm.exportWorkingCards()
                    CopiedCardActivityController.shared.copiedSomethingElse()
                    didCopy = true
                } label: {
                    Label(
                        didCopy
                            ? "Copied \(workingLibraryCount) card\(workingLibraryCount == 1 ? "" : "s")"
                            : "Copy \(workingLibraryCount) working card\(workingLibraryCount == 1 ? "" : "s")",
                        systemImage: didCopy ? "checkmark" : "doc.on.doc.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.green)
                .sensoryFeedback(.success, trigger: didCopy)

                Button {
                    isExporting = true
                } label: {
                    Label("Export working cards to a file", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            if result.requeued > 0 {
                Button {
                    dismiss()
                    vm.requeueUncertainCards()
                } label: {
                    Label("Retry \(result.requeued) requeued card\(result.requeued == 1 ? "" : "s")", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .tint(.orange)
            }

            if result.dead > 0 {
                Button {
                    dismiss()
                    onViewFailures()
                } label: {
                    Label("Review \(result.dead) failure\(result.dead == 1 ? "" : "s")", systemImage: "list.bullet.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .tint(.red)
            }
        }
        .fileExporter(
            isPresented: $isExporting,
            document: CardExportDocument(text: vm.exportWorkingCards()),
            contentType: .plainText,
            defaultFilename: "working-cards"
        ) { _ in
            isExporting = false
        }
    }
}

private struct ResultSegment {
    let label: String
    let count: Int
    let color: Color
    let icon: String
}
