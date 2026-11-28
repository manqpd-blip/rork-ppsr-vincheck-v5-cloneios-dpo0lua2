import SwiftUI
import UIKit

/// Selects a card for a real $15.00 end-to-end BoatFacts hull report check,
/// gated behind an explicit second-step hold-to-confirm screen.
struct BoatFactsProvingCardPicker: View {
    let cards: [TestCard]
    let onChoose: (TestCard) -> Void
    let onCancel: () -> Void

    @State private var chosen: TestCard?
    @State private var searchTerm: String = ""

    private var filteredCards: [TestCard] {
        let term = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return cards }
        let lowered = term.lowercased()
        let digitsOnly = CardDigits.plain(term)
        return cards.filter { card in
            card.displayNumber.lowercased().contains(lowered)
                || (!digitsOnly.isEmpty && CardDigits.plain(card.number).contains(digitsOnly))
                || card.brand.rawValue.lowercased().contains(lowered)
                || card.status.rawValue.lowercased().contains(lowered)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let chosen {
                    BoatFactsProvingConfirmStep(
                        card: chosen,
                        onConfirm: { onChoose(chosen) },
                        onBack: { self.chosen = nil }
                    )
                } else {
                    cardList
                }
            }
            .navigationTitle(chosen == nil ? "Select a Card" : "Confirm Real Check")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { onCancel() }
                }
            }
        }
    }

    private var cardList: some View {
        List {
            if filteredCards.isEmpty {
                ContentUnavailableView(
                    searchTerm.isEmpty ? "No Cards Available" : "No Matching Cards",
                    systemImage: "creditcard",
                    description: Text(
                        searchTerm.isEmpty
                            ? "Import or paste at least one card first to run a real end-to-end BoatFacts check."
                            : "No card matched \"\(searchTerm)\"."
                    )
                )
            } else {
                Section {
                    ForEach(filteredCards) { card in
                        Button {
                            chosen = card
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "sailboat.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.teal)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(card.displayNumber)
                                        .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                    HStack(spacing: 6) {
                                        Text(card.brand.rawValue)
                                        Text("·")
                                        Text("Exp \(card.formattedExpiry)")
                                        Text("·")
                                        Text(card.status.rawValue.capitalized)
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: {
                    Text("\(filteredCards.count) card\(filteredCards.count == 1 ? "" : "s")")
                } footer: {
                    Text("Select a card for one real \(BoatFactsRunner.amountLabel) BoatFacts hull report check. Marked as a proving run, so the card's status is left untouched regardless of whether the bank approves or declines.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(
            text: $searchTerm,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search card number, brand, or status"
        )
    }
}

/// Second-step warning and press-and-hold confirmation before charging $15.00 on BoatFacts.
struct BoatFactsProvingConfirmStep: View {
    let card: TestCard
    let onConfirm: () -> Void
    let onBack: () -> Void

    private static let holdSeconds: TimeInterval = 1.2

    @State private var progress: Double = 0
    @State private var isHolding = false
    @State private var didCommit = false
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 9) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.title3)
                            .foregroundStyle(.red)
                        Text("This spends real money")
                            .font(.headline)
                            .foregroundStyle(.red)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Text("\(BoatFactsRunner.amountLabel) will be charged to \(card.brand.rawValue) \(card.displayNumber) on BoatFacts for a genuine Australian hull report. This submits the live form end to end and cannot be undone from inside the app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Both a receipt and a bank decline prove the full BoatFacts flow completed end to end, with live screenshots, page trace, and an exportable report.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }

            Section {
                row("Amount", BoatFactsRunner.amountLabel)
                row("Card", "\(card.brand.rawValue) \(card.displayNumber)")
                row("Expiry / CVV", "\(card.formattedExpiry) · \(card.cvv)")
                row("Register", "BoatFacts · Australian Hull Report")
                row("Card status", "Untouched (proving run)")
            } header: {
                Text("What will happen")
            }

            Section {
                holdButton
                Button("Back to Card List") { onBack() }
                    .foregroundStyle(.secondary)
            } footer: {
                Text("Press and hold the button to start the real check. A single tap will not submit anything.")
            }
        }
        .listStyle(.insetGrouped)
        .onDisappear { holdTask?.cancel() }
    }

    private var holdButton: some View {
        ZStack(alignment: .leading) {
            GeometryReader { geometry in
                Rectangle()
                    .fill(Color.red.opacity(0.28))
                    .frame(width: geometry.size.width * progress)
            }
            HStack(spacing: 7) {
                Spacer(minLength: 0)
                Image(systemName: didCommit ? "checkmark" : "sailboat.fill")
                Text(didCommit ? "Starting…" : isHolding ? "Keep holding…" : "Hold to Run \(BoatFactsRunner.amountLabel) Check")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.red)
            .padding(.horizontal, 8)
        }
        .frame(height: 46)
        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
        .contentShape(RoundedRectangle(cornerRadius: 11))
        .animation(.linear(duration: 0.08), value: progress)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in beginHold() }
                .onEnded { _ in endHold() }
        )
        .disabled(didCommit)
        .accessibilityLabel("Hold to run \(BoatFactsRunner.amountLabel) BoatFacts check for real")
        .accessibilityHint("Submits one genuine BoatFacts hull report check on the selected card")
        .accessibilityAddTraits(.isButton)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.trailing)
        }
    }

    private func beginHold() {
        guard !isHolding, !didCommit else { return }
        isHolding = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        holdTask = Task {
            let steps = 24
            for step in 1...steps {
                try? await Task.sleep(for: .seconds(Self.holdSeconds / Double(steps)))
                if Task.isCancelled { return }
                progress = Double(step) / Double(steps)
            }
            guard !Task.isCancelled else { return }
            didCommit = true
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            onConfirm()
        }
    }

    private func endHold() {
        guard !didCommit else { return }
        holdTask?.cancel()
        holdTask = nil
        isHolding = false
        withAnimation(.snappy) { progress = 0 }
    }
}
