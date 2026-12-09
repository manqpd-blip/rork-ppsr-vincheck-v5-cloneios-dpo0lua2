import SwiftUI

/// The Needs PayWay Verify list.
///
/// A card here failed PPSR but tokenised successfully — the report said dead
/// and the bank disagreed, so the question is settled the expensive way: with
/// a real $20 payment. A paid payment returns the card to Working and
/// remembers its range permanently as "ppsr ban?". A decline never removes a
/// card — it stays in the list with its badge, waiting for a decision.
struct NeedsPayWayVerifyView: View {
    let vm: AutomationViewModel

    @State private var pendingDelete: TestCard?

    var body: some View {
        let cards = vm.needsPayWayVerifyCards

        VStack(spacing: 0) {
            if cards.isEmpty {
                ContentUnavailableView(
                    "Nothing to Verify",
                    systemImage: "banknote",
                    description: Text("Cards that fail PPSR, BoatFacts, or PayWay yet pass tokenise confirmation wait here for a $20 PayWay payment to settle the question.")
                )
            } else {
                verifyBar(cards)
                List {
                    Section {
                        ForEach(cards) { card in
                            verifyRow(card)
                                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                    Button {
                                        vm.runVerifyPayWay(on: card)
                                    } label: {
                                        Label("Verify $20", systemImage: "dollarsign.circle.fill")
                                    }
                                    .tint(.green)

                                    // The register that did NOT fail the card —
                                    // a contradicted fail is never re-tested on
                                    // the register the bank already contradicted.
                                    if canOfferAlternativeVerify(for: card) {
                                        Button {
                                            vm.verifyByAlternativeRegister(on: card)
                                        } label: {
                                            Label(alternativeRegisterLabel(for: card), systemImage: "checkmark.shield")
                                        }
                                        .tint(.teal)
                                    }
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        pendingDelete = card
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                                .contextMenu {
                                    Button {
                                        vm.runVerifyPayWay(on: card)
                                    } label: {
                                        Label("PayWay verify at $20", systemImage: "dollarsign.circle")
                                    }
                                    if canOfferAlternativeVerify(for: card) {
                                        Button {
                                            vm.verifyByAlternativeRegister(on: card)
                                        } label: {
                                            Label("Verify via \(alternativeRegisterLabel(for: card))", systemImage: "checkmark.shield")
                                        }
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        pendingDelete = card
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                                .id(card.id)
                                .listRowBackground(CardPrestigeRowBackground(prestige: card.prestige, cardID: card.id))
                        }
                    } header: {
                        HStack {
                            Text("Waiting on a PayWay answer")
                            Spacer()
                            Text("\(cards.count)")
                                .font(.system(.caption, design: .monospaced, weight: .bold))
                        }
                    } footer: {
                        Text("A paid $20 payment returns the card to Working and marks its BIN incompatible with the register that failed it (PPSR or BoatFacts). The other register can settle it instead: a pass there is the same evidence, and a fail there never writes the card off — the bank accepted it. A decline never removes a card — it stays here with its badge.")
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .background(Color(.systemGroupedBackground))
        .alert(
            "Delete this card?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { card in
            Button("Delete", role: .destructive) {
                vm.deleteCard(card)
            }
            Button("Cancel", role: .cancel) {}
        } message: { card in
            Text("\(card.brand.rawValue) \(card.displayNumber) is removed from the app along with its test history.")
        }
    }

    // MARK: - The alternative register

    /// What the non-failing register is called, for the row's buttons. A card
    /// only PayWay declined (no register against it) is offered PPSR, the
    /// register that has not spoken at all.
    private func alternativeRegisterLabel(for card: TestCard) -> String {
        switch card.verifyFailedRegister {
        case .ppsr: "BoatFacts (\(BoatFactsRunner.amountLabel))"
        case .boatFacts, nil: "PPSR"
        }
    }

    /// False when the alternative register is BIN-blocked — the VM would only
    /// log and return, so the swipe/menu must not offer a dead action.
    private func canOfferAlternativeVerify(for card: TestCard) -> Bool {
        let alternative: RegisterTest = switch card.verifyFailedRegister {
        case .ppsr: .boatFacts
        case .boatFacts, nil: .ppsr
        }
        return !BINCompatibilityStore.shared.isIncompatible(bin: card.binPrefix, with: alternative)
    }

    // MARK: - The bar

    /// One compact informational row. There is deliberately no "verify all":
    /// PayWay is strictly single-item on demand, so each card is paid from its
    /// own row button, one card at a time.
    private func verifyBar(_ cards: [TestCard]) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("PayWay verify")
                    .font(.subheadline.weight(.bold))
                Text("$20 each · \(cards.count) card\(cards.count == 1 ? "" : "s") · paid one card at a time from its row")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }

            Spacer(minLength: 8)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground))
    }

    // MARK: - One row

    /// The card, the two answers it is carrying, and the $20 button that
    /// settles it — the next step is on the face of the row.
    private func verifyRow(_ card: TestCard) -> some View {
        NavigationLink(value: CardRoute(card.id)) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(card.brand.color.opacity(0.12))
                            .frame(width: 36, height: 36)
                        Image(systemName: card.brand.iconName)
                            .font(.subheadline.bold())
                            .foregroundStyle(card.brand.color)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.brand.rawValue)
                            .font(.subheadline.bold())
                            .foregroundStyle(card.prestigeInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)

                        Text(card.displayNumber)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(card.prestige == .none ? Color.secondary : CardPrestigePalette.lettering.opacity(0.75))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }

                    Spacer(minLength: 6)

                    // The quiet buttons every card carries — the PayWay one
                    // pinned to the list's own $20.
                    CardActionButtons(vm: vm, card: card, wayAmountOverride: .twenty)
                }

                FlowLayout(spacing: 8, lineSpacing: 4) {
                    switch card.verifyFailedRegister {
                    case .ppsr:
                        Label("PPSR failed it", systemImage: "xmark.shield")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    case .boatFacts:
                        Label("BoatFacts declined it", systemImage: "sailboat")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    case nil:
                        Label("PayWay declined it", systemImage: "xmark.circle")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Label("Bank accepted it", systemImage: "checkmark.creditcard")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    BINIncompatibilityBadge(bin: card.binPrefix)

                    if !card.combinedTallyText.isEmpty {
                        Text(card.combinedTallyText)
                            .font(.caption2.bold())
                            .foregroundStyle(card.combinedSuccessCount > 0 ? .green : .red)
                            .lineLimit(1)
                    }
                }

                CardOutcomeBadgeRow(card: card, vm: vm)
            }
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
    }
}
