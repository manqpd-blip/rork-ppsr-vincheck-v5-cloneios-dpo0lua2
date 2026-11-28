import SwiftUI
import UIKit

/// Proof, on demand, that the encrypted route holds up under repetition.
///
/// The value here is the failure case: a route that breaks one cycle in thirty
/// is invisible in normal use and catastrophic during a run. This makes that
/// kind of intermittence visible, and names which step gave way.
struct DNSStressTestView: View {
    @State private var network = NetworkController.shared
    @State private var tester = DNSStressTester()
    @State private var cycleCount: Int = 24
    @State private var didCopy = false

    private static let cycleChoices: [Int] = [12, 24, 60, 120]

    var body: some View {
        List {
            summarySection
            if let reason = tester.blockedReason {
                blockedSection(reason)
            }
            if !tester.cycles.isEmpty {
                cyclesSection
                reportSection
            } else if !tester.isRunning {
                explanationSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("DNS Stress Test")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { runBar }
        .animation(.snappy(duration: 0.25), value: tester.cycles.count)
        .animation(.snappy(duration: 0.25), value: tester.isRunning)
    }

    // MARK: - Summary

    private var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: statusIcon)
                        .font(.title2)
                        .foregroundStyle(statusTint)
                        .symbolEffect(.pulse, isActive: tester.isRunning)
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

                if tester.isRunning {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: tester.progress)
                            .tint(statusTint)
                        Text("Cycle \(min(tester.completedCount + 1, tester.plannedCount)) of \(tester.plannedCount)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                } else if !tester.cycles.isEmpty {
                    tallyRow
                }
            }
            .padding(.vertical, 4)
        } footer: {
            Text("Each cycle looks a name up through your resolver, then opens a real connection through the app's own local route. Nothing is sent anywhere and no page is loaded.")
        }
    }

    private var tallyRow: some View {
        HStack(spacing: 8) {
            tally(count: tester.passedCount, label: "passed", tint: .green)
            tally(count: tester.failedCount, label: "failed", tint: .red)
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
        .foregroundStyle(count == 0 && label == "failed" ? Color.secondary : tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule().fill((count == 0 && label == "failed" ? Color.secondary : tint).opacity(0.12))
        )
    }

    private var statusIcon: String {
        if tester.isRunning { return "circle.dotted" }
        guard let verdict = tester.verdict else { return "waveform.path.ecg" }
        return verdict.isClean ? "checkmark.seal.fill" : "xmark.octagon.fill"
    }

    private var statusTint: Color {
        if tester.isRunning { return .teal }
        guard let verdict = tester.verdict else { return .teal }
        return verdict.isClean ? .green : .red
    }

    private var statusHeadline: String {
        if tester.isRunning { return "Running \(tester.completedCount) of \(tester.plannedCount)" }
        guard let verdict = tester.verdict else { return "Ready to run" }
        return verdict.headline
    }

    private var statusDetail: String {
        if tester.isRunning { return "Rotating one-piece, split and byte-by-byte deliveries through the route." }
        guard let verdict = tester.verdict else {
            return "Runs the encrypted route end to end, repeatedly, in the delivery shapes that used to crash the app."
        }
        return verdict.advice
    }

    // MARK: - Sections

    private func blockedSection(_ reason: String) -> some View {
        Section {
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
        }
    }

    private var explanationSection: some View {
        Section("What this proves") {
            explanationRow(
                icon: "lock.shield",
                title: "The lookup really is encrypted",
                detail: network.dnsRotates
                    ? "Every cycle asks a random enabled resolver over HTTPS, the way Rotate does, and rotates through four different hostnames so a cached answer cannot stand in for a working one."
                    : "Every cycle asks \(network.dnsResolver.name) over HTTPS, and rotates through four different hostnames so a cached answer cannot stand in for a working one."
            )
            explanationRow(
                icon: "scissors",
                title: "Split deliveries are handled",
                detail: "One cycle in three delivers the handshake in two pieces — the exact shape that crashed the app — and one in three delivers it a single byte at a time."
            )
            explanationRow(
                icon: "arrow.triangle.branch",
                title: "The whole path, not just the lookup",
                detail: "Each cycle opens a real connection through the app's local route to the resolved address, so a route that resolves but cannot carry traffic still fails here."
            )
        }
    }

    private func explanationRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.body)
                .foregroundStyle(.teal)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    private var cyclesSection: some View {
        Section("Cycles") {
            ForEach(tester.cycles.reversed()) { cycle in
                cycleRow(cycle)
            }
        }
    }

    private func cycleRow(_ cycle: DNSStressTester.Cycle) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: cycle.isPass ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.body)
                .foregroundStyle(cycle.isPass ? .green : .red)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("\(cycle.index)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(cycle.headline)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                }
                if let detail = cycle.detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    patternChip(cycle.pattern)
                    if cycle.totalMs > 0 {
                        Text("\(cycle.totalMs)ms")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func patternChip(_ pattern: SocksWritePattern) -> some View {
        Text(pattern.title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.teal)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.teal.opacity(0.12)))
    }

    private var reportSection: some View {
        Section {
            Button {
                UIPasteboard.general.string = tester.report()
                didCopy = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } label: {
                Label(didCopy ? "Copied" : "Copy Full Report", systemImage: didCopy ? "checkmark" : "doc.on.doc")
            }
            .disabled(tester.isRunning)
        }
    }

    // MARK: - Run bar

    private var runBar: some View {
        VStack(spacing: 10) {
            if !tester.isRunning {
                Picker("Cycles", selection: $cycleCount) {
                    ForEach(Self.cycleChoices, id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
                .pickerStyle(.segmented)
            }

            Button {
                if tester.isRunning {
                    tester.stop()
                } else {
                    didCopy = false
                    tester.start(cycles: cycleCount, network: network)
                }
            } label: {
                Label(
                    tester.isRunning ? "Stop" : "Run \(cycleCount) Cycles",
                    systemImage: tester.isRunning ? "stop.fill" : "play.fill"
                )
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(tester.isRunning ? .red : .teal)
            .sensoryFeedback(.impact(weight: .medium), trigger: tester.isRunning)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.bar)
    }
}
