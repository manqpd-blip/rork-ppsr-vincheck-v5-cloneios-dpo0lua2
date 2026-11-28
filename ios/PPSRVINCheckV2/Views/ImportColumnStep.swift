import SwiftUI
import UIKit

/// Shows how each column was interpreted, and lets any of it be reassigned.
struct ImportColumnStep: View {
    let model: SpreadsheetImportViewModel
    @State private var editingColumn: ColumnAssignment?

    private var preview: ImportPreview? { model.preview }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let preview {
                    header(preview)
                    columnList(preview)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding()
        }
        .sheet(item: $editingColumn) { column in
            ColumnRolePicker(column: column) { role in
                Task { await model.setRole(role, forColumn: column.index) }
            }
        }
        .animation(.snappy, value: model.preview?.columns.count ?? 0)
    }

    private func header(_ preview: ImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if preview.matchedKnownLayout {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.teal)
                    Text("Recognised layout")
                        .font(.subheadline.weight(.semibold))
                }
                Text("This matches your usual export, so the columns were mapped automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Detected columns")
                    .font(.subheadline.weight(.semibold))
                Text("Each column was matched on its header and its contents. Tap any one to change it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                statPill(
                    value: "\(preview.parsedCardCount)",
                    label: preview.parsedCardCount == 1 ? "card parsed" : "cards parsed"
                )
                statPill(
                    value: "\(preview.columns.filter { !$0.role.isDiscarded && $0.role != .ignore }.count)",
                    label: "imported"
                )
                statPill(
                    value: "\(preview.columns.filter { $0.role == .ignore }.count)",
                    label: "dropped"
                )
            }

            if preview.excludedNonCardCount > 0 {
                Label(
                    "\(preview.excludedNonCardCount) non-card row\(preview.excludedNonCardCount == 1 ? "" : "s") (such as order headers or notes) excluded automatically.",
                    systemImage: "line.3.horizontal.decrease.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            if preview.unreadableRowCount > 0 {
                ImportMessageBanner(
                    message: "\(preview.unreadableRowCount) row(s) had no readable card number, "
                        + "so they cannot become cards. Everything else is included."
                )
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 14))
    }

    private func statPill(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.bold))
                .monospacedDigit()
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func columnList(_ preview: ImportPreview) -> some View {
        VStack(spacing: 8) {
            ForEach(preview.columns) { column in
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    editingColumn = column
                } label: {
                    ColumnRow(column: column)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - One column

private struct ColumnRow: View {
    let column: ColumnAssignment

    private var isDropped: Bool { column.role == .ignore }

    private var accent: Color {
        if isDropped { return .secondary }
        if column.role.isDiscarded { return .orange }
        return .teal
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(column.columnLetter)
                .font(.system(.caption, design: .monospaced).weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .leading)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(column.header.isEmpty ? "No header" : column.header)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isDropped ? .secondary : .primary)
                        .lineLimit(1)
                    if column.isManual {
                        Image(systemName: "hand.tap.fill")
                            .font(.caption2)
                            .foregroundStyle(.teal)
                    }
                }

                HStack(spacing: 6) {
                    Text(column.role.displayName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.14))
                        .clipShape(Capsule())

                    if !isDropped {
                        Text(column.confidence.label)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                Text(column.reason)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)

                if !column.samples.isEmpty {
                    Text(column.samples.joined(separator: "  \u{00B7}  "))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.quaternary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 12))
        .opacity(isDropped ? 0.55 : 1)
    }
}

// MARK: - Role picker

private struct ColumnRolePicker: View {
    let column: ColumnAssignment
    let onSelect: (ColumnRole) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(ColumnRole.assignableRoles) { role in
                        Button {
                            onSelect(role)
                            dismiss()
                        } label: {
                            HStack {
                                Text(role.displayName)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if role == column.role {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.teal)
                                }
                            }
                        }
                        .listRowBackground(Color(.secondarySystemGroupedBackground))
                    }
                } header: {
                    Text("Treat \u{201C}\(column.header.isEmpty ? column.columnLetter : column.header)\u{201D} as")
                } footer: {
                    Text("Choose Not imported to drop this column entirely.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Column \(column.columnLetter)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
    }
}
