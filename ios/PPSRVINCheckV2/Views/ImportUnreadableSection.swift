import SwiftUI

/// The rows a file gave up on, each with the reason it could not be read.
///
/// A count on its own cannot be acted on, so every row is listed with its
/// original text and its own reason, and the whole set can be lifted out to be
/// fixed wherever the file came from.
struct ImportUnreadableSection: View {
    let rows: [UnreadableRow]
    let isExpanded: Bool
    let onToggle: () -> Void
    let onCopy: () -> Void

    /// Rows rendered when expanded, capped so a huge file stays responsive.
    private static let visibleLimit = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isExpanded {
                Divider().padding(.leading, 16)
                LazyVStack(spacing: 0) {
                    ForEach(rows.prefix(Self.visibleLimit)) { row in
                        UnreadableRowView(row: row)
                        Divider().padding(.leading, 16)
                    }
                    if rows.count > Self.visibleLimit {
                        Text("and \(rows.count - Self.visibleLimit) more")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                }
                copyBar
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 14))
    }

    private var header: some View {
        Button(action: onToggle) {
            HStack(spacing: 10) {
                Image(systemName: "xmark.octagon.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Could not be read \u{00B7} \(rows.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("No card number in these rows. Nothing here will be imported.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
        }
        .buttonStyle(.plain)
    }

    private var copyBar: some View {
        Button(action: onCopy) {
            Label("Copy these rows", systemImage: "doc.on.doc")
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.teal)
    }
}

// MARK: - One row

private struct UnreadableRowView: View {
    let row: UnreadableRow

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("Row \(row.sourceRow)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
            Text(row.text)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Text(row.reason)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.red)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
