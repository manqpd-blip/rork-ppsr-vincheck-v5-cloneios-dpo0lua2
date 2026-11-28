import SwiftUI

/// Free-text scratch space for anything the fixed detail fields do not cover.
struct CardNotesSection: View {
    let card: TestCard
    let onSave: () -> Void

    @State private var text: String = ""
    @State private var hasLoaded: Bool = false
    @State private var saveTask: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    var body: some View {
        Section {
            TextField("Anything worth remembering about this card", text: $text, axis: .vertical)
                .lineLimit(2...8)
                .font(.subheadline)
                .focused($isFocused)
        } header: {
            HStack {
                Text("Notes")
                Spacer()
                if isFocused {
                    Button("Done") { isFocused = false }
                        .font(.subheadline.weight(.semibold))
                        .textCase(nil)
                }
            }
        }
        .onAppear {
            // Guarded so returning from a sheet does not reset an in-progress edit.
            guard !hasLoaded else { return }
            text = card.billing?.notes ?? ""
            hasLoaded = true
        }
        .onChange(of: text) { _, newValue in
            apply(newValue)
        }
        .onDisappear {
            saveTask?.cancel()
            flush()
        }
    }

    /// Updates the card immediately and writes to disk once typing settles.
    ///
    /// Persisting on every keystroke would re-encode the entire card list, which is
    /// wasteful in the high hundreds of cards, so only the in-memory model is live.
    private func apply(_ newValue: String) {
        var billing = card.billing ?? BillingAddress()
        billing.notes = newValue
        card.billing = billing.isEmpty ? nil : billing

        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            onSave()
        }
    }

    private func flush() {
        var billing = card.billing ?? BillingAddress()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard billing.notes != trimmed else { return }
        billing.notes = trimmed
        card.billing = billing.isEmpty ? nil : billing
        onSave()
    }
}
