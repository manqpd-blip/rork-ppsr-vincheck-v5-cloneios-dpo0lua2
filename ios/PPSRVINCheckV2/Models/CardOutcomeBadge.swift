import Foundation

/// How loud a secondary badge reads, named by meaning rather than by colour.
///
/// The colour itself lives in `CardBrand+Appearance`, with every other colour
/// in the app. A model that named `.teal` would put a palette inside the data
/// and give two screens two different ways to disagree about it.
nonisolated enum CardBadgeTone: String, Sendable, Codable {
    /// Money actually moved.
    case paid
    /// The payment service is holding the card.
    case stored
    /// The bank said no.
    case declined
    /// Something happened and nobody can say what.
    case unclear
    /// Nothing was ever sent, so there is nothing to report.
    case idle
}

/// Which engine produced a badge.
nonisolated enum CardBadgeSource: String, Sendable, Codable {
    case payment
    case stored

    /// What the badge calls itself on screen.
    var label: String {
        switch self {
        case .payment: "PayWay"
        case .stored: "Tokenise"
        }
    }

    var iconName: String {
        switch self {
        case .payment: "dollarsign.circle.fill"
        case .stored: "creditcard.circle.fill"
        }
    }
}

/// One secondary outcome a card carries, which has no bearing on its result.
///
/// The whole reason this type exists is the sentence in `disclaimer`. A payment
/// and a tokenisation both used to write straight into `CardStatus`, which made
/// a bank's answer to a zero-dollar request indistinguishable from a paid PPSR
/// report — and then kept the card out of every future import on the strength
/// of it. Now they land here instead: visible, tappable, and explicitly not a
/// result.
nonisolated struct CardOutcomeBadge: Sendable, Equatable, Identifiable {
    let source: CardBadgeSource
    /// The outcome's own word: "Paid", "Stored", "Declined", "Unclear".
    let label: String
    let tone: CardBadgeTone
    /// The amount for a payment, the stored code for a tokenisation. May be
    /// empty, and the capsule simply gets narrower when it is.
    let detail: String
    let at: Date

    var id: String { "\(source.rawValue)-\(at.timeIntervalSince1970)" }

    /// Said on every badge, in every report, in exactly these words.
    static let disclaimer = "Does not count toward the card's result"

    /// The capsule's text: the engine, then what it found.
    var capsuleText: String {
        detail.isEmpty ? label : "\(label) · \(detail)"
    }
}

/// The newest $Pay outcome, kept on the card so a list row can draw a badge
/// without reaching into the payment store for every visible row.
///
/// A summary, not the payment: the payment itself lives in
/// `WayPaymentRecordStore`, which is what tapping the badge opens. This is here
/// because the record store keeps five hundred rows and a card outlives that,
/// so a card whose payment has aged out of the log still remembers that one was
/// made.
nonisolated struct CardPaymentBadge: Sendable, Equatable, Codable {
    let outcome: WayPaymentOutcome
    /// Exactly as written on the form: "50.00".
    let amount: String
    /// The seven-digit reference, so the biller can be asked about this one.
    let reference: String
    let at: Date
    /// True when this attempt was a deliberate proving check whose verdict
    /// must not alter card tallies, register conflicts, or verification state.
    let isProving: Bool

    private enum CodingKeys: String, CodingKey {
        case outcome
        case amount
        case reference
        case at
        case isProving
    }

    init(
        outcome: WayPaymentOutcome,
        amount: String,
        reference: String,
        at: Date = Date(),
        isProving: Bool = false
    ) {
        self.outcome = outcome
        self.amount = amount
        self.reference = reference
        self.at = at
        self.isProving = isProving
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.outcome = try container.decode(WayPaymentOutcome.self, forKey: .outcome)
        self.amount = try container.decode(String.self, forKey: .amount)
        self.reference = try container.decode(String.self, forKey: .reference)
        self.at = try container.decode(Date.self, forKey: .at)
        self.isProving = try container.decodeIfPresent(Bool.self, forKey: .isProving) ?? false
    }

    var tone: CardBadgeTone {
        switch outcome {
        case .paid: .paid
        case .declined: .declined
        case .undetermined: .unclear
        case .failed: .idle
        }
    }

    /// Whole dollars for the circled badge, e.g. 100 from "100.00".
    var amountDollars: Int {
        let trimmed = amount.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Double(trimmed) { return Int(value.rounded()) }
        let digits = trimmed.filter { $0.isNumber || $0 == "." }
        return Int(Double(digits) ?? 0)
    }

    /// The figure drawn inside the circle.
    var amountFigureLabel: String { "\(amountDollars)" }

    /// Dollars actually paid. Zero when this ending did not move money.
    var paidDollars: Int {
        outcome == .paid ? amountDollars : 0
    }

    /// True when money moved.
    var isPaid: Bool { outcome == .paid }

    /// The amount as a person reads it, or nothing when none was recorded.
    var amountLabel: String {
        let trimmed = amount.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "" : "$\(trimmed)"
    }

    var badge: CardOutcomeBadge {
        CardOutcomeBadge(
            source: .payment,
            label: outcome.label,
            tone: tone,
            detail: amountLabel,
            at: at
        )
    }

    // MARK: - Storage

    func storageDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "outcome": outcome.rawValue,
            "amount": amount,
            "reference": reference,
            "at": at.timeIntervalSince1970,
        ]
        if isProving {
            dict["isProving"] = true
        }
        return dict
    }

    init?(storage: [String: Any]) {
        guard let raw = storage["outcome"] as? String,
              let outcome = WayPaymentOutcome(rawValue: raw),
              let at = storage["at"] as? TimeInterval else {
            return nil
        }
        self.outcome = outcome
        self.amount = storage["amount"] as? String ?? ""
        self.reference = storage["reference"] as? String ?? ""
        self.at = Date(timeIntervalSince1970: at)
        self.isProving = storage["isProving"] as? Bool ?? false
    }
}
