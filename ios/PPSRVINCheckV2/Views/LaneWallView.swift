import SwiftUI

/// One tile per lane that is carrying a card right now.
///
/// The session list answers "what happened"; this answers "what is happening".
/// A run with four lanes is four things going on at once, and a single scrolling
/// list of rows is the wrong shape for that — it hides the parallelism that is
/// the whole point of concurrency.
struct LaneWallView: View {
    let vm: AutomationViewModel
    /// Called when a tile is chosen, so the pane beside it can follow.
    var onSelect: ((VINCheck) -> Void)?
    /// Called when a tile's eye is pressed.
    var onWatch: ((VINCheck) -> Void)?

    private var lanes: [VINCheck] {
        vm.activeChecks.sorted { $0.laneIndex < $1.laneIndex }
    }

    private let columns = [GridItem(.adaptive(minimum: 240, maximum: 400), spacing: 14)]

    var body: some View {
        if lanes.isEmpty {
            ContentUnavailableView(
                "No Lanes Running",
                systemImage: "square.split.2x2",
                description: Text("Start a run and every lane appears here as it works.")
            )
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(lanes) { check in
                        LaneTile(
                            check: check,
                            onSelect: { onSelect?(check) },
                            onWatch: { onWatch?(check) }
                        )
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 14)
            }
        }
    }
}

/// One lane, mid-card.
private struct LaneTile: View {
    let check: VINCheck
    let onSelect: () -> Void
    let onWatch: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            progress
            phase
            footer
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.teal.opacity(0.28), lineWidth: 1)
        }
        .contentShape(.rect(cornerRadius: 16, style: .continuous))
        .onTapGesture(perform: onSelect)
        .pointerHighlight(.lift)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Lane \(check.laneIndex)")
                .font(.system(.caption2, design: .monospaced, weight: .bold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.teal.opacity(0.16), in: Capsule())
                .foregroundStyle(.teal)

            Text("#\(check.displayIndex)")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.tertiary)

            Spacer(minLength: 0)

            Button(action: onWatch) {
                Image(systemName: "eye")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.teal)
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .pointerHighlight()
            .accessibilityLabel("Watch lane \(check.laneIndex)")
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: check.card.brand.iconName)
                    .font(.caption)
                    .foregroundStyle(check.card.brand.color)
                Text(check.card.displayNumber)
                    .font(.system(.footnote, design: .monospaced, weight: .medium))
                    .lineLimit(1)
            }
            ProgressView(value: check.status.progress)
                .tint(.teal)
        }
    }

    @ViewBuilder
    private var phase: some View {
        if let phaseName = check.phaseName {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 6) {
                    Text(phaseName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let changedAt = check.phaseChangedAt {
                        Text(String(format: "%.0fs", context.date.timeIntervalSince(changedAt)))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                }
            }
        } else {
            Text(check.status.rawValue)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Label(check.formattedDuration, systemImage: "timer")
            if let identity = check.browserIdentityLabel {
                Label(identity, systemImage: "globe")
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .font(.system(.caption2, design: .monospaced))
        .foregroundStyle(.secondary)
    }
}
