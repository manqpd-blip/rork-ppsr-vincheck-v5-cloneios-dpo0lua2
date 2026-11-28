import SwiftUI

/// One line of the one-tap list.
///
/// The row carries no state of its own beyond the tap-versus-hold disambiguation in
/// its cells: what is marked, lit or selected is decided by `OneTapListModel` and
/// handed down, so two rows can never disagree about the same card.
struct OneTapLineRow: View {
    /// Position on screen, 1-based, which is also the number a batch copy uses.
    let index: Int
    let line: CardLine
    let mark: LineMark?
    let columnMode: Bool
    let isFlashing: Bool
    /// The lit cell, or `nil` when the whole row is lit.
    let flashedColumn: CardLineColumn?
    let isSelecting: Bool
    let isSelected: Bool
    let onCopyLine: () -> Void
    let onCopyColumn: (CardLineColumn) -> Void
    let onCopyWholeLine: () -> Void
    let onToggleSelection: () -> Void

    private var showsColumns: Bool {
        columnMode && line.columns != nil && !isSelecting
    }

    var body: some View {
        HStack(spacing: 10) {
            markBar

            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.body)
                    .foregroundStyle(isSelected ? Color.teal : Color.secondary)
                    .transition(.scale.combined(with: .opacity))
            }

            Text("\(index)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(mark?.tint ?? Color.secondary.opacity(0.6))
                .frame(width: 22, alignment: .trailing)

            content
        }
        .padding(.vertical, 4)
        .background(alignment: .trailing) {
            // The tick sits behind the content so a long number is never pushed
            // around by feedback appearing and disappearing.
            if isFlashing, flashedColumn == nil {
                Image(systemName: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.teal)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.6), value: isFlashing)
        .animation(.easeInOut(duration: 0.2), value: isSelecting)
    }

    @ViewBuilder
    private var content: some View {
        if isSelecting {
            Button {
                onToggleSelection()
            } label: {
                lineText
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else if showsColumns, let columns = line.columns {
            HStack(spacing: 6) {
                cell(.number, value: columns.number)
                    .frame(maxWidth: .infinity, alignment: .leading)
                cell(.expiry, value: columns.expiry)
                    .frame(width: 58, alignment: .leading)
                cell(.code, value: columns.code)
                    .frame(width: 46, alignment: .leading)
            }
        } else {
            Button {
                onCopyLine()
            } label: {
                lineText
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private var lineText: some View {
        Text(line.text)
            .font(.system(.footnote, design: .monospaced))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private func cell(_ column: CardLineColumn, value: String) -> some View {
        OneTapColumnCell(
            value: value,
            isFlashing: isFlashing && flashedColumn == column,
            onTap: { onCopyColumn(column) },
            onHold: onCopyWholeLine
        )
        .accessibilityLabel("\(column.label) \(value)")
    }

    /// The coloured edge bar that makes a marked row obvious at a glance.
    private var markBar: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(mark?.tint ?? .clear)
            .frame(width: 3)
            .frame(maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.2), value: mark)
    }
}

/// One tappable cell in column mode.
///
/// Tap copies the cell; a hold copies the whole line. Both live on the same target,
/// so the tap has to be suppressed once the hold has already fired — otherwise
/// lifting a finger after a hold would copy the cell straight over the line the user
/// just deliberately asked for.
struct OneTapColumnCell: View {
    let value: String
    let isFlashing: Bool
    let onTap: () -> Void
    let onHold: () -> Void

    /// How long a hold has to last to mean "the whole line".
    private static let holdDuration: TimeInterval = 0.4

    @State private var didHold: Bool = false

    var body: some View {
        Button {
            // A hold that already fired swallows the tap that follows it.
            guard !didHold else { return }
            onTap()
        } label: {
            Text(value)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    isFlashing ? Color.teal.opacity(0.22) : Color.primary.opacity(0.04),
                    in: .rect(cornerRadius: 7)
                )
                .overlay(alignment: .trailing) {
                    if isFlashing {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.teal)
                            .padding(.trailing, 4)
                            .transition(.scale(scale: 0.4).combined(with: .opacity))
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: Self.holdDuration).onEnded { _ in
                didHold = true
                onHold()
                // Self-clearing, because SwiftUI may cancel the button action
                // entirely after a long press. Latching the flag would then swallow
                // the next genuine tap on this cell instead of just this one.
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    didHold = false
                }
            }
        )
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: isFlashing)
    }
}

extension LineMark {
    /// The one place a mark's colour is decided.
    var tint: Color {
        switch self {
        case .check: .blue
        case .good: .green
        case .highlight: .orange
        case .flag: .red
        }
    }
}
