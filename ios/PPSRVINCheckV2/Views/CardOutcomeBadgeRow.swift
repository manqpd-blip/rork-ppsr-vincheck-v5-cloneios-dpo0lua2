import SwiftUI

/// The quiet badges — and any PPSR vs BoatFacts conflict banner — that sit
/// under a card's result on every list and detail strip.
struct CardOutcomeBadgeRow: View {
    let card: TestCard
    var vm: AutomationViewModel? = nil
    /// Disabled only inside `WorkingCardsView`'s copy-on-tap button label,
    /// where a sibling action button handles the tap outside the outer button.
    var interactiveConflictBadge: Bool = true
    /// Shown under the badges. Off in dense lists, where the badges'
    /// smallness is doing the same work.
    var showsDisclaimer: Bool = false

    var body: some View {
        let payments = card.paymentHistory.isEmpty
            ? (card.paymentBadge.map { [$0] } ?? [])
            : Array(card.paymentHistory.prefix(5))
        let stored = card.outcomeBadges.filter { $0.source == .stored }
        let hasConflict = card.registerConflict != nil

        if hasConflict || !payments.isEmpty || !stored.isEmpty || card.prestige != .none {
            VStack(alignment: .leading, spacing: 4) {
                if hasConflict {
                    RegisterConflictBadge(
                        vm: vm,
                        card: card,
                        style: .full,
                        isInteractive: interactiveConflictBadge
                    )
                }
                if !payments.isEmpty || !stored.isEmpty {
                    FlowLayout(spacing: 6, lineSpacing: 5) {
                        ForEach(Array(payments.enumerated()), id: \.offset) { _, payment in
                            PayWayAmountBadge(badge: payment)
                        }
                        ForEach(stored) { badge in
                            CardOutcomeBadgeCapsule(badge: badge)
                        }
                    }
                }
                CardPrestigeCaption(prestige: card.prestige)
                if showsDisclaimer {
                    Text(CardOutcomeBadge.disclaimer)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}

/// Custom button style so taps on conflict and BIN badges inside a
/// `NavigationLink` row claim the press instead of pushing the card page.
struct ConflictBadgeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Shown whenever a card's latest conclusive PPSR check and latest conclusive
/// BoatFacts report disagree. Tapping offers to mark the card's 6-digit BIN
/// as not compatible with BoatFacts, PPSR, or both tests.
struct RegisterConflictBadge: View {
    enum Style {
        case full
        case compact
        case actionIcon
    }

    var vm: AutomationViewModel?
    let card: TestCard
    var style: Style = .full
    var isInteractive: Bool = true

    @State private var showingDialog = false
    private let store = BINCompatibilityStore.shared

    var body: some View {
        if let conflict = card.registerConflict {
            if isInteractive, let vm {
                Button {
                    showingDialog = true
                } label: {
                    badgeFace(for: conflict, canPrompt: true)
                }
                .buttonStyle(ConflictBadgeButtonStyle())
                .accessibilityLabel("\(conflict.shortLabel). Tap to mark BIN \(card.binPrefix) compatibility.")
                .confirmationDialog(
                    "PPSR & BoatFacts Conflict · BIN \(card.binPrefix)",
                    isPresented: $showingDialog,
                    titleVisibility: .visible
                ) {
                    dialogButtons(for: conflict, vm: vm)
                } message: {
                    Text("\(conflict.detailSummary) If BIN \(card.binPrefix) is not compatible with one or both tests, mark it below.")
                }
            } else {
                badgeFace(for: conflict, canPrompt: false)
                    .accessibilityLabel(conflict.shortLabel)
            }
        }
    }

    @ViewBuilder
    private func badgeFace(for conflict: RegisterConflict, canPrompt: Bool) -> some View {
        let currentTests = store.incompatibleTests(for: card.binPrefix)
        let isExplainedByBIN = currentTests.contains(conflict.failedRegister)

        switch style {
        case .full:
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .bold))
                Text(conflict.shortLabel)
                    .font(.system(size: 10, weight: .bold))
                    .lineLimit(1)
                if canPrompt && !isExplainedByBIN {
                    Text("· BIN?")
                        .font(.system(size: 10, weight: .heavy))
                        .lineLimit(1)
                        .fixedSize()
                        .underline()
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.orange.opacity(isExplainedByBIN ? 0.12 : 0.20), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.orange.opacity(isExplainedByBIN ? 0.28 : 0.55), lineWidth: 0.75)
            )
            .foregroundStyle(.orange)

        case .compact:
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9, weight: .bold))
                Text("Conflict")
                    .font(.system(size: 10, weight: .heavy))
                    .lineLimit(1)
            }
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.orange.opacity(0.18), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.orange.opacity(0.5), lineWidth: 0.75)
            )
            .foregroundStyle(.orange)

        case .actionIcon:
            ZStack {
                Circle()
                    .fill(Color.orange.opacity(0.16))
                Circle()
                    .strokeBorder(Color.orange.opacity(0.55), lineWidth: 0.8)
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.orange)
            }
            .frame(width: 28, height: 28)
            .fixedSize()
            .contentShape(Circle())
        }
    }

    @ViewBuilder
    private func dialogButtons(for conflict: RegisterConflict, vm: AutomationViewModel) -> some View {
        let currentTests = store.incompatibleTests(for: card.binPrefix)
        switch conflict {
        case .ppsrPassedBoatFactsDeclined:
            Button("Not Compatible with BoatFacts") {
                vm.setBINIncompatibility(for: card, tests: [.boatFacts])
            }
            Button("Not Compatible with PPSR") {
                vm.setBINIncompatibility(for: card, tests: [.ppsr])
            }
            Button("Not Compatible with Either Test (Both)") {
                vm.setBINIncompatibility(for: card, tests: [.ppsr, .boatFacts])
            }
        case .boatFactsPaidPPSRFailed:
            Button("Not Compatible with PPSR") {
                vm.setBINIncompatibility(for: card, tests: [.ppsr])
            }
            Button("Not Compatible with BoatFacts") {
                vm.setBINIncompatibility(for: card, tests: [.boatFacts])
            }
            Button("Not Compatible with Either Test (Both)") {
                vm.setBINIncompatibility(for: card, tests: [.ppsr, .boatFacts])
            }
        }
        if !currentTests.isEmpty {
            Button("Clear BIN \(card.binPrefix) Restriction") {
                vm.setBINIncompatibility(for: card, tests: [])
            }
        }
        Button("Cancel", role: .cancel) {}
    }
}

/// Compact tag shown on any card whose 6-digit BIN is marked not compatible
/// with PPSR, BoatFacts, or both tests.
struct BINIncompatibilityBadge: View {
    let bin: String
    var onDarkPlate: Bool = false

    private let store = BINCompatibilityStore.shared

    var body: some View {
        if let label = store.badgeLabel(for: bin) {
            let tests = store.incompatibleTests(for: bin)
            let icon: String = if tests.contains(.ppsr) && tests.contains(.boatFacts) {
                "nosign"
            } else if tests.contains(.boatFacts) {
                "sailboat"
            } else {
                "xmark.shield"
            }

            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 8, weight: .bold))
                Text(label)
                    .font(.caption2.weight(.heavy))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                (onDarkPlate ? Color.black.opacity(0.24) : Color.orange.opacity(0.14)),
                in: Capsule()
            )
            .foregroundStyle(.orange)
        }
    }
}

/// Reusable context-menu submenu to mark or clear BIN compatibility on any card.
struct BINCompatibilityMenu: View {
    let vm: AutomationViewModel
    let card: TestCard

    private let store = BINCompatibilityStore.shared

    var body: some View {
        let bin = card.binPrefix
        if !bin.isEmpty {
            let current = store.incompatibleTests(for: bin)
            Menu {
                Button {
                    vm.setBINIncompatibility(for: card, tests: [.ppsr])
                } label: {
                    Label(
                        current == [.ppsr] ? "Not Compatible with PPSR (Current)" : "Not Compatible with PPSR",
                        systemImage: "xmark.shield"
                    )
                }
                Button {
                    vm.setBINIncompatibility(for: card, tests: [.boatFacts])
                } label: {
                    Label(
                        current == [.boatFacts] ? "Not Compatible with BoatFacts (Current)" : "Not Compatible with BoatFacts",
                        systemImage: "sailboat"
                    )
                }
                Button {
                    vm.setBINIncompatibility(for: card, tests: [.ppsr, .boatFacts])
                } label: {
                    Label(
                        current == [.ppsr, .boatFacts]
                            ? "Not Compatible with Either Test (Current)"
                            : "Not Compatible with Either Test (Both)",
                        systemImage: "nosign"
                    )
                }
                if !current.isEmpty {
                    Divider()
                    Button {
                        vm.setBINIncompatibility(for: card, tests: [])
                    } label: {
                        Label("Clear BIN \(bin) Restriction", systemImage: "checkmark.circle")
                    }
                }
            } label: {
                Label("BIN \(bin) Compatibility", systemImage: "exclamationmark.triangle")
            }
        }
    }
}

/// A green circle with the amount, or a red circle struck through.
struct PayWayAmountBadge: View {
    let badge: CardPaymentBadge

    var body: some View {
        ZStack {
            Circle()
                .fill(badge.isPaid ? Color.green : Color.red)
            Text(badge.amountFigureLabel)
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .padding(4)
            if !badge.isPaid {
                Rectangle()
                    .fill(.white)
                    .frame(height: 2)
                    .rotationEffect(.degrees(-28))
                    .padding(.horizontal, 3)
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityLabel(accessibility)
    }

    private var accessibility: String {
        if badge.isPaid {
            return "PayWay paid \(badge.amountFigureLabel). \(CardOutcomeBadge.disclaimer)."
        }
        return "PayWay not paid \(badge.amountFigureLabel). \(CardOutcomeBadge.disclaimer)."
    }
}

/// One tokenisation badge.
struct CardOutcomeBadgeCapsule: View {
    let badge: CardOutcomeBadge

    private var tint: Color { badge.tone.color }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: badge.source.iconName)
                .font(.system(size: 9, weight: .bold))
            Text(badge.capsuleText)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.13), in: Capsule())
        .foregroundStyle(tint)
        .accessibilityLabel("\(badge.source.label) \(badge.capsuleText). \(CardOutcomeBadge.disclaimer).")
    }
}

/// The badge that marks a fail nobody is going to argue with again.
struct FailConfirmedBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 9, weight: .bold))
            Text(FailSettlement.badge)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.4)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.red.opacity(0.13), in: Capsule())
        .foregroundStyle(.red)
    }
}
