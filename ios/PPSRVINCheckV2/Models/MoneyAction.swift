import Foundation

/// What one money action settled.
nonisolated enum PayAdvantageMoneyResult: Sendable, Equatable {
    case succeeded(MoneyReceipt)
    /// The bank refused it. Definitive: no money moved.
    case declined(reason: String, failCode: String?)
    /// The answer could not be read, so the money may or may not have moved.
    /// Never retried on the spot — the same rule tokenisation follows.
    case undetermined(reason: String)
    /// Nothing was sent: a missing login, a missing amount, a rejected request.
    case notAttempted(reason: String)
}

/// What came back from an action that touched money.
nonisolated struct MoneyReceipt: Sendable, Equatable {
    var authorizationCode: String?
    var paymentCode: String?
    /// Exact text, never a float. The same rule the pay price follows.
    var amountAuthorized: String?
    var amountCaptured: String?
    /// What the cardholder is actually out of pocket once the merchant service
    /// fee is on-charged — the true figure, which can be larger than the one
    /// that was asked for.
    var amountIncludingFees: String?
    /// When an untouched hold lapses on its own.
    var expiresAt: Date?
    var cvnResponse: String?
    var status: String?
    /// The settlement lifecycle behind a charge, which lags the charge itself.
    var paymentStatus: String?

    init(
        authorizationCode: String? = nil,
        paymentCode: String? = nil,
        amountAuthorized: String? = nil,
        amountCaptured: String? = nil,
        amountIncludingFees: String? = nil,
        expiresAt: Date? = nil,
        cvnResponse: String? = nil,
        status: String? = nil,
        paymentStatus: String? = nil
    ) {
        self.authorizationCode = authorizationCode
        self.paymentCode = paymentCode
        self.amountAuthorized = amountAuthorized
        self.amountCaptured = amountCaptured
        self.amountIncludingFees = amountIncludingFees
        self.expiresAt = expiresAt
        self.cvnResponse = cvnResponse
        self.status = status
        self.paymentStatus = paymentStatus
    }

    /// True when the service handed back something concrete enough to treat a
    /// statusless reply as a real outcome rather than a shrug.
    var hasSettlementEvidence: Bool {
        !(paymentCode ?? "").isEmpty || amountCaptured != nil
    }

    /// The figure to file against the action: what the service says it actually
    /// moved, in preference to what was asked for.
    func settledAmount(requested: String) -> String {
        amountIncludingFees ?? amountCaptured ?? amountAuthorized ?? requested
    }
}

/// Anything the app can ask the payment service to do with money.
nonisolated protocol MoneyServicing: Sendable {
    /// Takes the amount from a stored card, captured immediately.
    func charge(
        accountCode: String,
        amount: String,
        externalID: String,
        description: String
    ) async -> PayAdvantageMoneyResult

    /// Places the amount on hold without taking it.
    func hold(
        accountCode: String,
        amount: String,
        externalID: String,
        description: String
    ) async -> PayAdvantageMoneyResult

    /// Takes the money from a hold that is still open.
    func capture(authorizationCode: String, amount: String) async -> PayAdvantageMoneyResult

    /// Lets a hold go without taking anything.
    ///
    /// Deliberately the only way money ever comes back: letting go of money
    /// that was never taken is not the same as giving back money that was.
    /// There is no refund here, and no way to reach one.
    func release(authorizationCode: String) async -> PayAdvantageMoneyResult

    /// Re-asks the service what became of one money action.
    ///
    /// Read-only, always: this is the only thing that ever re-asks about money,
    /// and it never sends the action again. An unclear charge used to be
    /// recorded and then permanently unknowable from inside the app.
    func checkMoneyStatus(
        authorizationCode: String?,
        paymentCode: String?,
        externalID: String,
        kind: MoneyRequestKind
    ) async -> PayAdvantageMoneyResult
}

// MARK: - Records

/// What a money action was trying to do.
///
/// There is deliberately no refund. Whatever the app records is final, so it
/// can take money and let held money go — and that is the whole of it.
nonisolated enum MoneyActionKind: String, Sendable, CaseIterable {
    case charge = "Charge"
    case hold = "Hold"
    case capture = "Capture"
    case release = "Release"

    /// How the action reads once it is done, for a history line.
    var pastTense: String {
        switch self {
        case .charge: "Charged"
        case .hold: "Held"
        case .capture: "Captured"
        case .release: "Released"
        }
    }

    var icon: String {
        switch self {
        case .charge: "arrow.down.circle.fill"
        case .hold: "pause.circle.fill"
        case .capture: "checkmark.circle.fill"
        case .release: "arrow.uturn.backward.circle.fill"
        }
    }

    /// True when the action was meant to move money out of the card.
    var takesMoney: Bool {
        self == .charge || self == .capture
    }

    /// Which call this action is, for reading its reply and looking it up again.
    var requestKind: MoneyRequestKind {
        switch self {
        case .charge, .hold: .authorization
        case .capture: .capture
        case .release: .void
        }
    }
}

/// How a money action settled, in the app's own words.
nonisolated enum MoneyActionOutcome: String, Sendable {
    case succeeded = "Succeeded"
    /// The bank refused. Definitive.
    case declined = "Declined"
    /// Nothing was sent, so nothing happened.
    case failed = "Not sent"
    /// The answer was unclear. The app has not re-asked, and will not on its own.
    case undetermined = "Unclear"

    /// True when the action is not a failure.
    ///
    /// There was once a separate “created” state, for an action the service had
    /// accepted but not finished. Only a refund was ever like that — it takes
    /// days to land — and everything the app can still do settles the moment it
    /// is accepted. So this is simply success now.
    var isFavourable: Bool { self == .succeeded }
}

/// One thing the app asked the payment service to do with money.
///
/// Never carries a card number or a security code — a money record is keyed to
/// a card by its identifier, and everything human-readable on it is a reference
/// code, an amount and a reason.
///
/// A saved row naming a kind or outcome that no longer exists simply fails to
/// decode and is dropped. That is how refund history left behind by an earlier
/// version stops appearing, without a migration step that could take good rows
/// with it.
nonisolated struct MoneyActionRecord: Identifiable, Sendable, Equatable {
    let id: UUID
    let cardID: String
    let kind: MoneyActionKind
    var outcome: MoneyActionOutcome
    /// Exact text, never a float.
    let amount: String
    let timestamp: Date
    /// The app-side reference the action went out under.
    let externalID: String
    var authorizationCode: String?
    var paymentCode: String?
    var expiresAt: Date?
    var message: String?
    /// True once a hold has been captured or released.
    var isSettled: Bool

    init(
        id: UUID = UUID(),
        cardID: String,
        kind: MoneyActionKind,
        outcome: MoneyActionOutcome,
        amount: String,
        timestamp: Date = Date(),
        externalID: String,
        authorizationCode: String? = nil,
        paymentCode: String? = nil,
        expiresAt: Date? = nil,
        message: String? = nil,
        isSettled: Bool = false
    ) {
        self.id = id
        self.cardID = cardID
        self.kind = kind
        self.outcome = outcome
        self.amount = PriceText.sanitize(amount)
        self.timestamp = timestamp
        self.externalID = externalID
        self.authorizationCode = authorizationCode
        self.paymentCode = paymentCode
        self.expiresAt = expiresAt
        self.message = message
        self.isSettled = isSettled
    }

    /// A hold that went through and has neither been captured nor released.
    var isOpenHold: Bool {
        kind == .hold && outcome == .succeeded && !isSettled
    }

    /// A hold that can still be captured or released right now.
    ///
    /// A lapsed hold is deliberately excluded: the service will refuse both,
    /// and offering the buttons anyway only produces a rejected request.
    func isActionable(asOf now: Date = Date()) -> Bool {
        isOpenHold && !hasLapsed(asOf: now) && !(authorizationCode ?? "").isEmpty
    }

    /// True when this action is waiting on an answer nobody has fetched.
    var needsStatusCheck: Bool {
        outcome == .undetermined && (!(authorizationCode ?? "").isEmpty
            || !(paymentCode ?? "").isEmpty
            || !externalID.isEmpty)
    }

    /// True when this hold has run past the date the service gave it.
    func hasLapsed(asOf now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }

    /// Money that has actually left the card because of this record.
    var movedAmount: Decimal {
        guard kind.takesMoney, outcome == .succeeded else { return 0 }
        return MoneyAmount.decimal(amount) ?? 0
    }

    /// How long a still-open hold has left before it lapses.
    func expiresInDescription(asOf now: Date = Date()) -> String? {
        guard let expiresAt, isOpenHold else { return nil }
        if expiresAt <= now { return "Lapsed" }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.maximumUnitCount = 1
        formatter.allowedUnits = [.day, .hour, .minute]
        guard let text = formatter.string(from: now, to: expiresAt) else { return nil }
        return "Lapses in \(text)"
    }

    /// Money sitting under a hold that is still open.
    var heldAmount: Decimal {
        isOpenHold ? (MoneyAmount.decimal(amount) ?? 0) : 0
    }

    var formattedAmount: String {
        MoneyAmount.display(amount)
    }

    /// The one-line summary a history row shows.
    var headline: String {
        switch outcome {
        case .succeeded: "\(kind.pastTense) \(formattedAmount)"
        case .declined: "\(kind.rawValue) declined"
        case .failed: "\(kind.rawValue) not sent"
        case .undetermined: "\(kind.rawValue) unclear"
        }
    }

    // MARK: - Storage

    func storageDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "id": id.uuidString,
            "cardID": cardID,
            "kind": kind.rawValue,
            "outcome": outcome.rawValue,
            "amount": amount,
            "timestamp": timestamp.timeIntervalSince1970,
            "externalID": externalID,
            "isSettled": isSettled,
        ]
        if let authorizationCode { dict["authorizationCode"] = authorizationCode }
        if let paymentCode { dict["paymentCode"] = paymentCode }
        if let expiresAt { dict["expiresAt"] = expiresAt.timeIntervalSince1970 }
        if let message { dict["message"] = message }
        return dict
    }

    init?(storage: [String: Any]) {
        guard let idString = storage["id"] as? String,
              let id = UUID(uuidString: idString),
              let cardID = storage["cardID"] as? String,
              let kindRaw = storage["kind"] as? String,
              let kind = MoneyActionKind(rawValue: kindRaw),
              let outcomeRaw = storage["outcome"] as? String,
              let outcome = MoneyActionOutcome(rawValue: outcomeRaw),
              let timestamp = storage["timestamp"] as? TimeInterval,
              let externalID = storage["externalID"] as? String else {
            return nil
        }
        self.id = id
        self.cardID = cardID
        self.kind = kind
        self.outcome = outcome
        self.amount = storage["amount"] as? String ?? ""
        self.timestamp = Date(timeIntervalSince1970: timestamp)
        self.externalID = externalID
        self.authorizationCode = storage["authorizationCode"] as? String
        self.paymentCode = storage["paymentCode"] as? String
        self.expiresAt = (storage["expiresAt"] as? TimeInterval)
            .map { Date(timeIntervalSince1970: $0) }
        self.message = storage["message"] as? String
        self.isSettled = storage["isSettled"] as? Bool ?? false
    }
}

/// Money as exact text, the way the rest of the app already handles prices.
///
/// Nothing here goes near binary floating point until the moment a figure has
/// to be handed to `JSONSerialization`, and even then it goes as a decimal.
nonisolated enum MoneyAmount {
    /// The currency every amount in this app is in.
    static let currencyCode = "AUD"

    /// The smallest amount the service will take.
    static let minimum = Decimal(string: "1.00") ?? 1
    /// A ceiling well above anything this app has business sending, there to
    /// catch a mistyped figure before it becomes a real transaction.
    static let maximum = Decimal(string: "99999.99") ?? 99_999

    /// What is wrong with an amount, in words, or `nil` when it is fine.
    ///
    /// Checked before sending rather than after being refused, so a bad figure
    /// costs nothing and explains itself.
    static func complaint(_ raw: String) -> String? {
        guard let value = decimal(raw) else {
            return "There is no amount to send."
        }
        // A minus sign is not a character `sanitize` keeps, so a negative figure
        // arrives here already wearing the value of its positive twin. It has to
        // be caught in the text it was written in or it is not caught at all.
        if raw.contains("-") || raw.contains("\u{2212}") {
            return "An amount cannot be negative."
        }
        if value <= 0 {
            return "An amount has to be more than nothing."
        }
        if value < minimum {
            return "\(display(value)) is below the \(display(minimum)) minimum the payment service accepts."
        }
        if value > maximum {
            return "\(display(value)) is above the \(display(maximum)) ceiling this app will send."
        }
        // More than two decimal places is a figure that cannot be charged. This
        // reads the written text, because tidying has already truncated the
        // extra digits away by the time a sanitised figure gets here.
        if PriceText.writtenFractionDigits(raw) > 2 {
            return "An amount cannot have more decimal places than money does."
        }
        return nil
    }

    static func decimal(_ raw: String) -> Decimal? {
        let tidied = PriceText.sanitize(raw)
        guard !tidied.isEmpty else { return nil }
        return Decimal(string: tidied, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// The value as a JSON number that keeps every digit it was given.
    static func jsonNumber(_ raw: String) -> NSDecimalNumber? {
        guard let value = decimal(raw), value > 0 else { return nil }
        return NSDecimalNumber(decimal: value)
    }

    /// "$12.34", or an empty string when there is no figure.
    static func display(_ raw: String) -> String {
        let text = PriceText.display(raw)
        return text.isEmpty ? "" : "$" + text
    }

    static func display(_ value: Decimal) -> String {
        display(NSDecimalNumber(decimal: value).stringValue)
    }

    /// A decimal back as the plain text the rest of the app stores.
    ///
    /// Always two decimal places. A `Decimal` holding 10.10 prints itself as
    /// "10.1", and money that loses a trailing zero on the way to being stored
    /// stops matching the figure it was read from.
    static func text(_ value: Decimal) -> String {
        PriceText.plain(NSDecimalNumber(decimal: value).stringValue)
    }

    /// The amount as a plain double, for animating a figure upward on screen.
    static func plainValue(_ raw: String) -> Double {
        guard let value = decimal(raw) else { return 0 }
        return NSDecimalNumber(decimal: value).doubleValue
    }
}
