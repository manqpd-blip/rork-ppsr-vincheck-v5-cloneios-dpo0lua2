import Foundation

// MARK: - Status vocabulary

/// How a documented status word should be treated once it is read.
nonisolated enum PayAdvantageResolution: Sendable, Equatable {
    /// Final, and it worked.
    case approved
    /// Final, and the bank said no.
    case failed
    /// A hold that was let go. Success for a release, odd anywhere else.
    case voided
    /// Accepted but not finished. Never a success.
    case inFlight
    /// The service itself does not know yet.
    case unclear
    /// A word this app has never heard of. Never a success.
    case unknown
}

/// The status words Pay Advantage v3 actually sends.
///
/// Measured against the live sandbox, not just read off the documentation.
/// The API returns `success` on a stored card, a hold and a capture — a word
/// the documentation never lists. Dropping it (because the docs describe
/// `approved`) would have read every genuinely stored card as unclear, so it
/// is first in the list and carries a test of its own.
nonisolated enum PayAdvantageStatus: String, Sendable, CaseIterable {
    /// What the gateway actually answers on a successful authorisation.
    case success
    /// Its mirror: what the stored record of a refused authorisation says.
    /// The decline itself arrives as an HTTP 422 with no body worth reading, so
    /// this word is the only way a later status check can settle a dead card.
    case failure

    /// Charge outcomes, reported on `ChargeStatus`.
    case approved
    case declined

    /// Payment lifecycle, reported on `Payment.Status`.
    case pending
    case processing
    case succeeded
    case failed
    case settled
    case agreementCreated = "agreement_created"
    case agreementAccepted = "agreement_accepted"

    /// Authorisation lifecycle.
    case created
    case captured
    case voided
    case expired

    /// Sent by either surface when the service genuinely cannot say.
    case undetermined

    /// Reads a status word in any of the casings and separators the gateway
    /// has been seen to use.
    init?(text: String?) {
        guard let text else { return nil }
        let cleaned = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "-", with: "_")
        guard !cleaned.isEmpty else { return nil }
        self.init(rawValue: cleaned)
    }

    var resolution: PayAdvantageResolution {
        switch self {
        case .success, .approved, .succeeded, .settled, .captured:
            .approved
        case .declined, .failed, .failure, .expired:
            .failed
        case .voided:
            .voided
        case .pending, .processing, .created, .agreementCreated, .agreementAccepted:
            .inFlight
        case .undetermined:
            .unclear
        }
    }
}

/// The documented reasons a card or account request fails.
///
/// Membership matters as much as the wording: a code from this list is the
/// bank's own verdict on the card, and only a code from this list may mark a
/// card dead. Anything else — a malformed body, a customer that does not
/// exist, no permission — is the service refusing the *request*, and the card
/// was never seen by a bank at all.
/// Only the card codes are listed. The service also documents codes for
/// chargebacks and for bank accounts — direct debit, BSBs, closed accounts —
/// and none of them can reach a card authorisation, which is the only thing
/// this app ever sends. An unrecognised code is not lost: a refusal carrying
/// one still reads as a decline, with the service's own wording and its raw
/// code kept, so nothing here can quietly turn a refusal into a shrug.
nonisolated enum PayAdvantageFailCode: String, Sendable, CaseIterable {
    case undetermined
    case declined
    case insufficientFunds = "insufficient_funds"
    case processingError = "processing_error"
    case suspectedFraud = "suspected_fraud"
    case expired

    init?(text: String?) {
        guard let text else { return nil }
        let cleaned = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "-", with: "_")
        guard !cleaned.isEmpty else { return nil }
        self.init(rawValue: cleaned)
    }

    /// True when this code is the bank's verdict on the card itself.
    ///
    /// `undetermined` is the deliberate exception: it is a documented fail
    /// code, but it means nobody knows, not that the card is bad.
    var isBankVerdict: Bool { self != .undetermined }

    /// Plain words for the code, so a history line reads as something other
    /// than a piece of API vocabulary.
    var explanation: String {
        switch self {
        case .undetermined: "The bank did not give a clear answer."
        case .declined: "The bank declined the card."
        case .insufficientFunds: "There was not enough money on the card."
        case .processingError: "The bank hit an error processing the card."
        case .suspectedFraud: "The bank flagged the card as suspected fraud."
        case .expired: "The card has expired."
        }
    }
}

/// Which call a money reply is answering, because the same body means
/// different things depending on what was asked.
nonisolated enum MoneyRequestKind: Sendable, Equatable {
    /// A charge or a hold.
    case authorization
    /// Taking the money from an open hold.
    case capture
    /// Letting an open hold go. A bare `200` with no body is the success here.
    case void
}

/// What the service said about how many more requests are allowed.
nonisolated struct PayAdvantageRateLimit: Sendable, Equatable {
    var limit: Int?
    var remaining: Int?
    /// Seconds until the allowance resets.
    var resetAfter: TimeInterval?

    /// True when one more request would very likely be refused.
    var isExhausted: Bool { (remaining ?? 1) <= 0 }

    /// How long to wait before sending anything else, clamped to something a
    /// person is willing to sit through.
    var suggestedPause: TimeInterval? {
        guard let resetAfter, resetAfter > 0 else { return nil }
        return min(resetAfter, 120)
    }
}

// MARK: - Parsing

/// Reads Pay Advantage's replies.
///
/// Lifted out of the service so the classification rules — the ones that decide
/// whether a card is reported as stored, declined or unsettled — can be tested
/// directly against documented response bodies instead of only through a
/// transport double.
///
/// Every field is read in both PascalCase, which is what v3 sends, and
/// camelCase, so one gateway change cannot strand every record.
nonisolated enum PayAdvantageParsing {
    // MARK: - Tokenisation

    static func tokenisation(data: Data, statusCode: Int) -> PayAdvantageTokeniseResult {
        tokenisation(dict: payload(jsonObject(data) ?? [:]), statusCode: statusCode, rawData: data)
    }

    /// The record itself, whether it arrived bare or inside a `Result` wrapper.
    ///
    /// The slow path wraps it: an undetermined authorisation comes back as
    /// `{"Result": {…}}` with an HTTP 504. Reading only the top level threw away
    /// the status *and* the authorisation code on the one reply whose whole
    /// purpose is to be looked up again later.
    static func payload(_ dict: [String: Any]) -> [String: Any] {
        guard let inner = childObject(dict, "Result") else { return dict }
        return inner
    }

    static func tokenisation(
        dict: [String: Any],
        statusCode: Int,
        rawData: Data? = nil
    ) -> PayAdvantageTokeniseResult {
        let error = rawData.map(serverError) ?? serverError(dict)
        let message = error.message
        let accountCode = customerPaymentAccountCode(in: dict)
        let authorizationCode = nonEmpty(dict["Code"] ?? dict["code"])
        let cvn = cvnText(dict["CvnCheckResponse"] ?? dict["cvnCheckResponse"])
        let statusText = primaryStatusText(in: dict)
        let failure = failureDetail(in: dict)

        switch statusCode {
        case 200...299:
            // The service's own verdict outranks every other signal. A 201 says
            // only that the request was accepted; the status is what the bank
            // actually answered, and anything short of a final approval must
            // never be dressed up as a stored card.
            switch resolution(in: dict) {
            case .failed:
                // One standard, whichever door the answer came through. This
                // branch used to accept *any* documented code — including
                // `undetermined`, which means nobody knows — while the 4xx
                // branch below correctly demanded a real bank verdict. The same
                // reply was therefore judged two different ways depending on the
                // status code it arrived under.
                if let code = failure.bankCode {
                    guard code.isBankVerdict else {
                        return .undetermined(reason: failure.reason ?? message ?? code.explanation, authorizationCode: authorizationCode)
                    }
                    return .declined(
                        reason: failure.reason ?? code.explanation,
                        failCode: code.rawValue,
                        cvnResponse: cvn
                    )
                }
                // No documented code at all. A failure the service could not
                // name is not evidence against the card, so it is only a decline
                // when the wording itself is a bank refusal.
                if let refusal = bankRefusal(message: failure.reason ?? message, errorCode: error.code) {
                    return .declined(
                        reason: failure.reason ?? message,
                        failCode: refusal?.rawValue ?? failure.rawCode,
                        cvnResponse: cvn
                    )
                }
                return .undetermined(reason: failure.reason ?? message
                        ?? "The payment service reported a failure it did not explain. Check its status to settle it.", authorizationCode: authorizationCode)

            case .unclear, .inFlight, .voided, .unknown:
                return .undetermined(
                    reason: failure.reason ?? message
                        ?? "The payment service has not finished with this card (\(statusText ?? "no status")). Check its status to settle it.",
                    authorizationCode: authorizationCode
                )

            case .approved:
                // A stored-card block with its own failure date is a card that
                // did not store, whatever the surrounding status says.
                if storedCardFailed(in: dict) {
                    return .declined(
                        reason: failure.reason ?? "The card was not stored.",
                        failCode: failure.bankCode?.rawValue ?? failure.rawCode,
                        cvnResponse: cvn
                    )
                }
                if !accountCode.isEmpty {
                    return .tokenised(
                        authorizationCode: authorizationCode,
                        accountCode: accountCode,
                        cvnResponse: cvn,
                        status: statusText
                    )
                }
                return .undetermined(reason: message ?? "The payment service approved without a stored-card code.", authorizationCode: authorizationCode)

            case nil:
                break
            }

            // No status field anywhere: fall back to the surrounding evidence,
            // in the order that keeps a failure from ever reading as a success.
            if isUndeterminedFlagged(in: dict) {
                return .undetermined(reason: failure.reason ?? message
                        ?? "The payment service marked the result undetermined.", authorizationCode: authorizationCode)
            }
            if !isNull(dict["DateFailed"] ?? dict["dateFailed"])
                || storedCardFailed(in: dict)
                || failure.reason != nil
                || failure.rawCode != nil {
                if let code = failure.bankCode {
                    return .declined(
                        reason: failure.reason ?? code.explanation,
                        failCode: code.rawValue,
                        cvnResponse: cvn
                    )
                }
                return .declined(
                    reason: failure.reason ?? message,
                    failCode: failure.rawCode,
                    cvnResponse: cvn
                )
            }
            if boolean(dict["IsProcessing"] ?? dict["isProcessing"]) {
                return .undetermined(reason: "The payment service is still processing this card.", authorizationCode: authorizationCode)
            }
            if !accountCode.isEmpty {
                return .tokenised(
                    authorizationCode: authorizationCode,
                    accountCode: accountCode,
                    cvnResponse: cvn,
                    status: statusText
                )
            }
            return .undetermined(reason: message ?? "The payment service answered without a stored-card code.", authorizationCode: authorizationCode)

        case 429:
            // Rate limiting happens at the door. Nothing reached the bank, so
            // this is not an unclear result — it is a card that has not been
            // tried, and it can go straight back into the queue.
            return .notAttempted(reason: message ?? Self.rateLimitMessage)

        case 401, 403:
            return .requestRejected(
                reason: message ?? "The payment service refused the login for this request.",
                statusCode: statusCode
            )

        case 400, 404, 409, 422:
            // The request itself was refused. This is the fault that used to
            // condemn whole libraries: a bad customer code or a malformed body
            // was filed against the card as a decline, so every card in the run
            // came out dead without a bank ever seeing one of them.
            if let code = failure.bankCode, code.isBankVerdict {
                return .declined(
                    reason: failure.reason ?? code.explanation,
                    failCode: code.rawValue,
                    cvnResponse: cvn
                )
            }
            // A decline does not arrive as a body with a status on it. The
            // gateway answers HTTP 422 `unprocessable` with the single word
            // "Declined." — so treating every 422 as a refused *request* stopped
            // the entire run on the first bad card, which is the one thing a
            // card runner must never do.
            if let refusal = bankRefusal(message: message, errorCode: error.code) {
                return .declined(
                    reason: message,
                    failCode: refusal?.rawValue,
                    cvnResponse: cvn
                )
            }
            return .requestRejected(
                reason: message ?? "The payment service would not accept the request (HTTP \(statusCode)).",
                statusCode: statusCode
            )

        default:
            // The slow path answers 504 with a real record inside it. Its own
            // word for what happened beats a bare status number.
            if let statusText, let resolved = resolution(in: dict), resolved != .approved {
                return .undetermined(
                    reason: "The payment service answered \(statusText) (HTTP \(statusCode)). "
                        + "Check its status to settle it.",
                    authorizationCode: authorizationCode
                )
            }
            return .undetermined(reason: message ?? "The payment service answered with HTTP \(statusCode).", authorizationCode: authorizationCode)
        }
    }

    /// Whether a refusal is the bank's verdict on the card or the service
    /// refusing the request, and the documented code it corresponds to.
    ///
    /// Returns `nil` when the refusal is not about the card at all. The outer
    /// optional distinguishes "not a bank refusal" from "a bank refusal with no
    /// code to name it".
    static func bankRefusal(message: String?, errorCode: String?) -> PayAdvantageFailCode?? {
        guard let message, !message.isEmpty else { return nil }
        let code = (errorCode ?? "").lowercased()
        // `request_error` and `not_found` are the app's own fault — a missing
        // field, a customer that does not exist. Those must never touch a card.
        guard code.isEmpty || code == "unprocessable" || code == "declined" else { return nil }
        let lowered = message.lowercased()
        // A complaint about the *shape* of the request is never a verdict on the
        // card, however much card vocabulary it happens to contain. "The CVN
        // field is required." is the app forgetting to send something.
        guard !Self.validationPhrases.contains(where: { lowered.contains($0) }) else { return nil }
        guard Self.bankRefusalPhrases.contains(where: { lowered.contains($0) }) else { return nil }
        return .some(inferredFailCode(from: lowered))
    }

    /// Wordings the gateway uses when a bank refused the card.
    ///
    /// Every phrase here has to be a whole verdict on its own. A bare `cvn` used
    /// to be in this list, which caught "The CVN field is required." — a
    /// validation complaint about a field the app failed to send — and filed it
    /// as the bank killing the card. The two specific CVN verdicts stay.
    private static let bankRefusalPhrases = [
        "declined", "do not honour", "do not honor", "insufficient funds",
        "expired card", "card expired", "suspected fraud", "lost or stolen",
        "stolen card", "invalid card", "incorrect cvn", "cvn mismatch",
        "cvn check failed", "refer to card issuer", "pick up card",
        "restricted card", "transaction not permitted",
    ]

    /// Wordings that mean the request was malformed, not that the card is bad.
    ///
    /// Checked before the refusal list, because a validation sentence can
    /// legitimately name a card field: it is complaining about the field, not
    /// reporting what a bank said about the number.
    private static let validationPhrases = [
        "is required", "required field", "must be provided", "is missing",
        "cannot be empty", "must not be empty", "is invalid", "invalid format",
        "is not valid", "must be a", "failed validation", "validation error",
    ]

    private static func inferredFailCode(from lowered: String) -> PayAdvantageFailCode? {
        if lowered.contains("insufficient funds") { return .insufficientFunds }
        if lowered.contains("suspected fraud") { return .suspectedFraud }
        if lowered.contains("expired") { return .expired }
        if lowered.contains("declined") { return .declined }
        return nil
    }

    /// A lookup can answer with one record, a list, or a paged envelope.
    static func lookup(data: Data, statusCode: Int) -> PayAdvantageTokeniseResult {
        if statusCode == 429 {
            return .notAttempted(reason: serverError(data).message ?? Self.rateLimitMessage)
        }
        guard (200...299).contains(statusCode) else {
            return .undetermined(
                reason: serverError(data).message
                    ?? "The payment service answered with HTTP \(statusCode).",
                authorizationCode: nil
            )
        }
        guard let rows = records(in: data) else {
            return .undetermined(reason: "The payment service's answer could not be read.", authorizationCode: nil)
        }
        guard let first = rows.first else {
            return .undetermined(reason: "The payment service has no record of this attempt.", authorizationCode: nil)
        }
        return tokenisation(dict: first, statusCode: 200, rawData: data)
    }

    /// Every record in a reply, whether it arrived bare, in an array, or inside
    /// the paged envelope a search answers with.
    ///
    /// The envelope is `Records` alongside a `Meta` page summary. Reading only
    /// `Data`/`Items` meant every search came back empty, so a status check
    /// reported "no record of this attempt" every single time and settled
    /// nothing it was asked to settle.
    static func records(in data: Data) -> [[String: Any]]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let array = json as? [[String: Any]] { return array }
        guard let outer = json as? [String: Any] else { return nil }
        let dict = payload(outer)
        let envelopeKeys = ["Records", "records", "Data", "data", "Items", "items", "Results", "results"]
        for key in envelopeKeys {
            if let rows = dict[key] as? [[String: Any]] { return rows }
        }
        return [dict]
    }

    // MARK: - Money actions

    /// Classifies the reply to something that moves money.
    ///
    /// Deliberately harsher than the tokenisation reading in one place: at a
    /// zero amount an unreadable answer is harmless, but on a charge the money
    /// may already have left, and the only safe answer is to say so and let a
    /// status check settle it.
    static func money(
        data: Data,
        statusCode: Int,
        kind: MoneyRequestKind = .authorization
    ) -> PayAdvantageMoneyResult {
        money(
            dict: payload(jsonObject(data) ?? [:]),
            statusCode: statusCode,
            kind: kind,
            rawData: data
        )
    }

    static func money(
        dict: [String: Any],
        statusCode: Int,
        kind: MoneyRequestKind = .authorization,
        rawData: Data? = nil
    ) -> PayAdvantageMoneyResult {
        let error = rawData.map(serverError) ?? serverError(dict)
        let message = error.message
        let failure = failureDetail(in: dict)
        let receipt = self.receipt(from: dict, kind: kind)

        switch statusCode {
        case 200...299:
            switch resolution(in: dict) {
            case .failed:
                if let code = failure.bankCode, code.isBankVerdict {
                    return .declined(
                        reason: failure.reason ?? code.explanation,
                        failCode: code.rawValue
                    )
                }
                return .declined(
                    reason: failure.reason ?? message ?? "The bank declined it.",
                    failCode: failure.rawCode
                )

            case .voided:
                // A released hold. Exactly what a void asked for, and a
                // surprise in answer to anything else.
                if kind == .void { return .succeeded(receipt) }
                return .undetermined(
                    reason: "The payment service reported this authorisation as already released."
                )

            case .inFlight:
                // Accepted, not finished. On a charge this is the normal first
                // answer while the payment settles, but it is not proof that
                // money moved, and it must never be filed as if it were.
                return .undetermined(
                    reason: message
                        ?? "The payment service is still working on this. Check its status to settle it."
                )

            case .unclear, .unknown:
                return .undetermined(
                    reason: failure.reason ?? message
                        ?? "The payment service could not confirm what happened."
                )

            case .approved:
                return .succeeded(receipt)

            case nil:
                break
            }

            if isUndeterminedFlagged(in: dict) {
                return .undetermined(
                    reason: failure.reason ?? message
                        ?? "The payment service marked the result undetermined."
                )
            }
            if !isNull(dict["DateFailed"] ?? dict["dateFailed"])
                || failure.reason != nil
                || failure.rawCode != nil {
                if let code = failure.bankCode, code.isBankVerdict {
                    return .declined(
                        reason: failure.reason ?? code.explanation,
                        failCode: code.rawValue
                    )
                }
                return .declined(
                    reason: failure.reason ?? message ?? "The bank declined it.",
                    failCode: failure.rawCode
                )
            }
            if boolean(dict["IsProcessing"] ?? dict["isProcessing"]) {
                return .undetermined(reason: "The payment service is still processing this.")
            }
            // A void answers 200 with an empty body, and that is its success
            // signal. Nothing else may claim success without saying so: a
            // statusless charge reply is money that may or may not have moved.
            if kind == .void { return .succeeded(receipt) }
            if receipt.hasSettlementEvidence { return .succeeded(receipt) }
            return .undetermined(
                reason: message
                    ?? "The payment service answered without saying what happened. Check its status to settle it."
            )

        case 429:
            return .notAttempted(reason: message ?? Self.rateLimitMessage)

        case 401, 403:
            return .notAttempted(
                reason: message ?? "The payment service refused the login for this request."
            )

        case 400, 404, 409, 422:
            // A charge against a dead card is refused this way too, and that is
            // the bank's verdict, not a malformed request.
            if let refusal = bankRefusal(message: message, errorCode: error.code) {
                return .declined(
                    reason: message ?? refusal?.explanation ?? "The bank declined it.",
                    failCode: refusal?.rawValue
                )
            }
            // A rejected request never reached the bank: a bad amount, a
            // missing reference, a hold that has already been settled.
            return .notAttempted(
                reason: message ?? "The payment service would not accept the request (HTTP \(statusCode))."
            )

        default:
            if let text = primaryStatusText(in: dict), let resolved = resolution(in: dict),
               resolved != .approved {
                return .undetermined(
                    reason: "The payment service answered \(text) (HTTP \(statusCode)). "
                        + "Check its status to settle it."
                )
            }
            return .undetermined(
                reason: message ?? "The payment service answered with HTTP \(statusCode)."
            )
        }
    }

    static func receipt(from dict: [String: Any], kind: MoneyRequestKind) -> MoneyReceipt {
        let payment = childObject(dict, "Payment")
        let ownCode = nonEmpty(dict["Code"] ?? dict["code"])
        return MoneyReceipt(
            authorizationCode: ownCode,
            paymentCode: nonEmpty(payment?["Code"] ?? payment?["code"]),
            amountAuthorized: amountText(dict["AmountAuthorized"] ?? dict["amountAuthorized"]),
            amountCaptured: amountText(dict["AmountCaptured"] ?? dict["amountCaptured"]),
            // What the cardholder is actually out of pocket once the merchant
            // service fee is on-charged. Read from whichever of the documented
            // spellings the gateway used.
            amountIncludingFees: firstAmount(
                in: dict,
                keys: [
                    "AmountCapturedIncludingFees", "amountCapturedIncludingFees",
                    "AmountIncludingFees", "amountIncludingFees",
                    "TotalAmount", "totalAmount",
                ]
            ) ?? firstAmount(
                in: payment ?? [:],
                keys: ["AmountIncludingFees", "amountIncludingFees", "TotalAmount", "totalAmount"]
            ),
            expiresAt: date(dict["DateExpires"] ?? dict["dateExpires"]),
            cvnResponse: cvnText(dict["CvnCheckResponse"] ?? dict["cvnCheckResponse"]),
            status: primaryStatusText(in: dict),
            paymentStatus: nonEmpty(payment?["Status"] ?? payment?["status"])
        )
    }

    // MARK: - Status reading

    /// The status word that decides the verdict, in documented priority.
    ///
    /// `ChargeStatus` is the charge outcome and outranks everything. `Status`
    /// is the authorisation's own state. `Payment.Status` is the
    /// settlement lifecycle, which lags behind — a perfectly good charge sits
    /// at `pending` for a while — so it is consulted last and, on its own,
    /// never overrides an approval.
    static func primaryStatusText(in dict: [String: Any]) -> String? {
        nonEmpty(dict["ChargeStatus"] ?? dict["chargeStatus"])
            ?? nonEmpty(dict["Status"] ?? dict["status"])
            ?? nonEmpty(childObject(dict, "Payment")?["Status"] ?? childObject(dict, "Payment")?["status"])
    }

    /// Every status word present on a reply, primary first.
    static func statusTexts(in dict: [String: Any]) -> [String] {
        let payment = childObject(dict, "Payment")
        return [
            nonEmpty(dict["ChargeStatus"] ?? dict["chargeStatus"]),
            nonEmpty(dict["Status"] ?? dict["status"]),
            nonEmpty(payment?["Status"] ?? payment?["status"]),
        ].compactMap { $0 }
    }

    /// The verdict the reply carries, or `nil` when it carries none.
    ///
    /// The primary word decides. A secondary word may only make the answer
    /// worse, never better: a charge approved at the till but with a failed
    /// payment behind it is a failure, while a charge approved with a payment
    /// still pending is simply an approved charge that has not settled yet.
    static func resolution(in dict: [String: Any]) -> PayAdvantageResolution? {
        let words = statusTexts(in: dict)
        guard let primaryText = words.first else { return nil }
        let primary = PayAdvantageStatus(text: primaryText)?.resolution ?? .unknown

        let secondaries = words.dropFirst().map {
            PayAdvantageStatus(text: $0)?.resolution ?? .unknown
        }
        if primary != .failed, secondaries.contains(.failed) { return .failed }
        return primary
    }

    /// The service's explicit "we do not know" flag, wherever it sits.
    static func isUndeterminedFlagged(in dict: [String: Any]) -> Bool {
        let payment = childObject(dict, "Payment")
        return boolean(dict["IsUndetermined"] ?? dict["isUndetermined"])
            || boolean(payment?["IsUndetermined"] ?? payment?["isUndetermined"])
    }

    /// True when the stored-card block itself reports a failure.
    ///
    /// An authorisation can read as approved while the account it was supposed
    /// to create carries its own failure date — a card that was never stored,
    /// which used to be handed back as if it had been.
    static func storedCardFailed(in dict: [String: Any]) -> Bool {
        guard let account = childObject(dict, "CustomerPaymentAccount") else { return false }
        if !isNull(account["DateFailed"] ?? account["dateFailed"]) { return true }
        if let status = PayAdvantageStatus(text: nonEmpty(account["Status"] ?? account["status"])) {
            return status.resolution == .failed
        }
        return false
    }

    // MARK: - Fields

    static let rateLimitMessage =
        "The payment service asked for fewer requests. Nothing was sent — try again shortly."

    /// Wordings that mean the answer was a rate limit, not a verdict.
    ///
    /// A 429 is parsed as `notAttempted` — nothing reached the bank — so this
    /// is how a runner tells "wait and try again" apart from every other
    /// nothing-sent ending. Both the service's own wording and the transport's
    /// status-text phrasings are covered.
    static func isRateLimitReason(_ reason: String?) -> Bool {
        guard let reason, !reason.isEmpty else { return false }
        let lowered = reason.lowercased()
        return rateLimitPhrases.contains { lowered.contains($0) }
    }

    private static let rateLimitPhrases = [
        "rate limit", "rate-limit", "too many requests", "throttl",
        "asked for fewer requests", "try again shortly", "try again later",
    ]

    /// The fail reason and code, wherever the service put them.
    ///
    /// A tokenisation reports a failure at the top level; a charge reports it
    /// inside `Payment`; a stored card reports it inside its own block.
    static func failureDetail(
        in dict: [String: Any]
    ) -> (reason: String?, rawCode: String?, bankCode: PayAdvantageFailCode?) {
        let payment = childObject(dict, "Payment")
        let account = childObject(dict, "CustomerPaymentAccount")
        let reason = nonEmpty(dict["FailReason"] ?? dict["failReason"])
            ?? nonEmpty(payment?["FailReason"] ?? payment?["failReason"])
            ?? nonEmpty(account?["FailReason"] ?? account?["failReason"])
        let rawCode = codeText(dict["FailCode"] ?? dict["failCode"])
            ?? codeText(payment?["FailCode"] ?? payment?["failCode"])
            ?? codeText(account?["FailCode"] ?? account?["failCode"])
        let bankCode = PayAdvantageFailCode(text: rawCode)
        // A documented code says it better than a bare reason string does.
        let spelledOut = reason ?? bankCode.map(\.explanation)
        return (spelledOut, rawCode, bankCode)
    }

    static func customerPaymentAccountCode(in dict: [String: Any]) -> String {
        guard let account = childObject(dict, "CustomerPaymentAccount") else { return "" }
        return nonEmpty(account["Code"] ?? account["code"]) ?? ""
    }

    static func jsonObject(_ data: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// The service's own account of what went wrong.
    ///
    /// The documented error body is a list under `Messages` beside an
    /// `ErrorCode`. Neither name was being read, so every rejection reason the
    /// service gave was thrown away and replaced with a bare status number —
    /// exactly the information a person needs to fix their setup.
    static func serverError(_ data: Data) -> (message: String?, code: String?) {
        guard let dict = jsonObject(data) else { return (nil, nil) }
        return serverError(dict)
    }

    static func serverError(_ dict: [String: Any]) -> (message: String?, code: String?) {
        let code = nonEmpty(dict["ErrorCode"] ?? dict["errorCode"])
        var lines = textList(dict["Messages"] ?? dict["messages"])
        if lines.isEmpty {
            lines = textList(dict["Errors"] ?? dict["errors"])
        }
        if lines.isEmpty {
            if let single = nonEmpty(
                dict["message"] ?? dict["Message"]
                    ?? dict["error"] ?? dict["Error"]
                    ?? dict["detail"] ?? dict["Detail"]
                    ?? dict["error_description"] ?? dict["errorDescription"]
            ) {
                lines = [single]
            }
        }
        // Model-state errors arrive keyed by field name.
        if lines.isEmpty, let modelState = childObject(dict, "ModelState") {
            lines = modelState.values.flatMap(textList)
        }
        guard !lines.isEmpty else {
            return (code.map { "The payment service reported \($0)." }, code)
        }
        var message = lines.joined(separator: " ")
        if let code, !message.localizedCaseInsensitiveContains(code) {
            message += " (\(code))"
        }
        return (message, code)
    }

    static func serverMessage(_ data: Data) -> String? {
        serverError(data).message
    }

    /// The CVN answer may be a plain word ("matched") or a small object.
    static func cvnText(_ any: Any?) -> String? {
        if let text = nonEmpty(any) { return text }
        if let dict = any as? [String: Any] {
            return nonEmpty(
                dict["Response"] ?? dict["response"]
                    ?? dict["Status"] ?? dict["status"]
                    ?? dict["Message"] ?? dict["message"]
            )
        }
        return nil
    }

    /// Expiry given as seconds, a numeric string, or an ISO date.
    static func seconds(_ any: Any?) -> TimeInterval? {
        if let number = any as? NSNumber, !(any is NSNull) { return number.doubleValue }
        if let text = nonEmpty(any) {
            if let seconds = Double(text) { return seconds }
            if let date = self.date(text) { return date.timeIntervalSinceNow }
        }
        return nil
    }

    /// A money figure as exact text, never routed through binary floating point
    /// on the way to being shown or stored.
    static func amountText(_ any: Any?) -> String? {
        var raw: String?
        if let number = any as? NSNumber, !(any is NSNull) {
            raw = number.stringValue
        } else if let text = nonEmpty(any) {
            raw = text
        }
        guard let raw else { return nil }
        let tidied = PriceText.sanitize(raw)
        return tidied.isEmpty ? nil : tidied
    }

    private static func firstAmount(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = amountText(dict[key]) { return value }
        }
        return nil
    }

    /// Pay Advantage stamps its dates with seven fractional digits, which the
    /// strict ISO reader rejects outright — so a trimmed form is tried too.
    ///
    /// The formatters are built once: this runs for every expiry, hold lapse
    /// and receipt date in a run, and `ISO8601DateFormatter` is not cheap to
    /// make.
    private static let fractionalSecondsFormatter = ISO8601DateFormatter()
    private static let wholeSecondsFormatter = ISO8601DateFormatter()

    static func date(_ any: Any?) -> Date? {
        guard let text = nonEmpty(any) else { return nil }
        for candidate in [text, withoutFractionalSeconds(text)] {
            fractionalSecondsFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractionalSecondsFormatter.date(from: candidate) { return date }
            wholeSecondsFormatter.formatOptions = [.withInternetDateTime]
            if let date = wholeSecondsFormatter.date(from: candidate) { return date }
        }
        return nil
    }

    static func isNull(_ any: Any?) -> Bool {
        any == nil || any is NSNull
    }

    // MARK: - Rate limits

    /// What the service said about the remaining allowance.
    ///
    /// Every reply carries these, and reading them is the difference between
    /// pausing for the stated reset and walking a whole batch of cards into a
    /// wall of refusals.
    static func rateLimit(from headers: [AnyHashable: Any]) -> PayAdvantageRateLimit {
        func value(_ names: [String]) -> String? {
            for name in names {
                for (key, raw) in headers where (key as? String)?.caseInsensitiveCompare(name) == .orderedSame {
                    if let text = nonEmpty(raw) { return text }
                    if let number = raw as? NSNumber { return number.stringValue }
                }
            }
            return nil
        }
        let limit = value(["X-RateLimit-Limit", "RateLimit-Limit", "X-Rate-Limit-Limit"])
        let remaining = value(["X-RateLimit-Remaining", "RateLimit-Remaining", "X-Rate-Limit-Remaining"])
        let reset = value([
            "X-RateLimit-Reset", "RateLimit-Reset", "X-Rate-Limit-Reset", "Retry-After",
        ])
        return PayAdvantageRateLimit(
            limit: limit.flatMap { Int($0) },
            remaining: remaining.flatMap { Int($0) },
            // A reset can arrive as seconds, or as the HTTP-date form
            // `Retry-After` documents. A date string read as seconds was always
            // `nil`, so a gateway that used the documented form was throttled
            // with a blind five-second guess instead of the real answer.
            resetAfter: reset.flatMap { Double($0) } ?? reset.flatMap(secondsUntilHTTPDate)
        )
    }

    /// Seconds from now until an HTTP-date (`Fri, 31 Dec 2026 12:00:00 GMT`),
    /// or `nil` when the text is neither that nor anything else readable.
    private static func secondsUntilHTTPDate(_ text: String) -> TimeInterval? {
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",  // IMF-fixdate, the common form
            "EEEE, dd-MMM-yy HH:mm:ss zzz",   // obsolete RFC 850 form
        ]
        for format in formats {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.timeZone = TimeZone(identifier: "GMT")
            parser.dateFormat = format
            if let date = parser.date(from: text) {
                return max(0, date.timeIntervalSinceNow)
            }
        }
        // And an ISO stamp, because a gateway that answers JSON everywhere
        // else may well use one here too.
        if let date = date(text) {
            return max(0, date.timeIntervalSinceNow)
        }
        return nil
    }

    // MARK: - Small readers

    private static func childObject(_ dict: [String: Any], _ name: String) -> [String: Any]? {
        let lower = name.prefix(1).lowercased() + name.dropFirst()
        return dict[name] as? [String: Any] ?? dict[lower] as? [String: Any]
    }

    /// Flattens whatever shape a list of complaints arrived in.
    private static func textList(_ any: Any?) -> [String] {
        if let text = nonEmpty(any) { return [text] }
        guard let array = any as? [Any] else {
            if let object = any as? [String: Any] {
                return [
                    nonEmpty(object["Message"] ?? object["message"])
                        ?? nonEmpty(object["Detail"] ?? object["detail"]),
                ].compactMap { $0 }
            }
            return []
        }
        return array.compactMap { entry in
            if let text = nonEmpty(entry) { return text }
            guard let object = entry as? [String: Any] else { return nil }
            return nonEmpty(
                object["Message"] ?? object["message"]
                    ?? object["Detail"] ?? object["detail"]
                    ?? object["Description"] ?? object["description"]
            )
        }
    }

    private static func boolean(_ any: Any?) -> Bool {
        if let value = any as? Bool { return value }
        if let number = any as? NSNumber, !(any is NSNull) { return number.boolValue }
        return false
    }

    private static func nonEmpty(_ any: Any?) -> String? {
        guard let text = any as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A fail code may arrive as a string or as a bare number.
    private static func codeText(_ any: Any?) -> String? {
        if let text = nonEmpty(any) { return text }
        if let number = any as? NSNumber, !(any is NSNull) { return number.stringValue }
        return nil
    }

    private static func withoutFractionalSeconds(_ text: String) -> String {
        guard let dot = text.firstIndex(of: ".") else { return text }
        var end = text.index(after: dot)
        while end < text.endIndex, text[end].isNumber {
            end = text.index(after: end)
        }
        var copy = text
        copy.removeSubrange(dot..<end)
        return copy
    }
}
