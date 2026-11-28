import SwiftUI
import UIKit

/// Chooses the card for a proving payment, and makes the warning unmissable.
///
/// Two steps on purpose. Picking a card is a list; agreeing to spend real money
/// is not something a list row should be able to do by accident, so the amount,
/// the biller and the plain fact that the money leaves the account are said
/// again on a second screen, behind a press-and-hold.
struct WayProvingCardPicker: View {
    let cards: [TestCard]
    let onChoose: (TestCard) -> Void
    let onCancel: () -> Void

    @State private var chosen: TestCard?

    var body: some View {
        NavigationStack {
            Group {
                if let chosen {
                    WayProvingConfirmStep(
                        card: chosen,
                        onConfirm: { onChoose(chosen) },
                        onBack: { self.chosen = nil }
                    )
                } else {
                    cardList
                }
            }
            .navigationTitle(chosen == nil ? "Choose a Card" : "Confirm Real Payment")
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
            Section {
                ForEach(cards) { card in
                    Button {
                        chosen = card
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(card.displayNumber)
                                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                                    .foregroundStyle(.primary)
                                HStack(spacing: 6) {
                                    Text(card.brand.rawValue)
                                    Text("·")
                                    Text("Exp \(card.formattedExpiry)")
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            } header: {
                Text("\(cards.count) card\(cards.count == 1 ? "" : "s")")
            } footer: {
                Text("One real \(WayAmount.fifty.label) payment will be sent with whichever card you pick. Its PPSR result is not affected, whatever the bank says — only a PPSR check decides that.")
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// The second step: the warning, and a press-and-hold to commit.
private struct WayProvingConfirmStep: View {
    let card: TestCard
    let onConfirm: () -> Void
    let onBack: () -> Void

    /// How long the button must be held. Long enough that it cannot be a
    /// mis-tap, short enough that it is not a puzzle.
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
                    }
                    Text("\(WayAmount.fifty.label) will be taken from \(card.brand.rawValue) \(card.displayNumber) and paid to the PayWay biller. This is a genuine payment on the live site — it is not a test, and it cannot be undone from inside this app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("It exists to answer one question no other check can: whether a payment actually completes. A decline answers it just as well as a receipt.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }

            Section {
                row("Amount", WayAmount.fifty.label)
                row("Card", "\(card.brand.rawValue) \(card.displayNumber)")
                row("Biller", "PayWay · Monash Health")
                row("Card's result", "Unchanged, whatever happens")
            } header: {
                Text("What will happen")
            }

            Section {
                holdButton
                Button("Back") { onBack() }
                    .foregroundStyle(.secondary)
            } footer: {
                Text("Hold the button for a moment to send it. A single tap will not.")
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
                Image(systemName: didCommit ? "checkmark" : "dollarsign.circle.fill")
                Text(didCommit ? "Sending…" : isHolding ? "Keep holding…" : "Hold to Pay \(WayAmount.fifty.label) For Real")
                    .font(.headline)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.red)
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
        .accessibilityLabel("Hold to pay \(WayAmount.fifty.label) for real")
        .accessibilityHint("Sends one genuine payment to prove a payment can complete")
        .accessibilityAddTraits(.isButton)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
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
