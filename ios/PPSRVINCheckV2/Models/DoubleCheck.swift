import Foundation

/// When a failed PPSR card gets its second opinion.
nonisolated enum DoubleCheckTiming: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Every fail is collected and checked once the run has finished.
    case endOfRun
    /// A fail is checked the moment it happens.
    case immediately

    var id: String { rawValue }

    var label: String {
        switch self {
        case .endOfRun: "At the end of the run"
        case .immediately: "As soon as a card fails"
        }
    }

    var detail: String {
        switch self {
        case .endOfRun:
            "Every card that failed is checked in one pass afterwards, so the run itself stays at full speed."
        case .immediately:
            "The second opinion happens as each fail lands, so the queue is never out of date."
        }
    }

    var icon: String {
        switch self {
        case .endOfRun: "flag.pattern.checkered"
        case .immediately: "bolt.fill"
        }
    }
}

/// What the second opinion found, once it had finished asking.
nonisolated enum DoubleCheckVerdict: String, Sendable, Equatable {
    /// The bank accepted the card, so the PPSR fail is in doubt.
    case alive
    /// The bank refused it too. The fail is confirmed.
    case confirmed
    /// Nothing conclusive. The card is left exactly as it was found.
    case unclear
}

/// A fail that has been through the whole argument and come out the same way.
///
/// The end of the second-opinion loop. A card fails PPSR, the bank contradicts
/// it, the card is re-tested, and PPSR fails it again — at which point there is
/// nothing left to ask. Without this the same card would be offered to the bank
/// after every fail forever, and a card the bank always accepts would bounce
/// between the queue and the fail list indefinitely, paying for a report each
/// time round.
nonisolated struct FailSettlement: Sendable, Equatable {
    let settledAt: Date
    /// What the second report said, so the card page can show the final word.
    let reason: String
    /// What the bank had claimed, kept so the disagreement stays legible.
    let contradicted: String

    init(settledAt: Date = Date(), reason: String = "", contradicted: String = "") {
        self.settledAt = settledAt
        self.reason = reason
        self.contradicted = contradicted
    }

    /// The short badge every list draws.
    static let badge = "FAIL CONFIRMED"

    /// One sentence for the card page.
    var explanation: String {
        // `contradicted` often carries the DeathCertaintyPolicy snap summary
        // (e.g. "3/4 failed (PPSR, BoatFacts, Tokenise)") for certain-dead seals.
        if contradicted.contains("/\(DeathCertaintyPolicy.systemsCount) failed") {
            var text = "This card is certain-dead — \(contradicted)"
            if !reason.isEmpty, reason != contradicted { text += ". \(reason)" }
            return text + ". It will not be sent for another second opinion and is blocked from future imports."
        }
        var text = "This card failed a report check, the payment service disagreed, and a second report failed it again"
        if !reason.isEmpty { text += " (\(reason))" }
        return text + ". It will not be sent for another second opinion."
    }

    func storageDictionary() -> [String: Any] {
        [
            "settledAt": settledAt.timeIntervalSince1970,
            "reason": reason,
            "contradicted": contradicted,
        ]
    }

    init?(storage: [String: Any]) {
        guard let settledAt = storage["settledAt"] as? TimeInterval else { return nil }
        self.settledAt = Date(timeIntervalSince1970: settledAt)
        self.reason = storage["reason"] as? String ?? ""
        self.contradicted = storage["contradicted"] as? String ?? ""
    }
}

/// The mark a rescued card carries until it has actually been re-tested.
///
/// Kept beside the card's status rather than inside it. A rescued card *is*
/// untested — it is back in the queue and waiting its turn, and every rule the
/// app has about queues, expiry and spending already says the right thing about
/// an untested card. All that is missing is why it is there, which is this.
nonisolated struct RetestMark: Sendable, Equatable {
    let markedAt: Date
    /// What the payment service stored it as, when it said.
    let accountCode: String
    /// The PPSR wording this contradicts, kept so the card page can show both.
    let contradicts: String

    init(markedAt: Date = Date(), accountCode: String = "", contradicts: String = "") {
        self.markedAt = markedAt
        self.accountCode = accountCode
        self.contradicts = contradicts
    }

    /// The short badge every list draws.
    static let badge = "NEEDS RE-TEST"

    /// One sentence for the card page.
    var explanation: String {
        if accountCode.isEmpty,
           contradicts.localizedStandardContains("passed") || contradicts.localizedStandardContains("BoatFacts") {
            return "\(contradicts). It is back in the queue for another report."
        }
        var text = "PPSR failed this card, but the payment service accepted it"
        if !accountCode.isEmpty { text += " and stored it as \(accountCode)" }
        return text + ". It is back in the queue for another report."
    }

    func storageDictionary() -> [String: Any] {
        [
            "markedAt": markedAt.timeIntervalSince1970,
            "accountCode": accountCode,
            "contradicts": contradicts,
        ]
    }

    init?(storage: [String: Any]) {
        guard let markedAt = storage["markedAt"] as? TimeInterval else { return nil }
        self.markedAt = Date(timeIntervalSince1970: markedAt)
        self.accountCode = storage["accountCode"] as? String ?? ""
        self.contradicts = storage["contradicts"] as? String ?? ""
    }
}
