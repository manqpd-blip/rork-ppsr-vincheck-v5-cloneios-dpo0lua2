import SwiftUI
import UIKit

/// The payoff screen for a finished $Pay run.
///
/// The thing a payment run never had: it used to finish and show nothing at
/// all, so the only way to learn what had happened to somebody's money was to
/// read back through a run log. Built as a sibling of the tokenise summary so
/// the two feel like the same app — but led by a different number, because a
/// payment run is asked "how much left the account", and that is the one figure
/// nobody may be vague about.
struct WayRunSummarySheet: View {
    let summary: WayRunSummary
    let vm: AutomationViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var didCopyReport = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    headline
                    if let reason = summary.abortReason {
                        abortNotice(reason)
                    }
                    breakdown
                    if vm.isDoubleChecking || vm.lastDoubleCheckTally?.didAnything == true {
                        doubleCheckCard
                    }
                    if summary.hasUnresolved {
                        unresolvedNotice
                    }
                    if !summary.causes.isEmpty {
                        causesList
                    }
                    if !summary.lines.isEmpty {
                        cardList
                    }
                    resultNote
                    actions
                }
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(summary.stoppedEarly ? "Run Stopped" : "PayWay Complete")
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
    }

    // MARK: - Headline

    /// Money first. A count of cards says nothing about what was spent, and
    /// what was spent is the only number that cannot be worked out again later
    /// from anything else on this screen.
    private var headline: some View {
        VStack(spacing: 4) {
            Text(summary.headlineAmountLabel)
                .font(.system(size: 56, weight: .bold, design: .rounded))
                .foregroundStyle(headlineTint)
                .contentTransition(.numericText())
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(summary.headlineCaption)
                .font(.caption)
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(summary.leadsWithAtRisk ? MoneyTint.unclear : .secondary)
            Text(subhead)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
        }
        .padding(.top, 12)
    }

    /// Amber when the figure on show is money nobody can account for, so the
    /// biggest number on the screen can never be mistaken for a settled one.
    private var headlineTint: Color {
        if summary.leadsWithAtRisk { return MoneyTint.unclear }
        return summary.spent > 0 ? .teal : .secondary
    }

    private var subhead: String {
        var parts = ["\(summary.paid) of \(summary.total) paid"]
        // Both figures whenever either is non-zero. A run with a confirmed
        // spend and an unclear payment beside it has two numbers that matter,
        // and showing only the first understates what may have left.
        if summary.atRisk > 0 && summary.spent > 0 {
            parts.append("\(summary.atRiskLabel) unconfirmed")
        }
        if !summary.amountEach.isEmpty {
            parts.append("$\(summary.amountEach) asked for each")
        }
        return parts.joined(separator: " \u{2022} ")
    }

    // MARK: - Setup problem

    private func abortNotice(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("The run stopped itself", systemImage: "exclamationmark.octagon.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(MoneyTint.declined)
            Text(reason)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Neither route reached the biller, so no card was judged on it. Every card left is exactly as it was.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            MoneyTint.declined.opacity(0.1),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(MoneyTint.declined.opacity(0.3), lineWidth: 0.75)
        )
    }

    // MARK: - Breakdown

    private var breakdown: some View {
        VStack(spacing: 0) {
            segmentRow("Paid", summary.paid, "checkmark.seal.fill", .teal)
            segmentRow("Declined", summary.declined, "xmark.octagon.fill", .red)
            segmentRow("Unclear", summary.undetermined, "questionmark.circle.fill", .yellow)
            segmentRow("Nothing sent", summary.failed, "exclamationmark.triangle.fill", .orange, isLast: true)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16))
    }

    private func segmentRow(
        _ label: String,
        _ count: Int,
        _ icon: String,
        _ color: Color,
        isLast: Bool = false
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 26)
            Text(label)
                .font(.body.weight(.medium))
            Spacer()
            Text("\(count)")
                .font(.system(.body, design: .rounded).weight(.bold))
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) {
            if !isLast {
                Divider().padding(.leading, 56)
            }
        }
    }

    // MARK: - Tokenise confirmation

    /// What the zero-dollar tokenise test made of the declined payments in this
    /// run. Paid payments are already final and need no confirmation.
    private var doubleCheckCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tokenise Confirmation")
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
                        icon: "checkmark.shield.fill",
                        color: .teal,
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
            return "Confirming declined payments with the tokenise test, one at a time."
        }
        guard let tally = vm.lastDoubleCheckTally else { return "" }
        let checked = tally.checked
        return "\(checked) declined payment\(checked == 1 ? "" : "s") checked against the bank at a zero amount. Cards the bank accepts go to Needs PayWay Verify."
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

    // MARK: - Money that cannot be accounted for

    /// The one thing on this screen that needs somebody to do something.
    private var unresolvedNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                "\(summary.atRiskLabel) cannot be accounted for",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.subheadline.weight(.bold))
            .foregroundStyle(MoneyTint.unclear)

            Text(unresolvedExplanation)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(summary.unresolvedReferences.filter { !$0.isEmpty }, id: \.self) { reference in
                Button {
                    UIPasteboard.general.string = reference
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    HStack(spacing: 6) {
                        Text(reference)
                            .font(.system(.subheadline, design: .monospaced, weight: .bold))
                        Image(systemName: "doc.on.doc")
                            .font(.caption2)
                    }
                    .foregroundStyle(MoneyTint.unclear)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            MoneyTint.unclear.opacity(0.1),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(MoneyTint.unclear.opacity(0.3), lineWidth: 0.75)
        )
    }

    /// What to do about money that cannot be accounted for.
    ///
    /// Worded from whether a reference actually exists, rather than assuming
    /// one does: telling somebody to quote a reference that was never recorded
    /// sends them to the biller with nothing to say.
    private var unresolvedExplanation: String {
        let count = summary.undetermined
        let one = count == 1
        let opening = "\(count) payment\(one ? "" : "s") never came back with a verdict. "
            + "\(one ? "It" : "They") may have gone through — "
        guard summary.unresolvedReferences.contains(where: { !$0.isEmpty }) else {
            return opening
                + "and no reference was recorded, so ask the biller about payments of "
                + "\(summary.atRiskLabel) around this time before paying \(one ? "that card" : "those cards") again."
        }
        return opening
            + "quote \(one ? "this reference" : "these references") to the biller before paying "
            + "\(one ? "that card" : "those cards") again."
    }

    // MARK: - Causes

    /// Grouped by cause rather than listed one by one.
    ///
    /// Five failures with one cause is a single repair; five failures with five
    /// causes is a different morning entirely, and that distinction is
    /// invisible in a list of five rows.
    private var causesList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "stethoscope")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("What went wrong")
                        .font(.subheadline.weight(.bold))
                    Text("Grouped by cause, commonest first")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                ForEach(Array(summary.causes.enumerated()), id: \.offset) { index, cause in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("\(cause.count)\u{00D7}")
                                .font(.system(.subheadline, design: .rounded, weight: .bold))
                                .foregroundStyle(.orange)
                            Text(cause.kind.label)
                                .font(.subheadline.weight(.medium))
                            Spacer(minLength: 0)
                        }
                        if let suspect = cause.kind.suspect {
                            Text("Suspect: \(suspect.label)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(cause.kind.nextAction)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    if index < summary.causes.count - 1 {
                        Divider().padding(.leading, 14)
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 16))
        }
    }

    // MARK: - Every card

    private var cardList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "list.number")
                    .font(.title2)
                    .foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Every card, in order")
                        .font(.subheadline.weight(.bold))
                    Text("With the reference the biller knows it by")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                ForEach(Array(summary.lines.enumerated()), id: \.offset) { index, line in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            WayOutcomeBadge(outcome: line.outcome)
                            Text(line.number)
                                .font(.system(.caption, design: .monospaced, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            Spacer(minLength: 6)
                            Text("$\(line.amount)")
                                .font(.system(.caption, design: .monospaced, weight: .bold))
                                .foregroundStyle(WayOutcomeStyle.color(for: line.outcome))
                        }
                        HStack(spacing: 6) {
                            if let route = line.route {
                                WayRouteBadge(route: route)
                            }
                            Text(line.reference.isEmpty ? "No reference recorded" : "Ref \(line.reference)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    if index < summary.lines.count - 1 {
                        Divider().padding(.leading, 14)
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 16))
        }
    }

    // MARK: - The rule

    /// Said on the screen, not only in the report. This is the sheet somebody
    /// reads straight after a run, which is exactly when the temptation to
    /// treat a decline as a dead card is strongest.
    private var resultNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .font(.footnote)
                .foregroundStyle(.tertiary)
            Text(WayPaymentRecord.resultDisclaimer)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Actions

    private var actions: some View {
        VStack(spacing: 10) {
            NavigationLink {
                WayResultsView(vm: vm)
            } label: {
                Label("View All Payments", systemImage: "list.bullet.clipboard")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(.teal)

            Button {
                UIPasteboard.general.string = WayReportBuilder.report(for: summary)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy) { didCopyReport = true }
            } label: {
                Label(
                    didCopyReport ? "Report copied" : "Copy the report",
                    systemImage: didCopyReport ? "checkmark" : "doc.on.doc"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .tint(didCopyReport ? .green : .secondary)
        }
    }
}
