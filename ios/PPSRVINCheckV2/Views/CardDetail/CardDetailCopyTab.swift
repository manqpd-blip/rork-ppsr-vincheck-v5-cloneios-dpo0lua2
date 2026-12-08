import SwiftUI

/// Copy-first details: card face, billing, export.
struct CardDetailCopyTab: View {
    let card: TestCard
    let vm: AutomationViewModel
    @Bindable var toast: CopyToast
    @Binding var showingExport: Bool

    var body: some View {
        cardStripSection
        billingSection
        exportSection
    }

    private var cardStripSection: some View {
        Section {
            CardFaceStrip(
                vm: vm,
                card: card,
                flag: card.binData?.flag ?? "",
                country: countryName,
                bank: bankName,
                onCopy: { label, value in toast.copy(value, named: label) }
            )
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            .listRowBackground(Color.clear)

            CardCopyRow(
                label: "Whole card",
                value: card.pipeFormat,
                icon: "rectangle.on.rectangle",
                isMonospaced: true,
                onCopy: { label, value in toast.copy(value, named: label) }
            )

            // The two quiet buttons every card carries, on every screen.
            HStack(spacing: 12) {
                Text("Run this card")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                CardActionButtons(
                    vm: vm,
                    card: card,
                    wayAmountOverride: card.needsPayWayVerify ? .twenty : nil
                )
            }
        } footer: {
            Text("Tap any part of the card to copy just that part, or the row above for the whole line. Copying the whole card also puts it on the notch for five minutes. The shield runs PPSR on this card alone; the card runs PayWay.")
        }
    }

    // MARK: - Billing

    /// The details a checkout form asks for, high on the page rather than buried.
    private var billingSection: some View {
        CardBillingSection(card: card, toast: toast) { vm.persistCards() }
    }


    private var exportSection: some View {
        Section {
            Button {
                showingExport = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "list.bullet.rectangle.portrait")
                        .font(.title3)
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Export this card")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Every field on its own labelled line, ready to paste")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private var countryName: String {
        guard let details = card.binData else { return card.billing?.country ?? "" }
        let typed = card.billing?.country ?? ""
        if !typed.isEmpty { return typed }
        return details.country.isEmpty ? details.countryCode : details.country
    }

    private var bankName: String {
        let typed = card.billing?.bank ?? ""
        if !typed.isEmpty { return typed }
        return card.binData?.issuer ?? ""
    }


}
