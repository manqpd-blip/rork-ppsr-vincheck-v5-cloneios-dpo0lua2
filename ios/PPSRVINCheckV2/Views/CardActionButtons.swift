import SwiftUI

/// The three small buttons every card row carries, side by side on its
/// right: a PPSR shield, a PayWay card (with amount), and a BoatFacts sailboat.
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
    /// the chosen PayWay amount (`vm.wayAmount`).
    var wayAmountOverride: WayAmount? = nil

    var body: some View {
        HStack(spacing: 6) {
            CardActionButton(vm: vm, card: card, mode: .ppsr, amount: nil)
            CardActionButton(vm: vm, card: card, mode: .way, amount: wayAmountOverride ?? vm.wayAmount)
            CardActionButton(vm: vm, card: card, mode: .boatFacts, amount: nil)
        }
        .fixedSize()
    }
}

/// One engraved control. PPSR carries the shield; PayWay carries the card plus
/// its charge amount; BoatFacts carries the sailboat.
private struct CardActionButton: View {
    let vm: AutomationViewModel
    let card: TestCard
    let mode: CardRunMode
    let amount: WayAmount?

    /// True while this exact card's single PayWay check is in flight.
    private var wayCheckInFlight: Bool {
        mode == .way && vm.isWayCheckRunning(for: card)
    }

    /// True while this exact card's BoatFacts report is in flight.
    private var boatFactsInFlight: Bool {
        mode == .boatFacts && vm.isBoatFactsCheckRunning(for: card)
    }

    private var inFlight: Bool { wayCheckInFlight || boatFactsInFlight }

    /// PPSR single-card busy uses `.testing` the same way the other modes use
    /// their in-flight sets.
    private var ppsrInFlight: Bool {
        mode == .ppsr && card.status == .testing
    }

    private var payWayAmount: WayAmount {
        amount ?? vm.wayAmount
    }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            vm.runSingleCard(card, mode: mode, amount: mode == .way ? payWayAmount : amount)
        } label: {
            Group {
                if inFlight || ppsrInFlight {
                    ProgressView().tint(tint)
                } else if mode == .way {
                    VStack(spacing: 1) {
                        Image(systemName: glyph)
                            .font(.system(size: 10, weight: .semibold))
                        Text(payWayAmount.label)
                            .font(.system(size: 8, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(tint)
                } else if mode == .boatFacts {
                    VStack(spacing: 1) {
                        Image(systemName: glyph)
                            .font(.system(size: 10, weight: .semibold))
                        Text(BoatFactsRunner.amountLabel)
                            .font(.system(size: 8, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(tint)
                } else {
                    Image(systemName: glyph)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                }
            }
                .frame(width: (mode == .way || mode == .boatFacts) ? 36 : 28, height: (mode == .way || mode == .boatFacts) ? 32 : 28)
                .background {
                    RoundedRectangle(cornerRadius: (mode == .way || mode == .boatFacts) ? 10 : 14, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                        .overlay {
                            RoundedRectangle(cornerRadius: mode == .way ? 10 : 14, style: .continuous)
                                .strokeBorder(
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
                            if vm.isBusyRunning && !inFlight && !ppsrInFlight {
                                RoundedRectangle(cornerRadius: (mode == .way || mode == .boatFacts) ? 10 : 14, style: .continuous)
                                    .fill(Color.primary.opacity(0.04))
                            }
                        }
                }
        }
        .buttonStyle(EngravedCircleButtonStyle())
        .disabled(inFlight || ppsrInFlight || vm.isBusyRunning)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityHint(accessibilityHint)
    }

    private var accessibilityTitle: String {
        if wayCheckInFlight {
            return "PayWay \(payWayAmount.label) running on \(card.brand.rawValue) \(card.displayNumber)"
        }
        if boatFactsInFlight {
            return "BoatFacts \(BoatFactsRunner.amountLabel) running on \(card.brand.rawValue) \(card.displayNumber)"
        }
        if ppsrInFlight {
            return "PPSR running on \(card.brand.rawValue) \(card.displayNumber)"
        }
        if mode == .way {
            return "PayWay \(payWayAmount.label) — run \(card.brand.rawValue) \(card.displayNumber)"
        }
        if mode == .boatFacts {
            return "BoatFacts \(BoatFactsRunner.amountLabel) — run \(card.brand.rawValue) \(card.displayNumber)"
        }
        return "\(mode.label) — run \(card.brand.rawValue) \(card.displayNumber)"
    }

    private var accessibilityHint: String {
        if wayCheckInFlight {
            return "A PayWay \(payWayAmount.label) payment is going through on this card"
        }
        if boatFactsInFlight {
            return "A BoatFacts hull report is going through on this card"
        }
        if ppsrInFlight {
            return "A PPSR check is going through on this card"
        }
        if vm.isBusyRunning {
            return "A run is in progress — start this card when the wave ends"
        }
        if mode == .way {
            return "Charges this card \(payWayAmount.label) on PayWay"
        }
        if mode == .boatFacts {
            return "Buys a \(BoatFactsRunner.amountLabel) BoatFacts hull report"
        }
        return "Runs this card on its own"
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
        case .ppsr: ConsoleTheme.process
        case .way: .green
        case .boatFacts: ConsoleTheme.routePreferred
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
