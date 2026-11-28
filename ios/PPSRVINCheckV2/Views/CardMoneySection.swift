import SwiftUI

/// The colour language money states speak in.
///
/// Kept deliberately clear of the stored/dead colours the rest of the card page
/// uses: those describe what a card *is*, these describe what has *happened to
/// somebody's money*, and confusing the two on a glance is how the wrong button
/// gets pressed.
nonisolated enum MoneyTint {
    /// A hold that is still open — the money is reachable but untaken.
    static let held = Color(red: 0.85, green: 0.62, blue: 0.16)
    /// Money that has actually moved.
    static let captured = Color(red: 0.16, green: 0.62, blue: 0.42)
    /// Money let go: a hold released rather than taken. Never money given
    /// back, which is not something this app can do.
    static let released = Color(red: 0.42, green: 0.46, blue: 0.53)
    /// The bank said no.
    static let declined = Color(red: 0.80, green: 0.25, blue: 0.28)
    /// Nobody knows what happened.
    static let unclear = Color(red: 0.85, green: 0.52, blue: 0.13)

    static func forRecord(_ record: MoneyActionRecord) -> Color {
        switch record.outcome {
        case .declined: declined
        case .undetermined: unclear
        case .failed: .secondary
        case .succeeded:
            switch record.kind {
            case .hold: record.isSettled ? released : held
            case .release: released
            case .charge, .capture: captured
            }
        }
    }
}

// MARK: - The actions row

/// Charge and Hold, across the top of the card.
///
/// Actions that cannot apply to this card are absent rather than greyed out, so
/// the row only ever offers something real. A card with no stored code shows
/// nothing at all, with one line saying why.
///
/// There is no Refund: whatever this app records is final, and a charge it has
/// taken cannot be given back from here.
struct CardMoneyActionsRow: View {
    let card: TestCard
    let ledger: MoneyLedger
    let onCharge: () -> Void
    let onHold: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if MoneyLedger.accountCode(for: card) == nil {
                Label(
                    "Store this card with the payment service first — money actions need the code it gives back.",
                    systemImage: "lock.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    if let amount = MoneyLedger.chargeAmount(for: card) {
                        MoneyActionPill(
                            title: "Charge \(MoneyAmount.display(amount))",
                            icon: "arrow.down.circle.fill",
                            tint: MoneyTint.captured,
                            isRunning: isRunning(.charge),
                            isEnabled: !ledger.isBusy,
                            action: onCharge
                        )
                    }

                    MoneyActionPill(
                        title: "Hold \(MoneyAmount.display(MoneyLedger.livenessHoldAmount))",
                        icon: "bolt.circle.fill",
                        tint: MoneyTint.held,
                        isRunning: isRunning(.hold) || isRunning(.release),
                        isEnabled: !ledger.isBusy,
                        action: onHold
                    )
                }

                if MoneyLedger.chargeAmount(for: card) == nil {
                    Text("No pay price on this card, so there is nothing to charge it for. A hold still works.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("The hold is placed and let go straight away — it proves the card is live and funded without taking anything.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func isRunning(_ kind: MoneyActionKind) -> Bool {
        ledger.isBusy(cardID: card.id) && ledger.busyKind == kind
    }
}

/// One action, as a pill that presses firmly and taps back.
struct MoneyActionPill: View {
    let title: String
    let icon: String
    let tint: Color
    let isRunning: Bool
    let isEnabled: Bool
    let action: () -> Void

    @State private var isPressed: Bool = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.caption)
                    Text(title)
                        .font(.system(.caption, design: .rounded, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(isEnabled || isRunning ? tint : Color.secondary)

                if isRunning {
                    MoneyProgressLine(tint: tint)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(
                (isEnabled || isRunning ? tint : Color.secondary).opacity(isPressed ? 0.26 : 0.13),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(tint.opacity(isRunning ? 0.5 : 0.18), lineWidth: 0.75)
            )
            .scaleEffect(isPressed ? 0.95 : 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .sensoryFeedback(.impact(weight: .medium), trigger: isPressed) { _, pressed in pressed }
        .animation(.spring(response: 0.28, dampingFraction: 0.62), value: isPressed)
        .animation(.easeInOut(duration: 0.2), value: isRunning)
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if isEnabled { isPressed = true } }
                .onEnded { _ in isPressed = false }
        )
    }
}

/// A slim line that fills while a request is out.
///
/// A spinner says "something is happening"; this says "this takes a moment and
/// the moment is being spent". The service answers in one to four seconds, so
/// the fill is paced to land a little short and finish when the answer does.
struct MoneyProgressLine: View {
    let tint: Color

    @State private var progress: CGFloat = 0.04

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(tint.opacity(0.2))
                Capsule()
                    .fill(tint)
                    .frame(width: max(2, geometry.size.width * progress))
            }
        }
        .frame(height: 3)
        .onAppear {
            withAnimation(.easeOut(duration: 4.2)) { progress = 0.93 }
        }
        .accessibilityLabel("Working")
    }
}

// MARK: - Open hold

/// A hold that is still open, with what is left of its life and the two ways
/// out of it.
struct CardHoldRow: View {
    let hold: MoneyActionRecord
    let onCapture: () -> Void
    let onRelease: () -> Void
    let isBusy: Bool

    @State private var isPulsing: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "pause.circle.fill")
                    .font(.title3)
                    .foregroundStyle(MoneyTint.held)
                    .opacity(isPulsing ? 0.55 : 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(hold.formattedAmount) on hold")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MoneyTint.held)
                    Text(expiryText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }

            // A lapsed hold cannot be captured or released — the service
            // refuses both. Offering the buttons anyway only manufactures a
            // rejected request and a confusing history line.
            if hold.hasLapsed() {
                Text("There is nothing left to press. The bank released this on its own when it lapsed.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    MoneyActionPill(
                        title: "Take \(hold.formattedAmount)",
                        icon: "checkmark.circle.fill",
                        tint: MoneyTint.captured,
                        isRunning: false,
                        isEnabled: !isBusy,
                        action: onCapture
                    )
                    MoneyActionPill(
                        title: "Let it go",
                        icon: "arrow.uturn.backward.circle.fill",
                        tint: MoneyTint.released,
                        isRunning: false,
                        isEnabled: !isBusy,
                        action: onRelease
                    )
                }
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                isPulsing = true
            }
        }
    }

    private var expiryText: String {
        guard let expiresAt = hold.expiresAt else {
            return "No expiry given — take it or let it go when you are ready."
        }
        if hold.hasLapsed() {
            return "This hold has lapsed. The bank will have let the money go on its own."
        }
        // Left open long enough and the service charges a penalty for it, so
        // the countdown is stated rather than tucked away.
        return "Lapses \(expiresAt.formatted(.relative(presentation: .named))) — settle it before then"
    }
}

// MARK: - Unclear money action

/// An unclear money action, with the one button that can settle it.
///
/// Without this a charge that came back unclear was recorded and then
/// permanently unknowable from inside the app: the only way to find out what
/// had happened to the money was to log in to the payment service by hand.
struct MoneyStatusCheckRow: View {
    let record: MoneyActionRecord
    let isChecking: Bool
    let onCheck: () -> Void

    var body: some View {
        UnclearAnswerBanner(
            title: "\(record.kind.rawValue) of \(record.formattedAmount) came back unclear",
            detail: record.message
                ?? "The payment service did not say whether this went through.",
            isChecking: isChecking,
            onCheck: onCheck
        )
    }
}

// MARK: - Unclear banner

/// The one treatment an unclear answer is allowed to have.
///
/// Amber, plain-spoken, and explicit that the app has *not* re-asked and will
/// not on its own. It must never be mistakable for a verdict — reporting an
/// unclear answer as a working card is the exact fault this whole screen exists
/// to make impossible.
struct UnclearAnswerBanner: View {
    let title: String
    let detail: String
    let isChecking: Bool
    let onCheck: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(MoneyTint.unclear)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(MoneyTint.unclear)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text("Nothing has been re-sent. The app never re-asks on its own — pressing this is the only thing that does.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            Button(action: onCheck) {
                HStack(spacing: 6) {
                    if isChecking {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise.circle")
                    }
                    Text(isChecking ? "Checking\u{2026}" : "Check status now")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(MoneyTint.unclear, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isChecking)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MoneyTint.unclear.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(MoneyTint.unclear.opacity(0.3), lineWidth: 0.75)
        )
    }
}

// MARK: - History

/// One money action, as a history line.
struct MoneyHistoryRow: View {
    let record: MoneyActionRecord

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: record.kind.icon)
                .font(.subheadline)
                .foregroundStyle(MoneyTint.forRecord(record))
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(record.kind.pastTense)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MoneyTint.forRecord(record))
                    if !record.formattedAmount.isEmpty {
                        AnimatedAmount(
                            amount: record.amount,
                            tint: MoneyTint.forRecord(record),
                            isStruckThrough: isGivenBack
                        )
                    }
                    if record.outcome != .succeeded {
                        Text(record.outcome.rawValue)
                            .font(.system(size: 9, weight: .heavy, design: .rounded))
                            .foregroundStyle(MoneyTint.forRecord(record))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(MoneyTint.forRecord(record).opacity(0.14), in: Capsule())
                    }
                }

                Text(record.timestamp.formatted(DateFormatting.mediumDateTime))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                if let message = record.message, !message.isEmpty {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                if let reference = visibleReference {
                    Text(reference)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    /// A released hold reads as money that never actually left.
    private var isGivenBack: Bool {
        record.kind == .release || (record.kind == .hold && record.isSettled)
    }

    /// The service's own reference, so any line here can be traced back.
    private var visibleReference: String? {
        let code = record.paymentCode ?? record.authorizationCode
        guard let code, !code.isEmpty else { return nil }
        return code
    }
}

/// An amount that counts up from zero when it lands.
struct AnimatedAmount: View {
    let amount: String
    let tint: Color
    var isStruckThrough: Bool = false

    @State private var shown: Double = 0

    var body: some View {
        Text(shown, format: .currency(code: MoneyAmount.currencyCode))
            .font(.system(.subheadline, design: .monospaced, weight: .bold))
            .foregroundStyle(tint)
            .strikethrough(isStruckThrough, color: tint.opacity(0.7))
            .contentTransition(.numericText(value: shown))
            .onAppear {
                withAnimation(.easeOut(duration: 0.55)) {
                    shown = MoneyAmount.plainValue(amount)
                }
            }
    }
}

// MARK: - List badge

/// A small amount badge for a card in a list.
///
/// Enough to tell a charged card from a held one without opening either.
struct CardMoneyBadge: View {
    let cardID: String
    let ledger: MoneyLedger

    var body: some View {
        if let summary {
            HStack(spacing: 3) {
                Image(systemName: summary.icon)
                    .font(.system(size: 8, weight: .bold))
                Text(summary.text)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(summary.tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(summary.tint.opacity(0.13), in: Capsule())
            .accessibilityLabel(summary.spoken)
        }
    }

    private struct Summary {
        let icon: String
        let text: String
        let tint: Color
        let spoken: String
    }

    private var summary: Summary? {
        if let hold = ledger.openHold(for: cardID) {
            return Summary(
                icon: "pause.circle.fill",
                text: hold.formattedAmount,
                tint: MoneyTint.held,
                spoken: "\(hold.formattedAmount) on hold"
            )
        }
        let moved = ledger.records(for: cardID).reduce(Decimal.zero) { $0 + $1.movedAmount }
        guard moved > 0 else { return nil }
        return Summary(
            icon: "arrow.down.circle.fill",
            text: MoneyAmount.display(moved),
            tint: MoneyTint.captured,
            spoken: "\(MoneyAmount.display(moved)) charged"
        )
    }
}
