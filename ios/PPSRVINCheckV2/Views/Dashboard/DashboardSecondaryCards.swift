import SwiftUI
import UIKit

/// Secondary dashboard cards: rate, intelligence, counts, recent, last run.
struct DashboardSecondaryCards: View {
    @Bindable var vm: AutomationViewModel
    @Binding var showCopiedToast: Bool
    @Binding var toastTask: Task<Void, Never>?

    var body: some View {
        if !vm.batchHistory.isEmpty {
            validRateCard
        } else if let result = vm.lastBatchResult, !vm.isRunning {
            lastRunCard(result)
        }

        intelligenceCard

        countsRow

        if !vm.recentlyTestedCards.isEmpty {
            recentlyTestedSection
        }
    }

    private var validRateCard: some View {
        let trend = vm.validRateTrend
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(trend.latest?.validPercent ?? 0)%")
                    .font(.system(size: 42, weight: .heavy, design: .rounded))
                    .contentTransition(.numericText())
                    .foregroundStyle(rateColor(trend.latest?.validRate ?? 0))

                VStack(alignment: .leading, spacing: 1) {
                    Text("valid, last batch")
                        .font(.subheadline.weight(.semibold))
                    Text(lastBatchEvidence(trend))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                if let delta = trend.delta {
                    deltaChip(delta)
                }
            }

            if trend.hasEnoughForATrend {
                rateBars(trend)
            }

            HStack(spacing: 6) {
                Image(systemName: "chart.line.flattrend.xyaxis")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("\(trend.rollingPercent)% across the last \(trend.rollingSample.formatted()) settled check\(trend.rollingSample == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
    }

    private func lastBatchEvidence(_ trend: ValidRateTrend) -> String {
        guard let latest = trend.latest else { return "no runs yet" }
        var text = "\(latest.passed) of \(latest.conclusive) settled"
        if latest.requeued > 0 { text += " · \(latest.requeued) requeued" }
        return text
    }

    private func deltaChip(_ delta: Int) -> some View {
        let rising = delta > 0
        let flat = delta == 0
        let tint: Color = flat ? .secondary : (rising ? .green : .red)
        return HStack(spacing: 3) {
            Image(systemName: flat ? "equal" : (rising ? "arrow.up.right" : "arrow.down.right"))
                .font(.system(size: 9, weight: .bold))
            Text(flat ? "same" : "\(abs(delta)) pt")
                .font(.caption2.weight(.bold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(tint.opacity(0.12), in: Capsule())
        .accessibilityLabel(flat ? "Same as the previous batch" : "\(abs(delta)) points \(rising ? "up" : "down") on the previous batch")
    }

    /// The last few runs as bars, oldest on the left.
    ///
    /// Heights are computed from the rate directly rather than measured, because a
    /// `GeometryReader` here would be a measurement inside a scroll view for the
    /// sake of eight rectangles.
    private func rateBars(_ trend: ValidRateTrend) -> some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(trend.chronological) { record in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(rateColor(record.validRate).opacity(record.id == trend.latest?.id ? 1 : 0.4))
                    .frame(height: max(3, CGFloat(record.validRate) * 34))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 34, alignment: .bottom)
        .accessibilityLabel("Valid rate over the last \(trend.records.count) runs")
        .accessibilityValue(trend.chronological.map { "\($0.validPercent) percent" }.joined(separator: ", "))
    }

    private func rateColor(_ rate: Double) -> Color {
        if rate >= 0.25 { return .green }
        if rate >= 0.10 { return ConsoleTheme.process }
        if rate > 0 { return .orange }
        return .secondary
    }

    // MARK: - What is actually working

    /// Which BINs and which banks are earning their searches, and which are not.
    ///
    /// Every rate carries the count it was built on, and a group with fewer than
    /// four settled checks is never allowed to lead: 100% off two cards is the
    /// single most misleading number this screen could show.
    @ViewBuilder
    private var intelligenceCard: some View {
        let report = vm.cardIntelligence
        let bestBins = CardIntelligence.best(report.bins)
        let worstBins = CardIntelligence.worst(report.bins)
        let bestBanks = CardIntelligence.best(report.banks)

        if !bestBins.isEmpty || !worstBins.isEmpty || !bestBanks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    Image(systemName: "scope")
                        .font(.subheadline)
                        .foregroundStyle(ConsoleTheme.process)
                    Text("What Is Working")
                        .font(.headline)
                    Spacer(minLength: 0)
                }

                if !bestBins.isEmpty {
                    cohortGroup("Best BINs", cohorts: bestBins, facet: .bin, tint: ConsoleTheme.success)
                }
                if !bestBanks.isEmpty {
                    cohortGroup("Best banks", cohorts: bestBanks, facet: .bank, tint: ConsoleTheme.success)
                }
                if !worstBins.isEmpty, worstBins.first?.rate ?? 1 < 0.5 {
                    cohortGroup("Worth skipping", cohorts: worstBins, facet: .bin, tint: ConsoleTheme.danger)
                }

                Text("Rates count checks that settled. Anything under \(CardIntelligence.minimumSample) settled checks is left out of the ranking — it is not enough to act on.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
        }
    }

    private func cohortGroup(
        _ title: String,
        cohorts: [CardCohort],
        facet: CardFilterFacet,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .heavy))
                .tracking(0.7)
                .foregroundStyle(.tertiary)

            ForEach(cohorts) { cohort in
                Button {
                    vm.openCardList(filteredBy: cohort.value, facet: facet)
                } label: {
                    cohortRow(cohort, tint: tint)
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }

    private func cohortRow(_ cohort: CardCohort, tint: Color) -> some View {
        HStack(spacing: 10) {
            Text("\(cohort.percent)%")
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: 42, alignment: .leading)
                .monospacedDigit()

            VStack(alignment: .leading, spacing: 1) {
                Text(cohort.value)
                    .font(.system(.subheadline, design: cohort.value.allSatisfy(\.isNumber) ? .monospaced : .default))
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(cohort.evidence)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if !cohort.brand.isEmpty {
                Text(cohort.brand)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
            }

            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(.tertiarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
        .contentShape(.rect)
        .accessibilityLabel("\(cohort.value), \(cohort.percent) percent, \(cohort.evidence)")
        .accessibilityHint("Opens the card list narrowed to this.")
    }

    // MARK: - Recently tested

    /// The last handful of verdicts, newest first.
    ///
    /// Ordered on the last attempt that *settled* something rather than the last
    /// attempt of any kind, so a card requeued four times since its verdict does not
    /// keep climbing back to the top of a list of results.
    private var recentlyTestedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.subheadline)
                    .foregroundStyle(ConsoleTheme.process)
                Text("Recently Tested")
                    .font(.headline)
                Spacer(minLength: 0)
                Text("\(vm.settledCardCount)")
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(ConsoleTheme.process.opacity(0.12))
                    .clipShape(Capsule())
                    .foregroundStyle(ConsoleTheme.process)
            }

            // Already bounded to the handful the front page wants, so this does not
            // build a row per card on a list that can be thousands long.
            ForEach(vm.recentlyTestedCards) { card in
                NavigationLink(value: CardRoute(card.id)) {
                    RecentResultRow(vm: vm, card: card)
                }
                .buttonStyle(.plain)
            }
        }
    }
    private var countsRow: some View {
        HStack(spacing: 10) {
            Button {
                copyAllWorkingCards()
            } label: {
                countTile(
                    value: vm.workingCards.count,
                    label: vm.workingCards.count == 1 ? "Working" : "Working",
                    tint: ConsoleTheme.success,
                    footnote: vm.workingCards.isEmpty ? "none yet" : "tap to copy",
                    icon: "checkmark.seal.fill"
                )
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(vm.workingCards.isEmpty)
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                    vm.openOneTapList()
                }
            )
            .accessibilityLabel("\(vm.workingCards.count) working cards")
            .accessibilityHint("Tap to copy every working card. Press and hold to open the one tap list.")

            Button {
                vm.openDeadCardsList()
            } label: {
                countTile(
                    value: vm.deadCards.count,
                    label: "Dead",
                    tint: ConsoleTheme.danger,
                    footnote: vm.deadCards.isEmpty ? "none" : "open list",
                    icon: "xmark.octagon.fill"
                )
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(vm.deadCards.isEmpty)
            .accessibilityLabel("\(vm.deadCards.count) dead cards")
            .accessibilityHint("Opens the Cards tab filtered to Dead")

            if !vm.needsPayWayVerifyCards.isEmpty {
                Button {
                    vm.openVerifyList()
                } label: {
                    countTile(
                        value: vm.needsPayWayVerifyCards.count,
                        label: "Verify",
                        tint: ConsoleTheme.warning,
                        footnote: "open list",
                        icon: "checkmark.shield"
                    )
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("\(vm.needsPayWayVerifyCards.count) cards needing PayWay Verify")
                .accessibilityHint("Opens the Working tab on the Verify segment")
            } else {
                countTile(
                    value: vm.cards.count,
                    label: "Total",
                    tint: .secondary,
                    footnote: "in the app",
                    icon: "creditcard.fill"
                )
            }
        }
    }

    private func countTile(
        value: Int,
        label: String,
        tint: Color,
        footnote: String,
        icon: String
    ) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tint)

            Text("\(value)")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .contentTransition(.numericText())
                .animation(.spring(response: 0.4, dampingFraction: 0.75), value: value)
                .foregroundStyle(.primary)

            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)

            Text(footnote)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 14))
        .contentShape(.rect)
    }

    private func copyAllWorkingCards() {
        guard !vm.workingCards.isEmpty else { return }
        UIPasteboard.general.string = vm.exportWorkingCards()
        CopiedCardActivityController.shared.copiedSomethingElse()
        vm.log("Copied \(vm.workingCards.count) working cards to the clipboard from the dashboard", level: .success)
        toastTask?.cancel()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
            showCopiedToast = true
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation { showCopiedToast = false }
        }
    }
    private func lastRunCard(_ result: BatchResult) -> some View {
        Button {
            vm.showBatchResultSheet = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .stroke(Color(.tertiarySystemGroupedBackground), lineWidth: 6)
                    Circle()
                        .trim(from: 0, to: result.total > 0 ? CGFloat(result.working) / CGFloat(result.total) : 0)
                        .stroke(.green.gradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(result.alivePercentage)%")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                }
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 2) {
                    Text(result.stoppedEarly ? "Last run — stopped early" : "Last run complete")
                        .font(.subheadline.weight(.semibold))
                    Text("\(result.working) alive · \(result.dead) dead · \(result.requeued) requeued")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }


}

struct RecentResultRow: View {
    let vm: AutomationViewModel
    let card: TestCard

    /// What the last finished register attempt concluded — not the card's queue
    /// state, which a requeue resets while the verdict behind this row still stands.
    private var verdict: Bool? { card.lastConclusiveVerdict }

    private var tint: Color {
        switch verdict {
        case .some(true): .green
        case .some(false): .red
        case .none: .secondary
        }
    }

    private var verdictIcon: String {
        switch verdict {
        case .some(true): "checkmark"
        case .some(false): "xmark"
        case .none: "minus"
        }
    }

    private var verdictText: String {
        switch verdict {
        case .some(true): "Alive"
        case .some(false): "Dead"
        case .none: "No verdict"
        }
    }

    var body: some View {
        let hasBinBadge = BINCompatibilityStore.shared.badgeLabel(for: card.binPrefix) != nil
        let hasMetaRow = hasBinBadge || card.lastConclusiveAt != nil || card.requeueCount > 0

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.14))
                        .frame(width: 36, height: 36)
                    Image(systemName: verdictIcon)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verdictText)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(tint)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Text(card.brand.rawValue)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(card.displayNumber)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Spacer(minLength: 6)

                CardActionButtons(vm: vm, card: card)

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            if hasMetaRow {
                FlowLayout(spacing: 8, lineSpacing: 4) {
                    BINIncompatibilityBadge(bin: card.binPrefix)

                    if let settled = card.lastConclusiveAt {
                        Text(CardAge.text(since: settled))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    if card.requeueCount > 0 {
                        Text("\(card.requeueCount) requeued")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(ConsoleTheme.warning)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }

            CardOutcomeBadgeRow(card: card, vm: vm)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 10))
    }
}

/// Gives every primary control a physical press response.
