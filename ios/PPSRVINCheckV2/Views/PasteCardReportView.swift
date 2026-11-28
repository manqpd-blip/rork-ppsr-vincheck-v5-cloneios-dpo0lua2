import SwiftUI

/// What a paste turned into, shown before anything is saved.
///
/// A separate view rather than more of the sheet's body: it takes a finished
/// report and two callbacks, so it has no idea where the text came from, and the
/// sheet keeps a body small enough to read.
struct PasteCardReportView: View {
    let report: PasteCardReport
    let onCopyUnreadable: () -> Void
    let onRemoveLine: (Int) -> Void

    var body: some View {
        VStack(spacing: 12) {
            summaryCard
            if !report.unreadable.isEmpty { unreadableCard }
            if !report.flagged.isEmpty { flaggedCard }
        }
    }

    // MARK: - Summary

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: summarySymbol)
                    .font(.title3)
                    .foregroundStyle(summaryTint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.subheadline.weight(.bold))
                        .contentTransition(.numericText())
                    Text(subheadline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            pills
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }

    private var summarySymbol: String {
        if !report.isClean { return "exclamationmark.triangle.fill" }
        if report.parsedCardCount == 0 { return "info.circle.fill" }
        return "checkmark.seal.fill"
    }

    private var summaryTint: Color {
        if !report.isClean { return .orange }
        if report.parsedCardCount == 0 { return .secondary }
        return .green
    }

    private var pills: some View {
        HStack(spacing: 8) {
            pill(value: report.parsedCardCount, label: "parsed", tint: .teal)
            pill(value: report.importableCount, label: "to add", tint: .green)
            if report.skippedCount > 0 {
                pill(value: report.skippedCount, label: "skipped", tint: .blue)
            }
            if report.excludedNonCardCount > 0 {
                pill(value: report.excludedNonCardCount, label: "excluded", tint: .secondary)
            }
            if report.unreadableCount > 0 {
                pill(value: report.unreadableCount, label: "unreadable", tint: .red)
            }
        }
    }

    private func pill(value: Int, label: String, tint: Color) -> some View {
        VStack(spacing: 1) {
            Text("\(value)")
                .font(.system(.title3, design: .rounded, weight: .heavy))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(tint.opacity(0.12), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.3), lineWidth: 1)
        }
        .foregroundStyle(tint)
    }

    private var headline: String {
        report.parsedDescription
    }

    private var subheadline: String {
        if !report.isClean {
            return "\(report.unreadableCount) could not be read \u{2014} each one is listed below."
        }
        if report.parsedCardCount == 0 {
            let count = report.excludedNonCardCount
            if count > 0 {
                return "\(count) non-card or non-Luhn \(report.shape.noun(count: count)) excluded \u{2014} no valid cards found."
            }
            return "No cards parsed yet."
        }
        var notes: [String] = []
        if report.skippedCount > 0 {
            notes.append("\(report.skippedCount) already saved or filtered")
        }
        if report.excludedNonCardCount > 0 {
            let count = report.excludedNonCardCount
            notes.append("\(count) non-card/non-Luhn \(report.shape.noun(count: count)) excluded")
        }
        if report.importableCount == 0 {
            let suffix = notes.isEmpty ? "" : " (\(notes.joined(separator: " \u{00B7} ")))"
            return "Every parsed card here is already saved or filtered\(suffix)."
        }
        return notes.isEmpty ? "Ready to import." : notes.joined(separator: " \u{00B7} ")
    }

    // MARK: - Failures

    private var unreadableCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Could not be read", systemImage: "xmark.octagon.fill")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.red)
                Spacer()
                Button(action: onCopyUnreadable) {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.caption.weight(.bold))
                }
            }
            ForEach(report.unreadableShown) { line in
                unreadableRow(line)
                if line.id != lastUnreadableID {
                    Divider().opacity(0.4)
                }
            }
            if report.unreadableHiddenCount > 0 {
                Text(hiddenUnreadableTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.red)
            }
            Text(report.isRecordShaped
                 ? "These blocks stay in the box so you can correct them. Nothing here is saved."
                 : "These stay in the box so you can correct them. Nothing here is saved.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }

    private var lastUnreadableID: Int? { report.unreadableShown.last?.id }

    private var hiddenUnreadableTitle: String {
        let hidden = report.unreadableHiddenCount
        return "+ \(hidden) more not shown — Copy takes all \(report.unreadableCount)."
    }

    private var hiddenFlaggedTitle: String {
        "+ \(report.flaggedHiddenCount) more with notes."
    }

    private func unreadableRow(_ line: CardLineReading) -> some View {
        HStack(alignment: .top, spacing: 10) {
            lineNumber(line.lineNumber)
            VStack(alignment: .leading, spacing: 3) {
                // A block runs to seventeen lines, so it gets more room than a
                // single line would — but still bounded, because the point of
                // this row is the reason underneath it, not the text above it.
                Text(line.text)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(report.isRecordShaped ? 4 : 2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(line.issue?.message ?? "Could not be read")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.red)
            }
            Spacer(minLength: 4)
            Button {
                onRemoveLine(line.lineNumber)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(report.shape.noun(count: 1)) \(line.lineNumber)")
        }
    }

    // MARK: - Notes

    private var flaggedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Read, with something to note", systemImage: "info.circle.fill")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.orange)
            ForEach(report.flaggedShown) { line in
                flaggedRow(line)
                if line.id != lastFlaggedID {
                    Divider().opacity(0.4)
                }
            }
            if report.flaggedHiddenCount > 0 {
                Text(hiddenFlaggedTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
            }
            Text("Duplicates are skipped. A failing checksum or a past expiry is still added \u{2014} whether to spend a search on it is your call.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }

    private var lastFlaggedID: Int? { report.flaggedShown.last?.id }

    private func flaggedRow(_ line: CardLineReading) -> some View {
        HStack(alignment: .top, spacing: 10) {
            lineNumber(line.lineNumber)
            VStack(alignment: .leading, spacing: 3) {
                if let card = line.card {
                    Text("\(card.brand.rawValue) \(card.displayNumber) \u{2022} \(card.formattedExpiry)")
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if let name = card.billing?.cardholderName, !name.isEmpty {
                        Text(name)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(line.warnings, id: \.self) { warning in
                    Label(warning.message, systemImage: warning.symbol)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(warning.blocksImport ? Color.blue : Color.orange)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func lineNumber(_ value: Int) -> some View {
        Text("\(value)")
            .font(.system(.caption2, design: .monospaced, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(minWidth: 20, alignment: .trailing)
            .monospacedDigit()
    }
}
