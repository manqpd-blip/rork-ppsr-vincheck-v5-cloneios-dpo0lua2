import Foundation

/// What one tokenisation attempt settled.
nonisolated enum TokenisationOutcome: String, Sendable, Codable {
    /// The card was stored; the account code came back.
    case tokenised = "Tokenised"
    /// The bank refused the card.
    case declined = "Declined"
    /// Nothing was sent — a login, expiry or service problem.
    case failed = "Failed"
    /// The answer was unclear; a status check can settle it later.
    case undetermined = "Undetermined"
}

/// One recorded tokenisation attempt, newest first in its store.
///
/// The number is kept and shown in full. There was once a mask here, and a set
/// of hidden search fragments alongside it so the list could still be filtered
/// by digits it refused to draw. Both are gone: what is searched is now simply
/// what is on screen.
nonisolated struct TokenisationRecord: Identifiable, Sendable, Equatable {
    let id: UUID
    let cardID: String
    /// The card number, whole. Grouped in fours for reading.
    let number: String
    let brand: String
    let formattedExpiry: String
    /// The app-side reference the attempt went out under. What a status check
    /// later asks by, and unique per attempt.
    let externalID: String
    let timestamp: Date
    var outcome: TokenisationOutcome
    var authorizationCode: String?
    var accountCode: String?
    var cvnResponse: String?
    var status: String?
    var errorMessage: String?
    var checkedAt: Date?
    /// The security code, shown beside the number rather than hidden behind it.
    let cvv: String

    var isUndetermined: Bool { outcome == .undetermined }

    /// Digits only, for matching and for anything that wants the bare number.
    var digits: String { CardDigits.plain(number) }

    init(
        id: UUID = UUID(),
        cardID: String,
        number: String,
        brand: String,
        formattedExpiry: String,
        externalID: String,
        timestamp: Date = Date(),
        outcome: TokenisationOutcome,
        authorizationCode: String? = nil,
        accountCode: String? = nil,
        cvnResponse: String? = nil,
        status: String? = nil,
        errorMessage: String? = nil,
        checkedAt: Date? = nil,
        cvv: String = ""
    ) {
        self.id = id
        self.cardID = cardID
        self.number = number
        self.brand = brand
        self.formattedExpiry = formattedExpiry
        self.externalID = externalID
        self.timestamp = timestamp
        self.outcome = outcome
        self.authorizationCode = authorizationCode
        self.accountCode = accountCode
        self.cvnResponse = cvnResponse
        self.status = status
        self.errorMessage = errorMessage
        self.checkedAt = checkedAt
        self.cvv = cvv
    }

    /// Builds a record from a card's public shape, keeping the number and the
    /// security code in full.
    static func make(
        cardID: String,
        number: String,
        brand: String,
        formattedExpiry: String,
        externalID: String,
        outcome: TokenisationOutcome,
        authorizationCode: String? = nil,
        accountCode: String? = nil,
        cvnResponse: String? = nil,
        status: String? = nil,
        errorMessage: String? = nil,
        cvv: String = ""
    ) -> TokenisationRecord {
        TokenisationRecord(
            cardID: cardID,
            number: CardDigits.grouped(number),
            brand: brand,
            formattedExpiry: formattedExpiry,
            externalID: externalID,
            outcome: outcome,
            authorizationCode: authorizationCode,
            accountCode: accountCode,
            cvnResponse: cvnResponse,
            status: status,
            errorMessage: errorMessage,
            cvv: cvv.filter(\.isNumber)
        )
    }

    /// True when the search term appears anywhere in the number or the security
    /// code — both of which are on screen, so the search matches what you see.
    ///
    /// Anything that is not a digit fails the match: the search bar only ever
    /// receives part of a card, and a letter typed by mistake must not silently
    /// widen the list to everything.
    func matches(searchTerm: String) -> Bool {
        let term = CardDigits.normalisedSearch(searchTerm)
        let wanted = term.filter(\.isNumber)
        guard !wanted.isEmpty, wanted.count == term.count else { return false }
        let haystacks = [digits, cvv]
        return haystacks.contains { hay in
            // Either the term sits inside the value, or a pasted number longer
            // than it carries the value inside itself.
            !hay.isEmpty && (hay.contains(wanted) || wanted.contains(hay))
        }
    }

    /// The same attempt with a later status check folded in. Every field the
    /// caller passes replaces what was there; passing `nil` clears it.
    func updated(
        outcome: TokenisationOutcome,
        authorizationCode: String?,
        accountCode: String?,
        cvnResponse: String?,
        status: String?,
        errorMessage: String?
    ) -> TokenisationRecord {
        TokenisationRecord(
            id: id,
            cardID: cardID,
            number: number,
            brand: brand,
            formattedExpiry: formattedExpiry,
            externalID: externalID,
            timestamp: timestamp,
            outcome: outcome,
            authorizationCode: authorizationCode,
            accountCode: accountCode,
            cvnResponse: cvnResponse,
            status: status,
            errorMessage: errorMessage,
            checkedAt: Date(),
            cvv: cvv
        )
    }

    // MARK: - Storage

    func storageDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "id": id.uuidString,
            "cardID": cardID,
            "number": number,
            "brand": brand,
            "formattedExpiry": formattedExpiry,
            "externalID": externalID,
            "timestamp": timestamp.timeIntervalSince1970,
            "outcome": outcome.rawValue,
        ]
        if let authorizationCode { dict["authorizationCode"] = authorizationCode }
        if let accountCode { dict["accountCode"] = accountCode }
        if let cvnResponse { dict["cvnResponse"] = cvnResponse }
        if let status { dict["status"] = status }
        if let errorMessage { dict["errorMessage"] = errorMessage }
        if let checkedAt { dict["checkedAt"] = checkedAt.timeIntervalSince1970 }
        if !cvv.isEmpty { dict["cvv"] = cvv }
        return dict
    }

    init?(storage: [String: Any]) {
        guard let idString = storage["id"] as? String,
              let id = UUID(uuidString: idString),
              let cardID = storage["cardID"] as? String,
              let number = (storage["number"] as? String) ?? (storage["maskedNumber"] as? String),
              let brand = storage["brand"] as? String,
              let formattedExpiry = storage["formattedExpiry"] as? String,
              let externalID = storage["externalID"] as? String,
              let timestamp = storage["timestamp"] as? TimeInterval,
              let outcomeRaw = storage["outcome"] as? String,
              let outcome = TokenisationOutcome(rawValue: outcomeRaw) else {
            return nil
        }
        self.id = id
        self.cardID = cardID
        self.number = number
        self.brand = brand
        self.formattedExpiry = formattedExpiry
        self.externalID = externalID
        self.timestamp = Date(timeIntervalSince1970: timestamp)
        self.outcome = outcome
        self.authorizationCode = storage["authorizationCode"] as? String
        self.accountCode = storage["accountCode"] as? String
        self.cvnResponse = storage["cvnResponse"] as? String
        self.status = storage["status"] as? String
        self.errorMessage = storage["errorMessage"] as? String
        self.checkedAt = (storage["checkedAt"] as? TimeInterval)
            .map { Date(timeIntervalSince1970: $0) }
        // Records written before the mask was removed only ever stored a masked
        // number, and the middle digits are not recoverable from what was kept.
        // They load as they were written rather than being dropped: an old
        // record read back is history, and history cannot be un-masked after
        // the fact by pretending digits nobody kept.
        self.cvv = storage["cvv"] as? String ?? ""
    }
}
