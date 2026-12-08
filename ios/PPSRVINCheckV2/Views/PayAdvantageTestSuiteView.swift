import SwiftUI
import UIKit

/// Runs the Pay Advantage suite from inside the app and shows what it found.
///
/// The written test files cannot be executed on this machine, so this is the
/// only place the payment code is ever actually run against its own rules — and
/// unlike a test file, it can be run against the live gateway by whoever owns
/// the account, on the phone, at the moment it matters.
struct PayAdvantageTestSuiteView: View {
    @State private var runner = PayAdvantageTestSuiteRunner()
    @State private var expanded: Set<String> = []
    @State private var didCopy = false

    var body: some View {
        List {
            summarySection
            scopeSection
            if !runner.results.isEmpty {
                ForEach(PayAdvantageSuiteGroup.allCases) { group in
                    resultsSection(for: group)
                }
                reportSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("API Test Suite")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { runBar }
        .animation(.snappy(duration: 0.25), value: runner.results.count)
        .animation(.snappy(duration: 0.25), value: runner.isRunning)
    }

    // MARK: - Summary

    private var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: statusIcon)
                        .font(.title2)
                        .foregroundStyle(statusTint)
                        .symbolEffect(.pulse, isActive: runner.isRunning)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(statusHeadline)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(statusTint)
                        Text(statusDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }

                if runner.isRunning {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: runner.progress)
                            .tint(statusTint)
                        Text(runner.currentTitle ?? "Starting…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else if !runner.results.isEmpty {
                    tallyRow
                }
            }
            .padding(.vertical, 4)
        } footer: {
            Text("Every check names what it proves and why it matters. Nothing here touches your own cards or money history — the suite uses the published sandbox numbers and its own references.")
        }
    }

    private var tallyRow: some View {
        HStack(spacing: 8) {
            tally(count: runner.results.filter { $0.state.isPass }.count, label: "passed", tint: MoneyTint.captured)
            tally(count: runner.results.filter { $0.state.isFailure }.count, label: "failed", tint: MoneyTint.declined)
            tally(count: runner.results.filter { $0.state.isSkip }.count, label: "skipped", tint: .secondary)
            Spacer(minLength: 0)
        }
    }

    private func tally(count: Int, label: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Text("\(count)")
                .font(.subheadline.weight(.bold).monospacedDigit())
            Text(label)
                .font(.caption2)
        }
        .foregroundStyle(count == 0 && label != "passed" ? Color.secondary : tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule().fill((count == 0 && label != "passed" ? Color.secondary : tint).opacity(0.12))
        )
    }

    private var statusIcon: String {
        if runner.isRunning { return "circle.dotted" }
        guard let report = runner.report else { return "testtube.2" }
        if report.failed > 0 { return "xmark.octagon.fill" }
        return report.skipped > 0 ? "checkmark.circle" : "checkmark.seal.fill"
    }

    private var statusTint: Color {
        if runner.isRunning { return .teal }
        guard let report = runner.report else { return .teal }
        if report.failed > 0 { return MoneyTint.declined }
        return MoneyTint.captured
    }

    private var statusHeadline: String {
        if runner.isRunning {
            return "Running \(runner.completedCount) of \(runner.plannedCount)"
        }
        guard let report = runner.report else { return "Ready to run" }
        return report.headline
    }

    private var statusDetail: String {
        if let report = runner.report, !runner.isRunning {
            return "\(PayAdvantageStore.hostLabel(report.host)) · customer "
                + "\(report.customerCode.isEmpty ? "not set" : report.customerCode) · "
                + String(format: "%.1fs", report.duration)
        }
        let host = PayAdvantageStore.hostLabel(PayAdvantageStore.baseURL)
        let customer = PayAdvantageStore.customerCode
        return "\(host) · customer \(customer.isEmpty ? "not set" : customer)"
    }

    // MARK: - Scope

    private var scopeSection: some View {
        Section {
            ForEach(visibleSuiteGroups, id: \.id) { group in
                Button {
                    runner.toggle(group)
                } label: {
                    HStack(alignment: .top, spacing: 11) {
                        Image(systemName: runner.selectedGroups.contains(group)
                              ? "checkmark.circle.fill"
                              : "circle")
                            .font(.title3)
                            .foregroundStyle(runner.selectedGroups.contains(group)
                                             ? tint(for: group)
                                             : Color.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Image(systemName: group.icon)
                                    .font(.caption)
                                    .foregroundStyle(tint(for: group))
                                Text(group.rawValue)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                if group.movesMoney {
                                    Text("MOVES MONEY")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(MoneyTint.declined)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule().fill(MoneyTint.declined.opacity(0.14))
                                        )
                                }
                            }
                            Text(group.blurb)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(runner.isRunning)
            }
            .sensoryFeedback(.selection, trigger: runner.selectedGroups)
        } header: {
            Text("What to run")
        } footer: {
            Text(scopeFooter)
        }
    }

    /// Live money only in DEBUG builds pointed at the sandbox host.
    private var visibleSuiteGroups: [PayAdvantageSuiteGroup] {
        PayAdvantageSuiteGroup.allCases.filter { group in
            guard group == .money else { return true }
            #if DEBUG
            return PayAdvantageStore.isSandbox(PayAdvantageStore.baseURL)
            #else
            return false
            #endif
        }
    }

    private var scopeFooter: String {
        if runner.willMoveMoney {
            return "Live money genuinely holds, captures and charges against "
                + "\(PayAdvantageStore.hostLabel(PayAdvantageStore.baseURL)). Any hold it opens is released "
                + "before the run ends, but anything it charges stays charged — there is no refund."
        }
        if runner.willTouchTheNetwork {
            return "Nothing selected will move money. Live cards store the published test numbers at a zero amount."
        }
        return "Nothing selected touches the network. These run in well under a second."
    }

    private func tint(for group: PayAdvantageSuiteGroup) -> Color {
        switch group {
        case .reading: .teal
        case .requests: .indigo
        case .connection: .blue
        case .cards: .mint
        case .money: MoneyTint.declined
        }
    }

    // MARK: - Results

    @ViewBuilder
    private func resultsSection(for group: PayAdvantageSuiteGroup) -> some View {
        let rows = runner.results(in: group)
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    resultRow(row)
                }
            } header: {
                HStack(spacing: 6) {
                    Image(systemName: group.icon)
                    Text(group.rawValue)
                    Spacer(minLength: 0)
                    let failures = rows.filter { $0.state.isFailure }.count
                    if failures > 0 {
                        Text("\(failures) failed")
                            .foregroundStyle(MoneyTint.declined)
                    }
                }
            }
        }
    }

    private func resultRow(_ row: PayAdvantageCheckResult) -> some View {
        let isOpen = expanded.contains(row.id)
        return Button {
            withAnimation(.snappy(duration: 0.22)) {
                if isOpen { expanded.remove(row.id) } else { expanded.insert(row.id) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: row.state.icon)
                        .font(.footnote)
                        .foregroundStyle(tint(for: row.state))
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.check.title)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if row.duration >= 0.5 {
                            Text(String(format: "%.1fs", row.duration))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }

                // A failure always shows its complaint, open or not: burying the
                // one thing that went wrong behind a tap is how it gets missed.
                if let detail = row.state.detail, row.state.isFailure || isOpen {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(row.state.isFailure ? MoneyTint.declined : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 24)
                }

                if isOpen {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(row.check.matters)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(Array(row.evidence.enumerated()), id: \.offset) { _, note in
                            HStack(alignment: .top, spacing: 5) {
                                Text("·")
                                Text(note)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.leading, 24)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(.vertical, 3)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func tint(for state: PayAdvantageCheckState) -> Color {
        switch state {
        case .passed: MoneyTint.captured
        case .failed: MoneyTint.declined
        case .skipped: .secondary
        }
    }

    // MARK: - Report

    @ViewBuilder
    private var reportSection: some View {
        if let report = runner.report {
            Section {
                Button {
                    UIPasteboard.general.string = report.plainText()
                    didCopy = true
                } label: {
                    Label(
                        didCopy ? "Copied" : "Copy Full Report",
                        systemImage: didCopy ? "checkmark" : "doc.on.doc"
                    )
                }
                .sensoryFeedback(.success, trigger: didCopy)
            } footer: {
                Text("The report names every check, its verdict and what the service actually said. It contains no card numbers and no security codes.")
            }
        }
    }

    // MARK: - Run bar

    private var runBar: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                if runner.isRunning {
                    runner.cancel()
                } else {
                    expanded = []
                    didCopy = false
                    runner.start()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: runner.isRunning ? "stop.fill" : "play.fill")
                    Text(runButtonTitle)
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(runner.isRunning ? MoneyTint.declined : (runner.willMoveMoney ? MoneyTint.held : .teal))
            .disabled(runner.selectedGroups.isEmpty)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .sensoryFeedback(.impact(weight: .medium), trigger: runner.isRunning)
        }
        .background(.bar)
    }

    private var runButtonTitle: String {
        if runner.isRunning { return "Stop" }
        if runner.selectedGroups.isEmpty { return "Nothing Selected" }
        let count = runner.selectedGroups.count
        return "Run \(count) Group\(count == 1 ? "" : "s")"
    }
}
