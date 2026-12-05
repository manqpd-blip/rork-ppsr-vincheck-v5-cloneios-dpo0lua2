import Foundation

/// Every rule about reading a Pay Advantage reply, provable without a network.
///
/// These are the checks that matter most, because they are the ones that decide
/// whether a card is reported as stored, refused or unclear — and every one of
/// them was wrong before the repair. They run in milliseconds and cost nothing,
/// so there is no reason not to run them on every launch of this screen.
enum PayAdvantageReadingChecks {
    static func all() -> [OfflineCheck] {
        [
            vocabulary,
            inFlightNeverSuccess,
            failedReadsAsRefused,
            worseWordWins,
            unknownWordNeverSuccess,
            undeterminedFlag,
            storedCardFailure,
            storedCardSuccess,
            serverErrorFormat,
            modelStateErrors,
            rejectionIsNotDecline,
            bankCodeStillDeclines,
            undeterminedIsNotAVerdict,
            rateLimitRefusal,
            recordsEnvelope,
            emptySearchNeverSuccess,
            searchIncludesHiddenRecords,
            rateLimitHeaders,
            voidEmptyBodyIsSuccess,
            chargeWithoutStatusIsUnclear,
            feeInclusiveAmountWins,
            customerCodeRules,
            amountRules,
            holdRules,
            movedMoneyTotals,
            cardTablesDiffer,
            datesAndSecurityCodes,
            moneyStaysExact,
            liveSuccessWord,
            liveDeclineShape,
            liveMissingFieldShape,
            liveResultWrapper,
            liveDeclinedRecordSettles,
        ]
    }

    // MARK: - Status vocabulary

    private static let vocabulary = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.vocabulary",
            title: "The status words match the documentation",
            matters: "The reader used to look for “success”, “failure” and “error”, which this "
                + "service has never sent. Only “undetermined” matched, so the one field meant to "
                + "decide every verdict decided almost nothing.",
            group: .reading
        )
    ) { proof in
        let approved: [PayAdvantageStatus] = [.approved, .succeeded, .settled, .captured]
        for status in approved {
            proof.expect(
                status.resolution == .approved,
                "“\(status.rawValue)” should be a final approval."
            )
        }
        let refused: [PayAdvantageStatus] = [.declined, .failed, .failure, .expired]
        for status in refused {
            proof.expect(
                status.resolution == .failed,
                "“\(status.rawValue)” should be a refusal."
            )
        }
        let unfinished: [PayAdvantageStatus] = [.pending, .processing, .created, .agreementCreated, .agreementAccepted]
        for status in unfinished {
            proof.expect(
                status.resolution == .inFlight,
                "“\(status.rawValue)” should be unfinished, never a success."
            )
        }
        proof.expect(
            PayAdvantageStatus.undetermined.resolution == .unclear,
            "“undetermined” should be unclear."
        )
        proof.expect(
            PayAdvantageStatus.voided.resolution == .voided,
            "“voided” should be its own answer, not a success."
        )

        // `success` and `failure` are deliberately NOT in this list. The
        // documentation never mentions either, but the live gateway answers
        // “success” on every stored card and files every refused one under
        // “failure” — measured off the wire, not assumed.
        for retired in ["error"] {
            proof.expect(
                PayAdvantageStatus(text: retired) == nil,
                "“\(retired)” is not a Pay Advantage status and must not be recognised."
            )
        }

        // Casing and separators the gateway has been seen to vary.
        proof.expect(
            PayAdvantageStatus(text: "  Agreement Created ") == .agreementCreated,
            "A spaced, capitalised status should still be recognised."
        )
        proof.expect(
            PayAdvantageStatus(text: "AGREEMENT-ACCEPTED") == .agreementAccepted,
            "A hyphenated, upper-case status should still be recognised."
        )
        proof.note("\(PayAdvantageStatus.allCases.count) documented status words recognised.")
    }

    private static let inFlightNeverSuccess = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.in-flight",
            title: "Processing and pending never read as money taken",
            matters: "Because neither word was recognised, both fell past every check and landed "
                + "on success — money reported as taken while the payment was still moving.",
            group: .reading
        )
    ) { proof in
        for word in ["processing", "pending"] {
            let result = PayAdvantageParsing.money(
                data: json(["Status": word, "Code": "auth_1"]),
                statusCode: 200
            )
            proof.expect(
                isUndetermined(result),
                "A charge answered “\(word)” should be unclear, not \(name(result))."
            )
        }

        // The one case where an unfinished payment is *not* a problem: the
        // charge itself was approved and the settlement simply lags behind.
        let settling = PayAdvantageParsing.money(
            data: json([
                "ChargeStatus": "approved",
                "Code": "auth_2",
                "Payment": ["Code": "pay_2", "Status": "pending"],
            ]),
            statusCode: 200
        )
        proof.expect(
            isSucceeded(settling),
            "An approved charge whose payment is merely pending is still an approved charge."
        )
    }

    private static let failedReadsAsRefused = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.failed-no-code",
            title: "A failed payment with no code still reads as refused",
            matters: "A payment marked failed but carrying no failure code and no failure date "
                + "used to fall through every branch and land on success.",
            group: .reading
        )
    ) { proof in
        let result = PayAdvantageParsing.money(
            data: json(["Status": "failed", "Code": "auth_3"]),
            statusCode: 200
        )
        proof.expect(
            isDeclined(result),
            "A failed payment should be a refusal, not \(name(result))."
        )
    }

    private static let worseWordWins = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.worse-word-wins",
            title: "A failed payment outranks an approved charge",
            matters: "A charge can be approved at the till and still fail behind it. The worse of "
                + "the two words has to win, or money that never arrived is filed as taken.",
            group: .reading
        )
    ) { proof in
        let body: [String: Any] = [
            "ChargeStatus": "approved",
            "Code": "auth_4",
            "Payment": ["Code": "pay_4", "Status": "failed"],
        ]
        proof.expect(
            PayAdvantageParsing.resolution(in: body) == .failed,
            "An approved charge with a failed payment behind it should read as failed."
        )
        let result = PayAdvantageParsing.money(data: json(body), statusCode: 200)
        proof.expect(
            isDeclined(result),
            "The same reply as a money result should be a refusal, not \(name(result))."
        )
    }

    private static let unknownWordNeverSuccess = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.unknown-word",
            title: "A status word nobody has seen before is never a success",
            matters: "The next word this gateway invents must not be read optimistically as money "
                + "taken. An unrecognised verdict is a verdict nobody has yet.",
            group: .reading
        )
    ) { proof in
        let result = PayAdvantageParsing.money(
            data: json(["Status": "quantum_flux", "Code": "auth_5"]),
            statusCode: 200
        )
        proof.expect(
            isUndetermined(result),
            "An unknown status should be unclear, not \(name(result))."
        )
        proof.expect(
            PayAdvantageParsing.resolution(in: ["Status": "quantum_flux"]) == .unknown,
            "An unknown status should resolve as unknown."
        )
    }

    private static let undeterminedFlag = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.undetermined-flag",
            title: "The service's own “we don't know” flag is read",
            matters: "There is an explicit unclear flag on the reply. It was never read, so a "
                + "result the service itself refused to call was called anyway.",
            group: .reading
        )
    ) { proof in
        proof.expect(
            PayAdvantageParsing.isUndeterminedFlagged(in: ["IsUndetermined": true]),
            "A top-level unclear flag should be seen."
        )
        proof.expect(
            PayAdvantageParsing.isUndeterminedFlagged(in: ["Payment": ["IsUndetermined": true]]),
            "An unclear flag inside the payment should be seen."
        )
        let result = PayAdvantageParsing.tokenisation(
            data: json([
                "IsUndetermined": true,
                "CustomerPaymentAccount": ["Code": "acct_6"],
            ]),
            statusCode: 201
        )
        if case .undetermined = result {} else {
            proof.expect(false, "A flagged reply should be unclear even with a stored-card code present.")
        }
    }

    private static let storedCardFailure = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.stored-card-failed",
            title: "A stored card carrying its own failure is not a stored card",
            matters: "An authorisation can read approved while the account it was meant to create "
                + "failed. That used to be handed back as a working stored card.",
            group: .reading
        )
    ) { proof in
        proof.expect(
            PayAdvantageParsing.storedCardFailed(in: [
                "CustomerPaymentAccount": ["Code": "acct_7", "DateFailed": "2026-01-01T00:00:00Z"],
            ]),
            "A failure date on the stored card should be seen."
        )
        proof.expect(
            PayAdvantageParsing.storedCardFailed(in: [
                "CustomerPaymentAccount": ["Code": "acct_7", "Status": "failed"],
            ]),
            "A failed status on the stored card should be seen."
        )
        let result = PayAdvantageParsing.tokenisation(
            data: json([
                "Status": "approved",
                "CustomerPaymentAccount": [
                    "Code": "acct_7",
                    "DateFailed": "2026-01-01T00:00:00Z",
                    "FailCode": "declined",
                ],
            ]),
            statusCode: 201
        )
        if case .declined = result {} else {
            proof.expect(false, "An approved authorisation with a failed stored card should be a refusal.")
        }
    }

    private static let storedCardSuccess = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.stored-card-good",
            title: "A genuinely stored card is reported as stored",
            matters: "The check that keeps the rest honest: after all the tightening, a real "
                + "success still has to come through as one.",
            group: .reading
        )
    ) { proof in
        let result = PayAdvantageParsing.tokenisation(
            data: json([
                "Status": "approved",
                "Code": "auth_8",
                "CvnCheckResponse": "matched",
                "CustomerPaymentAccount": ["Code": "acct_8"],
            ]),
            statusCode: 201
        )
        if case .tokenised(let authorization, let account, let cvn, _) = result {
            proof.expect(account == "acct_8", "The stored-card code should be carried through.")
            proof.expect(authorization == "auth_8", "The authorisation code should be carried through.")
            proof.expect(cvn == "matched", "The security-code answer should be carried through.")
        } else {
            proof.expect(false, "An approved authorisation with a stored card should be tokenised, not \(name(result)).")
        }

        // Approved, but with nothing to charge later: not a usable stored card.
        let noAccount = PayAdvantageParsing.tokenisation(
            data: json(["Status": "approved", "Code": "auth_9"]),
            statusCode: 201
        )
        if case .undetermined = noAccount {} else {
            proof.expect(false, "An approval with no stored-card code cannot be treated as a stored card.")
        }
    }

    // MARK: - Error reporting

    private static let serverErrorFormat = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.error-format",
            title: "The service's own error messages reach the screen",
            matters: "Errors arrive as a list of messages beside an error code. The app looked for "
                + "four other names, so every reason the service gave was thrown away and replaced "
                + "with a bare “HTTP 400” — the exact information needed to fix a setup.",
            group: .reading
        )
    ) { proof in
        // ABC123 is deliberately the code used here. It has the right shape and
        // reads like a real one, but exists nowhere — which is exactly what it
        // was proved to be when it was the suite's own default and every
        // request carrying it came back “not found”.
        let body = json([
            "Messages": ["Customer ABC123 was not found."],
            "ErrorCode": "not_found",
        ])
        let error = PayAdvantageParsing.serverError(body)
        proof.expect(
            error.message?.contains("Customer ABC123 was not found.") == true,
            "The service's message should survive: got \(error.message ?? "nothing")."
        )
        proof.expect(error.code == "not_found", "The error code should be read.")

        let rejected = PayAdvantageParsing.tokenisation(data: body, statusCode: 400)
        if case .requestRejected(let reason, let code) = rejected {
            proof.expect(
                reason.contains("Customer ABC123 was not found."),
                "The rejection should carry the service's words, not a status number."
            )
            proof.expect(code == 400, "The status code should be carried through.")
        } else {
            proof.expect(false, "A 400 with a message should be a rejected request, not \(name(rejected)).")
        }
        proof.note("Read: \(error.message ?? "nothing")")
    }

    private static let modelStateErrors = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.model-state",
            title: "Field-by-field complaints are read too",
            matters: "A malformed body comes back keyed by field name. Without reading it, a "
                + "rejected request says nothing about which field was wrong.",
            group: .reading
        )
    ) { proof in
        let body = json([
            "ModelState": [
                "creditCard.cardNumber": ["The card number is not valid."],
            ],
        ])
        let message = PayAdvantageParsing.serverMessage(body)
        proof.expect(
            message?.contains("The card number is not valid.") == true,
            "The field complaint should be read: got \(message ?? "nothing")."
        )
    }

    private static let rejectionIsNotDecline = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.rejection-not-decline",
            title: "A refused request never marks the card dead",
            matters: "This is the fault that could condemn a whole library. A bad customer code or "
                + "a malformed body was filed as the bank declining the card, so every card in a "
                + "run came out dead without a bank ever seeing one of them.",
            group: .reading
        )
    ) { proof in
        for status in [400, 404, 409, 422] {
            let result = PayAdvantageParsing.tokenisation(
                data: json(["Messages": ["The request was not valid."]]),
                statusCode: status
            )
            if case .requestRejected = result {} else {
                proof.expect(false, "HTTP \(status) should be a rejected request, not \(name(result)).")
            }
        }
        for status in [401, 403] {
            let result = PayAdvantageParsing.tokenisation(data: json([:]), statusCode: status)
            if case .requestRejected = result {} else {
                proof.expect(false, "HTTP \(status) should be a rejected request, not \(name(result)).")
            }
        }
    }

    private static let bankCodeStillDeclines = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.bank-code-declines",
            title: "A real bank code still declines the card",
            matters: "The other half of the same rule: separating rejections from declines must "
                + "not stop a genuine bank refusal being recorded as one.",
            group: .reading
        )
    ) { proof in
        let result = PayAdvantageParsing.tokenisation(
            data: json(["FailCode": "insufficient_funds", "FailReason": "Not enough funds"]),
            statusCode: 400
        )
        if case .declined(_, let code, _) = result {
            proof.expect(code == "insufficient_funds", "The bank's code should be recorded.")
        } else {
            proof.expect(false, "A documented bank code should decline the card, not \(name(result)).")
        }

        for code in PayAdvantageFailCode.allCases where code != .undetermined {
            proof.expect(
                code.isBankVerdict,
                "“\(code.rawValue)” should count as the bank's verdict."
            )
            proof.expect(
                !code.explanation.isEmpty,
                "“\(code.rawValue)” should have plain words to show."
            )
        }
    }

    private static let undeterminedIsNotAVerdict = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.undetermined-not-verdict",
            title: "“Undetermined” is a documented code but not a verdict",
            matters: "It appears on the failure-code list, which makes it look like a bank "
                + "refusal. It means nobody knows yet. Treating it as a refusal kills good cards.",
            group: .reading
        )
    ) { proof in
        proof.expect(
            !PayAdvantageFailCode.undetermined.isBankVerdict,
            "“undetermined” must not count as the bank's verdict."
        )
        let result = PayAdvantageParsing.tokenisation(
            data: json(["FailCode": "undetermined"]),
            statusCode: 400
        )
        if case .declined = result {
            proof.expect(false, "An undetermined code must never mark the card declined.")
        }
    }

    private static let rateLimitRefusal = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.rate-limited",
            title: "A rate-limited card counts as untried",
            matters: "Rate limiting happens at the door, so nothing reached a bank. The card has "
                + "not been tested and can go straight back in the queue.",
            group: .reading
        )
    ) { proof in
        let result = PayAdvantageParsing.tokenisation(data: json([:]), statusCode: 429)
        if case .notAttempted = result {} else {
            proof.expect(false, "HTTP 429 should be recorded as not attempted, not \(name(result)).")
        }
        let money = PayAdvantageParsing.money(data: json([:]), statusCode: 429)
        if case .notAttempted = money {} else {
            proof.expect(false, "A rate-limited money action should be not attempted, not \(name(money)).")
        }
    }

    // MARK: - Lookups

    private static let recordsEnvelope = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.records-envelope",
            title: "Search results are unwrapped from the right place",
            matters: "Results arrive in a records block beside a page summary. The app looked for "
                + "two other names, so every search came back empty and Check Status settled "
                + "nothing it was ever asked to settle.",
            group: .reading
        )
    ) { proof in
        let envelope = json([
            "Records": [["Code": "auth_a"], ["Code": "auth_b"]],
            "Meta": ["TotalRecords": 2, "Page": 1],
        ])
        proof.expect(
            PayAdvantageParsing.records(in: envelope)?.count == 2,
            "A records envelope should yield both rows."
        )
        proof.expect(
            PayAdvantageParsing.records(in: json(["Code": "auth_c"]))?.count == 1,
            "A bare object should count as one record."
        )
        let array = (try? JSONSerialization.data(withJSONObject: [["Code": "auth_d"]])) ?? Data()
        proof.expect(
            PayAdvantageParsing.records(in: array)?.count == 1,
            "A plain array should be read as records."
        )
    }

    private static let emptySearchNeverSuccess = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.empty-search",
            title: "A search that finds nothing is never a success",
            matters: "An empty answer is the absence of news. Reading it as confirmation would "
                + "turn every failed lookup into a stored card.",
            group: .reading
        )
    ) { proof in
        let empty = json(["Records": [], "Meta": ["TotalRecords": 0]])
        let result = PayAdvantageParsing.lookup(data: empty, statusCode: 200)
        if case .undetermined = result {} else {
            proof.expect(false, "An empty search should stay unclear, not \(name(result)).")
        }
    }

    private static let searchIncludesHiddenRecords = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.search-hidden",
            title: "The search asks for the records it is looking for",
            matters: "Voided, captured and failed records are hidden unless asked for — and a "
                + "failed hold is the entire reason anybody runs a status check.",
            group: .reading
        )
    ) { proof in
        let path = PayAdvantageService.searchPath(externalID: "ref-123")
        for flag in ["includeFailed=true", "includeVoided=true", "includeCaptured=true"] {
            proof.expect(path.contains(flag), "The search should carry \(flag).")
        }
        proof.expect(path.contains("externalId="), "The search should be by external reference.")
        proof.expect(
            path.contains("ref") && !path.contains("ref-123 "),
            "The reference should be escaped into the query."
        )
        proof.note(path)
    }

    private static let rateLimitHeaders = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.rate-limit-headers",
            title: "The remaining allowance is read off every reply",
            matters: "Every reply says how much allowance is left and when it resets. Ignoring it "
                + "walks a long run straight into a wall of refusals.",
            group: .reading
        )
    ) { proof in
        let limit = PayAdvantageParsing.rateLimit(from: [
            "x-ratelimit-limit": "100",
            "X-RateLimit-Remaining": "0",
            "Retry-After": "30",
        ])
        proof.expect(limit.limit == 100, "The ceiling should be read whatever the header's casing.")
        proof.expect(limit.remaining == 0, "The remaining allowance should be read.")
        proof.expect(limit.isExhausted, "No allowance left should count as exhausted.")
        proof.expect(limit.suggestedPause == 30, "The pause should follow the stated reset.")

        let generous = PayAdvantageParsing.rateLimit(from: ["X-RateLimit-Remaining": "42"])
        proof.expect(!generous.isExhausted, "Remaining allowance should not trigger a pause.")

        let absurd = PayAdvantageParsing.rateLimit(from: ["Retry-After": "99999"])
        proof.expect(
            absurd.suggestedPause == 120,
            "A silly reset should be clamped to something a person will sit through."
        )
    }

    // MARK: - Money

    private static let voidEmptyBodyIsSuccess = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.void-empty",
            title: "A released hold answers with nothing, and that is the success",
            matters: "A void returns a bare 200 with no body. It is the one call allowed to read "
                + "an empty answer as done.",
            group: .reading
        )
    ) { proof in
        let result = PayAdvantageParsing.money(data: Data(), statusCode: 200, kind: .void)
        proof.expect(
            isSucceeded(result),
            "An empty 200 on a release should be a success, not \(name(result))."
        )

        let voided = PayAdvantageParsing.money(
            data: json(["Status": "voided"]),
            statusCode: 200,
            kind: .void
        )
        proof.expect(isSucceeded(voided), "A voided status on a release should be a success.")

        // The same word answering something else is a surprise, not a success.
        let surprise = PayAdvantageParsing.money(
            data: json(["Status": "voided"]),
            statusCode: 200,
            kind: .capture
        )
        proof.expect(
            isUndetermined(surprise),
            "A capture told the hold was already released should be unclear, not \(name(surprise))."
        )
    }

    private static let chargeWithoutStatusIsUnclear = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.charge-no-status",
            title: "A charge that says nothing is unclear, not taken",
            matters: "On a zero-amount store an unreadable answer is harmless. On a charge the "
                + "money may already have left, and the only safe answer is to say so.",
            group: .reading
        )
    ) { proof in
        let bare = PayAdvantageParsing.money(data: json([:]), statusCode: 200, kind: .authorization)
        proof.expect(
            isUndetermined(bare),
            "A statusless charge should be unclear, not \(name(bare))."
        )

        // Unless the service handed back something concrete enough to prove it.
        let evidenced = PayAdvantageParsing.money(
            data: json(["Payment": ["Code": "pay_x"], "AmountCaptured": "10.00"]),
            statusCode: 200,
            kind: .authorization
        )
        proof.expect(
            isSucceeded(evidenced),
            "A charge with a payment code and a captured amount is real evidence."
        )
    }

    private static let feeInclusiveAmountWins = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.fee-inclusive",
            title: "The figure recorded is what the cardholder actually paid",
            matters: "When fees are on-charged the real figure is larger than the one asked for. "
                + "Recording the request rather than the reply understates every charge.",
            group: .reading
        )
    ) { proof in
        let receipt = PayAdvantageParsing.receipt(
            from: [
                "Code": "auth_f",
                "AmountAuthorized": "10.00",
                "AmountCaptured": "10.00",
                "AmountCapturedIncludingFees": "10.55",
            ],
            kind: .authorization
        )
        proof.expect(
            receipt.amountIncludingFees == "10.55",
            "The fee-inclusive figure should be read: got \(receipt.amountIncludingFees ?? "nothing")."
        )
        proof.expect(
            receipt.settledAmount(requested: "10.00") == "10.55",
            "The fee-inclusive figure should be the one filed."
        )

        let plain = PayAdvantageParsing.receipt(
            from: ["AmountCaptured": "10.00"],
            kind: .authorization
        )
        proof.expect(
            plain.settledAmount(requested: "12.00") == "10.00",
            "What the service says it moved should still outrank what was asked for."
        )
    }

    // MARK: - Rules the app enforces before sending

    private static let customerCodeRules = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.customer-code",
            title: "The customer code is checked before a card is risked",
            matters: "This setting shipped as “customer_1”, which cannot be a Pay Advantage "
                + "customer code. Every request carrying it is refused before reaching a bank.",
            group: .reading
        )
    ) { proof in
        proof.expect(
            !PayAdvantageStore.isValidCustomerCode(PayAdvantageStore.retiredCustomerCode),
            "“customer_1” must never be accepted."
        )
        // The default is now a real code read off the sandbox's own customer
        // list, rather than nothing at all. An empty default was safe but meant
        // a fresh install could not run a single card until somebody went and
        // found one by hand.
        proof.expect(
            PayAdvantageStore.isValidCustomerCode(PayAdvantageStore.defaultCustomerCode),
            "The default customer code should be usable as it ships."
        )
        proof.expect(
            PayAdvantageStore.defaultCustomerCode != PayAdvantageStore.retiredCustomerCode,
            "The retired code must never come back as the default."
        )
        proof.expect(
            PayAdvantageStore.isValidCustomerCode(PayAdvantageTestCards.customerCode),
            "The suite's own customer code should be a usable one."
        )
        for bad in ["abc123", "ABC12", "ABC1234", "ABC-12", "", "   "] {
            proof.expect(
                !PayAdvantageStore.isValidCustomerCode(bad),
                "“\(bad)” should not pass as a customer code."
            )
        }
        // The complaint has to say what to do, not merely that something is
        // wrong — and what it shows has to be a code that actually resolves,
        // or anybody who copies the example lands straight back on “not found”.
        let complaint = PayAdvantageStore.customerCodeComplaint("abc123") ?? ""
        proof.expect(
            complaint.contains(PayAdvantageStore.customerCodeExample),
            "The complaint should show the shape of a real code."
        )
        proof.expect(
            PayAdvantageStore.isValidCustomerCode(PayAdvantageStore.customerCodeExample),
            "The example shown to the user must itself be a valid code."
        )
    }

    private static let amountRules = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.amount-rules",
            title: "An impossible amount is refused before it is sent",
            matters: "A mistyped figure caught here costs nothing. Caught by the gateway it costs "
                + "an allowance, and caught by nobody it becomes a real transaction.",
            group: .reading
        )
    ) { proof in
        proof.expect(MoneyAmount.complaint("10.00") == nil, "$10.00 should be a fine amount.")
        proof.expect(MoneyAmount.complaint("0") != nil, "Nothing is not an amount.")
        proof.expect(MoneyAmount.complaint("-5.00") != nil, "A negative amount should be refused.")
        proof.expect(
            MoneyAmount.complaint("0.50") != nil,
            "An amount under the \(MoneyAmount.display(MoneyAmount.minimum)) minimum should be refused."
        )
        proof.expect(
            MoneyAmount.complaint("100000.00") != nil,
            "An amount over the ceiling should be refused."
        )
        proof.expect(
            MoneyAmount.complaint("10.005") != nil,
            "More decimal places than money has should be refused."
        )
        proof.expect(MoneyAmount.complaint("") != nil, "An empty amount should be refused.")
        proof.expect(
            MoneyLedger.livenessHoldAmount == "10.00",
            "The liveness hold should be $10.00, inside card scheme guidance."
        )
    }

    private static let holdRules = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.hold-rules",
            title: "A lapsed hold stops offering buttons that cannot work",
            matters: "The service refuses both capture and release once a hold has expired. "
                + "Offering them anyway produces nothing but a rejected request.",
            group: .reading
        )
    ) { proof in
        let now = Date()
        let live = MoneyActionRecord(
            cardID: "card",
            kind: .hold,
            outcome: .succeeded,
            amount: "10.00",
            externalID: "ref",
            authorizationCode: "auth_h",
            expiresAt: now.addingTimeInterval(3600)
        )
        proof.expect(live.isOpenHold, "A successful unsettled hold is an open hold.")
        proof.expect(live.isActionable(asOf: now), "A live hold should still be actionable.")
        proof.expect(!live.hasLapsed(asOf: now), "A hold with an hour left has not lapsed.")
        proof.expect(
            live.expiresInDescription(asOf: now) != nil,
            "An open hold should say how long it has left."
        )
        proof.expect(live.heldAmount == 10, "An open hold's money is still held.")

        let lapsed = MoneyActionRecord(
            cardID: "card",
            kind: .hold,
            outcome: .succeeded,
            amount: "10.00",
            externalID: "ref",
            authorizationCode: "auth_h",
            expiresAt: now.addingTimeInterval(-3600)
        )
        proof.expect(lapsed.hasLapsed(asOf: now), "An expired hold has lapsed.")
        proof.expect(!lapsed.isActionable(asOf: now), "A lapsed hold must not be actionable.")
        proof.expect(
            lapsed.expiresInDescription(asOf: now) == "Lapsed",
            "A lapsed hold should say so plainly."
        )

        let codeless = MoneyActionRecord(
            cardID: "card",
            kind: .hold,
            outcome: .succeeded,
            amount: "10.00",
            externalID: "ref"
        )
        proof.expect(
            !codeless.isActionable(asOf: now),
            "A hold with no authorisation code has nothing to capture."
        )
    }

    private static let movedMoneyTotals = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.moved-totals",
            title: "Only money that actually moved counts as moved",
            matters: "The running total is the one figure that says how much this app has taken "
                + "from real cards. Counting a refused or unclear attempt in it would overstate "
                + "what was actually charged — and there is no refund to correct it with.",
            group: .reading
        )
    ) { proof in
        let charge = MoneyActionRecord(
            cardID: "card",
            kind: .charge,
            outcome: .succeeded,
            amount: "25.00",
            externalID: "ref",
            paymentCode: "pay_1"
        )
        proof.expect(charge.movedAmount == 25, "A successful charge moved money.")

        for outcome in [MoneyActionOutcome.declined, .undetermined, .failed] {
            let attempt = MoneyActionRecord(
                cardID: "card",
                kind: .charge,
                outcome: outcome,
                amount: "25.00",
                externalID: "ref",
                paymentCode: "pay_1"
            )
            proof.expect(
                attempt.movedAmount == 0,
                "A \(outcome.rawValue.lowercased()) charge must not count as money taken."
            )
        }

        // A hold is not money taken until it is captured.
        let hold = MoneyActionRecord(
            cardID: "card",
            kind: .hold,
            outcome: .succeeded,
            amount: "10.00",
            externalID: "ref"
        )
        proof.expect(hold.movedAmount == 0, "An open hold has not taken anything yet.")
        proof.expect(hold.heldAmount == 10, "An open hold is holding its amount.")

        // Every kind the app can still perform, and nothing it cannot.
        proof.expect(
            MoneyActionKind.allCases.count == 4,
            "There should be exactly four money actions left — got \(MoneyActionKind.allCases.count)."
        )
        proof.expect(
            !MoneyActionKind.allCases.contains { $0.rawValue.lowercased().contains("refund") },
            "No money action may give money back."
        )
    }

    // MARK: - Fixtures and formats

    private static let cardTablesDiffer = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.card-tables",
            title: "The two test card tables are genuinely different",
            matters: "Payments and holds each have their own table, and the same outcome has a "
                + "different number in each. Using one table's numbers for the other tests "
                + "whatever those numbers happen to mean somewhere else.",
            group: .reading
        )
    ) { proof in
        let payments = PayAdvantageTestCards.Payments.visa
        let holds = PayAdvantageTestCards.Holds.visa

        proof.expect(
            payments[.declined] != holds[.declined],
            "A declined payment and a declined hold are different numbers."
        )
        proof.expect(
            payments[.undetermined] != holds[.undetermined],
            "An undetermined payment and an undetermined hold are different numbers."
        )
        proof.expect(
            payments[.success] == holds[.success],
            "Only the success number is shared across both tables."
        )
        proof.expect(
            PayAdvantageTestCards.Table.allCases.count == 2,
            "Only the tables the app can actually exercise should be kept."
        )
        proof.expect(
            PayAdvantageTestCards.Holds.mastercardFailsOnCapture.hasPrefix("516222"),
            "The Mastercard capture-failure card sits on the 516222 prefix, not 516227."
        )

        for table in PayAdvantageTestCards.Table.allCases {
            proof.expect(
                table.visa.count == PayAdvantageTestCards.Outcome.allCases.count,
                "The \(table.rawValue) Visa table should cover every documented outcome."
            )
            proof.expect(
                table.mastercard.count == PayAdvantageTestCards.Outcome.allCases.count,
                "The \(table.rawValue) Mastercard table should cover every documented outcome."
            )
        }

        let expiry = PayAdvantageTestCards.futureExpiry()
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        proof.expect(expiry.year > year, "The test expiry should be comfortably in the future.")
    }

    private static let datesAndSecurityCodes = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.dates-cvn",
            title: "Odd date and security-code shapes are still read",
            matters: "This service stamps dates with seven fractional digits, which the strict "
                + "reader rejects outright — and a hold with no expiry read off it is a hold "
                + "nobody knows the deadline for.",
            group: .reading
        )
    ) { proof in
        proof.expect(
            PayAdvantageParsing.date("2026-03-04T05:06:07.1234567Z") != nil,
            "A seven-digit fractional timestamp should be read."
        )
        proof.expect(
            PayAdvantageParsing.date("2026-03-04T05:06:07Z") != nil,
            "A plain timestamp should be read."
        )
        proof.expect(PayAdvantageParsing.date("not a date") == nil, "Nonsense should not parse.")

        proof.expect(
            PayAdvantageParsing.cvnText("matched") == "matched",
            "A plain security-code answer should be read."
        )
        proof.expect(
            PayAdvantageParsing.cvnText(["Response": "failed"]) == "failed",
            "A security-code answer wrapped in an object should be read."
        )
        proof.expect(PayAdvantageParsing.cvnText(nil) == nil, "A missing answer stays missing.")

        let receipt = PayAdvantageParsing.receipt(
            from: ["DateExpires": "2026-03-04T05:06:07.1234567Z"],
            kind: .authorization
        )
        proof.expect(receipt.expiresAt != nil, "A hold's expiry should be read off the reply.")
    }

    private static let moneyStaysExact = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.money-exact",
            title: "Money never goes near binary floating point",
            matters: "A figure routed through a float comes back as 10.199999999999999. Money is "
                + "kept as exact text everywhere in this app for that reason.",
            group: .reading
        )
    ) { proof in
        proof.expect(
            PayAdvantageParsing.amountText("10.10") == "10.10",
            "An exact amount should survive being read."
        )
        proof.expect(
            MoneyAmount.decimal("0.1")! + MoneyAmount.decimal("0.2")! == MoneyAmount.decimal("0.3")!,
            "Decimal arithmetic should be exact."
        )
        proof.expect(
            MoneyAmount.text(MoneyAmount.decimal("10.10")!) == "10.10",
            "A decimal should come back as the same text."
        )
        proof.expect(
            MoneyAmount.display("10.5") == "$10.50",
            "A displayed amount should carry both decimal places."
        )
        proof.expect(
            MoneyAmount.jsonNumber("10.10") == NSDecimalNumber(string: "10.10"),
            "The figure handed to the encoder should keep every digit."
        )
    }

    // MARK: - Measured against the live gateway

    private static let liveSuccessWord = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.live-success-word",
            title: "“success” is read as a stored card",
            matters: "The documentation says a hold answers “approved”. The live gateway actually "
                + "answers “success”, on every stored card, hold and capture. Trusting the "
                + "documentation over the wire here would report every genuinely stored card as "
                + "unclear — a working card thrown away on every run.",
            group: .reading
        )
    ) { proof in
        proof.expect(
            PayAdvantageStatus(text: "success")?.resolution == .approved,
            "“success” must be a final approval."
        )
        // The exact 201 body the sandbox returned for a stored card.
        let result = PayAdvantageParsing.tokenisation(
            data: json([
                "Code": "K9RVSA",
                "Status": "success",
                "FailCode": NSNull(),
                "FailReason": NSNull(),
                "DateFailed": NSNull(),
                "CvnCheckResponse": "matched",
                "IsProcessing": false,
                "AmountAuthorized": 0,
                "CustomerPaymentAccount": ["Code": "G9RVSA", "DateFailed": NSNull()],
            ]),
            statusCode: 201
        )
        if case .tokenised(let authorization, let account, let cvn, _) = result {
            proof.expect(account == "G9RVSA", "The stored-card code should be read.")
            proof.expect(authorization == "K9RVSA", "The authorisation code should be kept for a status check.")
            proof.expect(cvn == "matched", "The security-code answer should be read from CvnCheckResponse.")
        } else {
            proof.expect(false, "A live success body should store the card, not \(name(result)).")
        }
    }

    private static let liveDeclineShape = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.live-decline-shape",
            title: "A decline arrives as HTTP 422, not as a body with a status",
            matters: "A declined card does not come back with “declined” on it. The gateway answers "
                + "HTTP 422 with the single word “Declined.” — which the app used to read as the "
                + "*request* being refused, stopping the entire run on the first bad card. That is "
                + "the one thing a card runner must never do.",
            group: .reading
        )
    ) { proof in
        let result = PayAdvantageParsing.tokenisation(
            data: json(["ErrorCode": "unprocessable", "Messages": ["Declined."]]),
            statusCode: 422
        )
        if case .declined(_, let code, _) = result {
            proof.expect(code == "declined", "The decline should be recorded under the documented code.")
        } else {
            proof.expect(false, "“Declined.” should refuse the card, not \(name(result)).")
        }

        // The same shape on a charge is the bank refusing, not a bad request.
        let money = PayAdvantageParsing.money(
            data: json(["ErrorCode": "unprocessable", "Messages": ["Declined."]]),
            statusCode: 422,
            kind: .authorization
        )
        proof.expect(isDeclined(money), "A declined charge should be recorded as declined.")

        // A rule violation is unprocessable too, but it is not a bank verdict.
        let captured = PayAdvantageParsing.money(
            data: json([
                "ErrorCode": "unprocessable",
                "Messages": ["Payment Authorisation has already been captured."],
            ]),
            statusCode: 422,
            kind: .void
        )
        if case .notAttempted = captured {} else {
            proof.expect(false, "An already-captured hold is not a decline — got \(captured).")
        }
    }

    private static let liveMissingFieldShape = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.live-missing-field",
            title: "A missing field stops the run and never blames the card",
            matters: "The gateway requires a cardholder name and answers HTTP 400 “request_error” "
                + "without one. Every card in the run would fail identically, so this must stop the "
                + "run rather than mark cards dead — the exact separation the repair was built on.",
            group: .reading
        )
    ) { proof in
        let result = PayAdvantageParsing.tokenisation(
            data: json([
                "ErrorCode": "request_error",
                "Messages": ["The Cardholder field is required."],
            ]),
            statusCode: 400
        )
        if case .requestRejected(let reason, _) = result {
            proof.expect(
                reason.contains("Cardholder"),
                "The service's own words should reach the screen."
            )
        } else {
            proof.expect(false, "A missing field should stop the run, not \(name(result)).")
        }

        let missingCustomer = PayAdvantageParsing.tokenisation(
            data: json(["ErrorCode": "not_found", "Messages": ["Customer 'ABC123' Not Found."]]),
            statusCode: 404
        )
        if case .requestRejected = missingCustomer {} else {
            proof.expect(false, "A missing customer must never mark a card dead.")
        }
    }

    private static let liveResultWrapper = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.live-result-wrapper",
            title: "The slow path's wrapped reply is unwrapped",
            matters: "An undetermined authorisation comes back as HTTP 504 with the whole record "
                + "nested inside a “Result” wrapper. Reading only the top level threw away both the "
                + "status and the code — on the one reply whose entire purpose is to be looked up "
                + "again later.",
            group: .reading
        )
    ) { proof in
        let wrapped = json([
            "Result": [
                "Code": "E9RVSA",
                "Status": "undetermined",
                "ExternalID": "suite-probe",
                "AmountAuthorized": 0,
            ],
        ])
        proof.expect(
            PayAdvantageParsing.payload(PayAdvantageParsing.jsonObject(wrapped) ?? [:])["Code"] as? String == "E9RVSA",
            "The wrapper should be unwrapped before anything is read."
        )

        let result = PayAdvantageParsing.tokenisation(data: wrapped, statusCode: 504)
        if case .undetermined(let reason, _) = result {
            proof.expect(
                reason.localizedCaseInsensitiveContains("undetermined"),
                "The reason should say what the service actually answered, not just the status number."
            )
        } else {
            proof.expect(false, "A wrapped undetermined reply should be unclear, not \(name(result)).")
        }

        // The same wrapper on a search result must still find the record.
        let rows = PayAdvantageParsing.records(in: json(["Result": ["Records": [["Code": "E9RVSA"]]]]))
        proof.expect(rows?.count == 1, "A wrapped search envelope should still yield its records.")
    }

    private static let liveDeclinedRecordSettles = OfflineCheck(
        check: PayAdvantageCheck(
            id: "reading.live-declined-record",
            title: "Check Status settles a declined card instead of leaving it unclear",
            matters: "A decline leaves a record behind with the status “failure” on it — another "
                + "word the documentation never lists. Without it, every declined card looked up "
                + "later came back unclear, so the recovery path could never actually settle the "
                + "one case it exists for.",
            group: .reading
        )
    ) { proof in
        proof.expect(
            PayAdvantageStatus(text: "failure")?.resolution == .failed,
            "“failure” must be read as a refusal."
        )
        // The exact record the sandbox stored after a declined authorisation.
        let result = PayAdvantageParsing.lookup(
            data: json([
                "Code": "V9RVSA",
                "Status": "failure",
                "FailCode": "declined",
                "FailReason": "Declined.",
                "DateFailed": "2026-08-26T13:25:05.457+10:00",
                "CvnCheckResponse": "matched",
                "CustomerPaymentAccount": ["Code": "39RVSA", "DateFailed": NSNull()],
            ]),
            statusCode: 200
        )
        if case .declined(let reason, let code, _) = result {
            proof.expect(code == "declined", "The bank's own code should settle the card.")
            proof.expect(reason?.contains("Declined") == true, "The service's wording should be kept.")
        } else {
            proof.expect(false, "A stored failure record should settle as declined, not \(name(result)).")
        }

        // A stored-card code on a failed authorisation must not read as stored.
        if case .tokenised = result {
            proof.expect(false, "A refused authorisation must never report the card as stored.")
        }
    }

    // MARK: - Helpers

    private static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private static func isSucceeded(_ result: PayAdvantageMoneyResult) -> Bool {
        if case .succeeded = result { return true }
        return false
    }

    private static func isDeclined(_ result: PayAdvantageMoneyResult) -> Bool {
        if case .declined = result { return true }
        return false
    }

    private static func isUndetermined(_ result: PayAdvantageMoneyResult) -> Bool {
        if case .undetermined = result { return true }
        return false
    }

    /// The name of a result, for a complaint that says what actually happened.
    static func name(_ result: PayAdvantageMoneyResult) -> String {
        switch result {
        case .succeeded: "a success"
        case .declined: "a decline"
        case .undetermined: "unclear"
        case .notAttempted: "not attempted"
        }
    }

    static func name(_ result: PayAdvantageTokeniseResult) -> String {
        switch result {
        case .tokenised: "stored"
        case .declined: "declined"
        case .undetermined: "unclear"
        case .notAttempted: "not attempted"
        case .requestRejected: "a rejected request"
        }
    }
}
