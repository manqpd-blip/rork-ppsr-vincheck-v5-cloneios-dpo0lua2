import SwiftUI

/// A card's billing details, high on the page and one tap to copy.
///
/// Replaces the old Details section, which sat below the lookup data and treated a
/// tap on a row as "start editing this field". That was the wrong default: these
/// values are read and pasted many times for every once they are corrected. So a
/// tap now copies, and editing is an explicit mode behind the Edit button.
///
/// The editing behaviour itself — the derived state field, the price sanitising,
/// the focus chain — is carried over unchanged, because none of it was the problem.
struct CardBillingSection: View {
    let card: TestCard
    let toast: CopyToast
    let onSave: () -> Void

    @State private var isEditing: Bool = false
    @State private var draft: BillingAddress = BillingAddress()
    @State private var didEditStateByHand: Bool = false
    @State private var stateReason: String = ""
    @FocusState private var focusedField: CardDetailField?

    private var billing: BillingAddress { card.billing ?? BillingAddress() }

    private var filledFields: [CardDetailField] {
        CardDetailField.allCases.filter { !billing[keyPath: $0.keyPath].isEmpty }
    }

    var body: some View {
        Section {
            if isEditing {
                editorRows
            } else if billing.hasDetailFields {
                readOnlyRows
            } else {
                addDetailsButton
            }
        } header: {
            sectionHeader
        } footer: {
            sectionFooter
        }
        .sensoryFeedback(.selection, trigger: isEditing)
    }

    // MARK: - Header and footer

    private var sectionHeader: some View {
        HStack {
            Text("Billing Details")
            Spacer()
            if isEditing {
                Button("Done") { finishEditing() }
                    .font(.subheadline.weight(.semibold))
                    .textCase(nil)
            } else if billing.hasDetailFields {
                HStack(spacing: 14) {
                    Button {
                        copyWholeAddress()
                    } label: {
                        Label("Copy all", systemImage: "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .labelStyle(.titleAndIcon)
                    }
                    Button("Edit") { beginEditing(focus: nil) }
                        .font(.subheadline)
                }
                .textCase(nil)
            }
        }
    }

    @ViewBuilder
    private var sectionFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isEditing, !stateReason.isEmpty {
                Label(stateReason, systemImage: "wand.and.sparkles")
                    .font(.caption)
                    .foregroundStyle(.teal)
            }
            if isEditing {
                Text("The state fills itself in from the postcode. Type into it and it stops doing that, so a correction sticks.")
            } else if billing.hasDetailFields {
                Text("Tap any line to copy just that line. None of this is ever submitted to the vehicle check — checks use the card number, expiry, security code and your email rotation list.")
            } else {
                Text("Optional. Stored for your own reference and never submitted to the vehicle check.")
            }
        }
    }

    // MARK: - Read-only

    private var readOnlyRows: some View {
        Group {
            ForEach(filledFields) { field in
                CardCopyRow(
                    label: field.title,
                    value: billing[keyPath: field.keyPath],
                    icon: field.icon,
                    isMonospaced: field.isMonospaced,
                    displayValue: displayValue(for: field),
                    onCopy: { label, value in toast.copy(value, named: label.lowercased()) }
                )
            }

            // The untouched batch label, shown only when shortening changed it.
            if !billing.baseOriginal.isEmpty, billing.baseOriginal != billing.baseLabel {
                CardCopyRow(
                    label: "Base (full)",
                    value: billing.baseOriginal,
                    icon: "tag.slash",
                    isMonospaced: true,
                    onCopy: { label, value in toast.copy(value, named: label.lowercased()) }
                )
            }

            if filledFields.count < CardDetailField.allCases.count {
                Button {
                    beginEditing(focus: firstEmptyField)
                } label: {
                    Label("Add more details", systemImage: "plus.circle")
                        .font(.subheadline)
                }
            }
        }
    }

    private var addDetailsButton: some View {
        Button {
            beginEditing(focus: .cardholderName)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "plus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add billing details")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Name, address, bank, price — all optional, all copyable")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Editing

    private var editorRows: some View {
        Group {
            ForEach(CardDetailField.allCases) { field in
                HStack(spacing: 10) {
                    Image(systemName: field.icon)
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .frame(width: 18)

                    Text(field.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 86, alignment: .leading)

                    TextField(field.placeholder, text: binding(for: field))
                        .font(field.isMonospaced ? .system(.body, design: .monospaced) : .body)
                        .keyboardType(field.keyboardType)
                        .textContentType(field.textContentType)
                        .textInputAutocapitalization(field.autocapitalization)
                        .autocorrectionDisabled(field.disablesAutocorrection)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: field)
                        .submitLabel(field == CardDetailField.allCases.last ? .done : .next)
                        .onSubmit { advanceFocus(from: field) }
                }
            }

            Button(role: .destructive) {
                clearAll()
            } label: {
                Label("Clear all details", systemImage: "eraser")
                    .font(.subheadline)
            }
        }
    }

    private func binding(for field: CardDetailField) -> Binding<String> {
        Binding(
            get: { draft[keyPath: field.keyPath] },
            set: { newValue in
                // Money is normalised on every keystroke so the field cannot end up
                // holding a currency symbol or a third decimal place.
                let value = field == .payPrice ? PriceText.sanitize(newValue) : newValue
                draft[keyPath: field.keyPath] = value

                if field == .state {
                    didEditStateByHand = !value.isEmpty
                }
                if field == .postcode || field == .country {
                    deriveState()
                }
            }
        )
    }

    /// Fills the state in from the postcode, the same way import does.
    ///
    /// A hand-typed state wins: the derivation stops the moment the field is
    /// touched, so correcting it does not get overwritten on the next keystroke.
    private func deriveState() {
        guard !didEditStateByHand else { return }
        let resolution = PostcodeState.resolve(postcode: draft.postcode, country: draft.country)
        stateReason = draft.postcode.isEmpty ? "" : resolution.reason
        draft.state = resolution.state
    }

    private func beginEditing(focus field: CardDetailField?) {
        draft = billing
        // Starts false every session on purpose. A state already on the card was
        // derived from its postcode, so changing that postcode should re-derive it;
        // only typing into the state field during this session pins it.
        didEditStateByHand = false
        stateReason = ""
        withAnimation(.snappy) { isEditing = true }
        if let field {
            // The row has to exist before it can take focus.
            Task { @MainActor in
                focusedField = field
            }
        }
    }

    private func finishEditing() {
        focusedField = nil
        withAnimation(.snappy) { isEditing = false }
        save()
    }

    private func clearAll() {
        draft = BillingAddress()
        didEditStateByHand = false
        stateReason = ""
        focusedField = nil
        withAnimation(.snappy) { isEditing = false }
        save()
    }

    private func save() {
        var updated = draft.tidied()
        // Notes and the original batch label are owned elsewhere on this page, so
        // they are re-read rather than carried in a draft that may now be stale.
        updated.notes = card.billing?.notes ?? ""
        updated.baseOriginal = card.billing?.baseOriginal ?? ""
        card.billing = updated.isEmpty ? nil : updated
        onSave()
    }

    private func advanceFocus(from field: CardDetailField) {
        let all = CardDetailField.allCases
        guard let index = all.firstIndex(of: field), index + 1 < all.count else {
            finishEditing()
            return
        }
        focusedField = all[index + 1]
    }

    private var firstEmptyField: CardDetailField {
        CardDetailField.allCases.first { billing[keyPath: $0.keyPath].isEmpty } ?? .cardholderName
    }

    private func displayValue(for field: CardDetailField) -> String? {
        field == .payPrice ? billing.formattedPayPrice : nil
    }

    /// The postal address as one block, which is what an address field wants.
    private func copyWholeAddress() {
        let block = [
            billing.cardholderName,
            billing.addressLine1,
            billing.localityLine,
            billing.country
        ]
        .filter { !$0.isEmpty }
        .joined(separator: "\n")

        guard !block.isEmpty else { return }
        toast.copy(block, named: "the whole address")
    }
}
