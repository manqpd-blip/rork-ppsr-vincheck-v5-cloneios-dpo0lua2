import SwiftUI

/// The box a paste lands in.
///
/// Split out of the sheet so both bodies stay small, and because the box has its
/// own job: it holds the text, keeps the keyboard reachable, and gives the report
/// below it room once there is something to report.
struct PasteCardEditor: View {
    @Binding var text: String
    @FocusState.Binding var isFocused: Bool
    let title: String
    let note: String
    let maxEditorHeight: CGFloat
    let onPaste: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            field
            if !note.isEmpty {
                Label(note, systemImage: "doc.on.clipboard.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.teal)
                    .transition(.opacity)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "text.alignleft")
                .font(.caption)
                .foregroundStyle(.teal)
            Text(title)
                .font(.footnote.weight(.semibold))
                .contentTransition(.numericText())
            Spacer(minLength: 4)
            if isFocused {
                Button("Done") { isFocused = false }
                    .font(.footnote.weight(.bold))
            } else {
                Button(action: onPaste) {
                    Label("Paste", systemImage: "doc.on.clipboard")
                        .font(.footnote.weight(.bold))
                }
            }
        }
    }

    private var field: some View {
        TextEditor(text: $text)
            .focused($isFocused)
            .font(.system(.footnote, design: .monospaced))
            .scrollContentBackground(.hidden)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .keyboardType(.numbersAndPunctuation)
            .frame(minHeight: 88, maxHeight: maxEditorHeight)
            .padding(10)
            .background(Color(.tertiarySystemGroupedBackground), in: .rect(cornerRadius: 12))
            .overlay(alignment: .topLeading) { placeholder }
    }

    @ViewBuilder
    private var placeholder: some View {
        if text.isEmpty {
            Text("Paste your card lines here")
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 15)
                .padding(.vertical, 18)
                .allowsHitTesting(false)
        }
    }
}
