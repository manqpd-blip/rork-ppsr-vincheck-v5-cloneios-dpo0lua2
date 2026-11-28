import SwiftUI

/// One card, written out with every field on its own labelled line.
///
/// A separate sheet from the bulk export builder on purpose. That one is about
/// choosing columns for a file of five thousand rows; this one is about getting a
/// single card out of the app and into a form, so it has no options worth
/// configuring — just the text, and the two ways of taking it.
///
/// Empty fields are skipped here, unlike the bulk export where a missing value has
/// to hold its column or the whole file misreads. A single card being read by a
/// human is better off without eleven blank lines in it.
struct SingleCardExportSheet: View {
    let card: TestCard
    let toast: CopyToast

    @Environment(\.dismiss) private var dismiss
    @State private var includesEmpty: Bool = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(text)
                        .font(.system(.subheadline, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 12))

                    Toggle(isOn: $includesEmpty) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Include empty fields")
                                .font(.subheadline)
                            Text("Keeps every line even where this card has nothing, so two exports line up with each other.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(.teal)

                    Text("\(lineCount) lines. Each one is a label, a colon and the value — paste the whole block into a note, or copy and take the lines you need.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Export This Card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: text) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        toast.copy(text, named: "this card, field by field")
                        dismiss()
                    } label: {
                        Label("Copy all \(lineCount) lines", systemImage: "doc.on.doc.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.teal)
                }
            }
        }
    }

    private var lineCount: Int {
        text.components(separatedBy: "\n").count
    }

    /// Every field this card has, labelled, one per line.
    ///
    /// Built through `CardExportField` rather than by hand so that a field added
    /// to the bulk export appears here too — the alternative is two lists that
    /// drift apart until one card exports differently depending on which button
    /// was pressed.
    private var text: String {
        let source = CardExportSource(card: card)
        let fields = CardExportField.allCases
        var lines: [String] = []
        lines.reserveCapacity(fields.count)

        for field in fields {
            let value = field.value(from: source)
            if value.isEmpty, !includesEmpty { continue }
            lines.append("\(field.title): \(value)")
        }
        return lines.joined(separator: "\n")
    }
}
