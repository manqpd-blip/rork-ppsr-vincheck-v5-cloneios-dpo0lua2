import SwiftUI

/// The payoff screen for a finished tokenisation run.
///
/// Its own sheet rather than a restyling of the PPSR result sheet: the
/// questions a tokenisation run leaves are different — which cards came back
/// stored, and what account code each one earned.
struct TokenisationSummarySheet: View {
    let summary: TokenisationSummary
    let vm: AutomationViewModel

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    headline
                    if let reason = summary.abortReason {
                        abortNotice(reason)
                    }
                    breakdown
                    moneyFootprint
                    if !summary.storedCards.isEmpty {
                        storedList
                    }
                    actions
                }
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(summary.stoppedEarly ? "Run Stopped" : "Tokenisation Complete")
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

    // MARK: - Setup problem

    /// Why the run stopped itself, said once and plainly.
    ///
    /// A refused request is never a card's fault, so it is reported here as a
    /// setup problem rather than smeared across the breakdown as a pile of
    /// declines that no bank ever issued.
    private func abortNotice(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("The run stopped itself", systemImage: "exclamationmark.octagon.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(MoneyTint.declined)
            Text(reason)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("The payment service refused the request itself, so no card was judged on it. Every card left is exactly as it was.")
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

    // MARK: - Headline

    private var headline: some View {
        VStack(spacing: 4) {
            Text("\(summary.stored)")
                .font(.system(size: 64, weight: .bold, design: .rounded))
                .foregroundStyle(.mint)
                .contentTransition(.numericText())
            Text("cards stored")
                .font(.caption)
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(.secondary)
            Text("\(summary.total) tried \u{2022} zero amount, nothing charged")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding(.top, 12)
    }

    // MARK: - Breakdown

    private var breakdown: some View {
        VStack(spacing: 0) {
            segmentRow("Stored", summary.stored, "checkmark.seal.fill", .mint)
            segmentRow("Declined", summary.declined, "xmark.octagon.fill", .red)
            segmentRow("Failed", summary.failed, "exclamationmark.triangle.fill", .orange)
            segmentRow("Unclear", summary.undetermined, "questionmark.circle.fill", .yellow)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16))
    }

    private func segmentRow(_ label: String, _ count: Int, _ icon: String, _ color: Color) -> some View {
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
            if label != "Unclear" {
                Divider().padding(.leading, 56)
            }
        }
    }

    // MARK: - Money

    /// What this app has moved, counted apart from what it has stored.
    ///
    /// Two separate questions that used to share one number: storing a card
    /// charges nothing, so a run's card count says nothing at all about whether
    /// any money left anybody's account. Only shown once there is money to
    /// report, so a pure tokenisation run stays as quiet as it should be.
    @ViewBuilder
    private var moneyFootprint: some View {
        let ledger = MoneyLedger.shared
        let moved = ledger.totalMoved
        let held = ledger.totalHeld
        if moved > 0 || held > 0 {
            VStack(spacing: 0) {
                if moved > 0 {
                    moneyRow(
                        "Money moved",
                        MoneyAmount.display(moved),
                        "arrow.down.circle.fill",
                        MoneyTint.captured,
                        hasDivider: held > 0
                    )
                }
                if held > 0 {
                    moneyRow(
                        "Money held",
                        MoneyAmount.display(held),
                        "pause.circle.fill",
                        MoneyTint.held,
                        hasDivider: false
                    )
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 16))
        }
    }

    private func moneyRow(
        _ label: String,
        _ amount: String,
        _ icon: String,
        _ color: Color,
        hasDivider: Bool
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 26)
            Text(label)
                .font(.body.weight(.medium))
            Spacer()
            Text(amount)
                .font(.system(.body, design: .monospaced).weight(.bold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) {
            if hasDivider {
                Divider().padding(.leading, 56)
            }
        }
    }

    // MARK: - Stored cards

    private var storedList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "list.number")
                    .font(.title2)
                    .foregroundStyle(.mint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stored Cards")
                        .font(.subheadline.weight(.bold))
                    Text("The code each card is stored under")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                ForEach(Array(summary.storedCards.enumerated()), id: \.offset) { index, line in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.number)
                                .font(.system(.caption, design: .monospaced, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Text(line.brand)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(line.accountCode.isEmpty ? "\u{2014}" : line.accountCode)
                            .font(.system(.caption, design: .monospaced, weight: .bold))
                            .foregroundStyle(.mint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    if index < summary.storedCards.count - 1 {
                        Divider().padding(.leading, 14)
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 16))
        }
    }

    // MARK: - Actions

    private var actions: some View {
        VStack(spacing: 10) {
            NavigationLink {
                TokeniseResultsView(vm: vm)
            } label: {
                Label("View All Results", systemImage: "list.bullet.clipboard")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(.teal)

            if summary.undetermined > 0 {
                NavigationLink {
                    TokeniseResultsView(vm: vm)
                } label: {
                    Label(
                        "\(summary.undetermined) unclear \u{2014} check \(summary.undetermined == 1 ? "its" : "their") status",
                        systemImage: "arrow.clockwise.circle"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .tint(.orange)
            }
        }
    }
}
