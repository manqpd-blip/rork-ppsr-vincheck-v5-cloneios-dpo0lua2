import SwiftUI

/// The three small buttons every card row carries, side by side on its
/// right: a PPSR shield, a PayWay card, and a BoatFacts sailboat.
///
/// Quiet by design — a faint engraved circle, a low-contrast symbol, nothing
/// that could be mistaken for the row's own badges or the result. Tapping one
/// runs that single card on its own through that system, as a one-card batch
/// with all the guards a run has. The buttons never touch the card's result
/// by themselves; whatever the run finds lands through the normal rules.
struct CardActionButtons: View {
    let vm: AutomationViewModel
    let card: TestCard

    /// Pins the PayWay button's amount — the Verify list runs $20. Nil means
    /// the mode bar's chosen amount, like every other PayWay path.
    var wayAmountOverride: WayAmount? = nil

    var body: some View {
        HStack(spacing: 6) {
            CardActionButton(vm: vm, card: card, mode: .ppsr, amount: nil)
            CardActionButton(vm: vm, card: card, mode: .way, amount: wayAmountOverride)
            CardActionButton(vm: vm, card: card, mode: .boatFacts, amount: nil)
        }
        .fixedSize()
    }
}

/// One engraved circle. PPSR carries the shield the runs use everywhere else;
/// PayWay carries the card; BoatFacts carries the sailboat.
private struct CardActionButton: View {
    let vm: AutomationViewModel
    let card: TestCard
    let mode: CardRunMode
    let amount: WayAmount?

    /// True while this exact card's single PayWay check is in flight: the
    /// button shows the work and refuses a second tap that could only ask for
    /// a second charge on a card already mid-payment.
    private var wayCheckInFlight: Bool {
        mode == .way && vm.isWayCheckRunning(for: card)
    }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            vm.runSingleCard(card, mode: mode, amount: amount)
        } label: {
            Group {
                if wayCheckInFlight {
                    ProgressView().tint(tint)
                } else {
                    Image(systemName: glyph)
                }
            }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background {
                    Circle()
                        .fill(Color.primary.opacity(0.045))
                        .overlay {
                            // The "engraved" edge: light from above, shadow
                            // below, both hairline-thin.
                            Circle().strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.35),
                                        Color.black.opacity(0.20),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.8
                            )
                        }
                        .overlay {
                            if vm.isRunning {
                                Circle().fill(Color.primary.opacity(0.04))
                            }
                        }
                }
        }
        .buttonStyle(EngravedCircleButtonStyle())
        // A wave already owns the queue — tapping would only log and no-op.
        // Disable so the engraved look matches the real behaviour.
        .disabled(wayCheckInFlight || vm.isRunning)
        .accessibilityLabel(wayCheckInFlight
            ? "PayWay check running on \(card.brand.rawValue) \(card.displayNumber)"
            : "\(mode.label) — run \(card.brand.rawValue) \(card.displayNumber)")
        .accessibilityHint(wayCheckInFlight
            ? "A PayWay payment is going through on this card"
            : vm.isRunning
                ? "A run is in progress — start this card when the wave ends"
                : "Runs this card on its own")
    }

    private var glyph: String {
        switch mode {
        case .ppsr: "checkmark.shield"
        case .way: "creditcard"
        case .boatFacts: "sailboat.fill"
        default: "creditcard"
        }
    }

    private var tint: Color {
        switch mode {
        case .ppsr: .teal
        case .way: .green
        case .boatFacts: .cyan
        default: .green
        }
    }
}

/// The press: the symbol brightens and the circle settles a touch, then
/// springs back. Small, because the buttons are.
struct EngravedCircleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 1.0 : 0.6)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
