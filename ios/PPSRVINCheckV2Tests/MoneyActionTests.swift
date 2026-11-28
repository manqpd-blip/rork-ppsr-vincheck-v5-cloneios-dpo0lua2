import XCTest
@testable import PPSRVINCheckV2

// MARK: - Doubles

/// An HTTP transport driven by a script, recording every request it saw.
private actor MoneyTransport: PayAdvantageTransport {
    typealias Handler = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    struct Seen: Sendable {
        let path: String
        let method: String
        let body: [String: Any]?
    }

    private let handler: Handler
    private(set) var seen: [Seen] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var body: [String: Any]?
        if let data = request.httpBody {
            body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        seen.append(Seen(
            path: request.url?.path ?? "",
            method: request.httpMethod ?? "",
            body: body
        ))
        return try await handler(request)
    }

    func paths(method: String) -> [String] {
        seen.filter { $0.method == method }.map(\.path)
    }

    func body(forPathSuffix suffix: String) -> [String: Any]? {
        seen.first { $0.path.hasSuffix(suffix) }?.body
    }

    var methods: [String] { seen.map(\.method) }
}

/// A money service that answers from a queue and records what was asked of it.
private actor ScriptedMoney: MoneyServicing {
    struct Call: Sendable, Equatable {
        let kind: MoneyActionKind
        let amount: String
        let reference: String
    }

    private var answers: [PayAdvantageMoneyResult]
    private(set) var calls: [Call] = []
    private(set) var statusChecks: [String] = []
    private var statusAnswers: [PayAdvantageMoneyResult] = []

    init(_ answers: [PayAdvantageMoneyResult]) {
        self.answers = answers
    }

    /// What the read-only status check should answer, in order.
    func scriptStatusChecks(_ answers: [PayAdvantageMoneyResult]) {
        statusAnswers = answers
    }

    private func next() -> PayAdvantageMoneyResult {
        answers.isEmpty ? .notAttempted(reason: "no answer scripted") : answers.removeFirst()
    }

    func charge(accountCode: String, amount: String, externalID: String, description: String) async -> PayAdvantageMoneyResult {
        calls.append(Call(kind: .charge, amount: amount, reference: accountCode))
        return next()
    }

    func hold(accountCode: String, amount: String, externalID: String, description: String) async -> PayAdvantageMoneyResult {
        calls.append(Call(kind: .hold, amount: amount, reference: accountCode))
        return next()
    }

    func capture(authorizationCode: String, amount: String) async -> PayAdvantageMoneyResult {
        calls.append(Call(kind: .capture, amount: amount, reference: authorizationCode))
        return next()
    }

    func release(authorizationCode: String) async -> PayAdvantageMoneyResult {
        calls.append(Call(kind: .release, amount: "", reference: authorizationCode))
        return next()
    }

    func checkMoneyStatus(
        authorizationCode: String?,
        paymentCode: String?,
        externalID: String,
        kind: MoneyRequestKind
    ) async -> PayAdvantageMoneyResult {
        statusChecks.append(externalID)
        guard !statusAnswers.isEmpty else {
            return .undetermined(reason: "no status answer scripted")
        }
        return statusAnswers.removeFirst()
    }
}

// MARK: - Fixtures

private func moneyResponse(_ status: Int) -> HTTPURLResponse {
    HTTPURLResponse(
        url: URL(string: "https://api.test.payadvantage.com.au/v3/anything")!,
        statusCode: status,
        httpVersion: nil,
        headerFields: ["Content-Type": "application/json"]
    )!
}

private func moneyData(_ dict: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: dict)
}

private func moneyAuth() -> (Data, HTTPURLResponse) {
    (moneyData(["token": "tok-1", "expires_in": 1800]), moneyResponse(200))
}

// MARK: - Part 1: reading the verdict

/// The fault that mattered most: an unclear answer arriving dressed as a
/// stored, working card.
final class PayAdvantageVerdictTests: XCTestCase {
    /// The exact shape the docs give for a created payment authorization, with
    /// the one field that decides everything swapped out.
    private func documentedBody(
        status: String,
        accountCode: String? = "ABC123",
        payment: [String: Any]? = nil,
        failReason: Any = NSNull(),
        failCode: Any = NSNull()
    ) -> [String: Any] {
        var dict: [String: Any] = [
            "Code": "ABC123",
            "Status": status,
            "ExternalID": "Your External ID",
            "AmountAuthorized": 123.45,
            "DateFailed": NSNull(),
            "FailReason": failReason,
            "FailCode": failCode,
            "CvnCheckResponse": "none",
            "IsProcessing": false,
        ]
        if let accountCode {
            dict["CustomerPaymentAccount"] = ["Code": accountCode, "DateFailed": NSNull()]
        }
        if let payment {
            dict["Payment"] = payment
        }
        return dict
    }

    func testAnUndeterminedVerdictIsNeverReportedAsAStoredCard() {
        // The whole point. The service hands back a card code *and* says it
        // could not determine the result; the code alone used to win.
        let result = PayAdvantageParsing.tokenisation(
            dict: documentedBody(status: "undetermined"),
            statusCode: 201
        )

        guard case .undetermined = result else {
            return XCTFail("an undetermined verdict was reported as \(result)")
        }
    }

    func testADeclinedVerdictIsADeclineEvenWithACardCodePresent() {
        let result = PayAdvantageParsing.tokenisation(
            dict: documentedBody(status: "declined", failReason: "Insufficient Funds", failCode: "51"),
            statusCode: 201
        )

        XCTAssertEqual(
            result,
            .declined(reason: "Insufficient Funds", failCode: "51", cvnResponse: "none")
        )
    }

    /// The heart of it. These are the words the service actually sends, and the
    /// three the app used to look for — success, failure, error — appear
    /// nowhere in the API.
    func testTheDocumentedStatusWordsAreTheOnesRead() {
        XCTAssertEqual(PayAdvantageStatus(text: "approved")?.resolution, .approved)
        XCTAssertEqual(PayAdvantageStatus(text: "succeeded")?.resolution, .approved)
        XCTAssertEqual(PayAdvantageStatus(text: "settled")?.resolution, .approved)
        XCTAssertEqual(PayAdvantageStatus(text: "declined")?.resolution, .failed)
        XCTAssertEqual(PayAdvantageStatus(text: "failed")?.resolution, .failed)
        XCTAssertEqual(PayAdvantageStatus(text: "pending")?.resolution, .inFlight)
        XCTAssertEqual(PayAdvantageStatus(text: "processing")?.resolution, .inFlight)
        XCTAssertEqual(PayAdvantageStatus(text: "agreement_created")?.resolution, .inFlight)
        XCTAssertEqual(PayAdvantageStatus(text: "undetermined")?.resolution, .unclear)

        // The words that used to drive every decision are not real statuses.
        XCTAssertNil(PayAdvantageStatus(text: "success"))
        XCTAssertNil(PayAdvantageStatus(text: "failure"))
        XCTAssertNil(PayAdvantageStatus(text: "error"))
    }

    func testAnApprovedVerdictWithACodeStoresTheCard() {
        let result = PayAdvantageParsing.tokenisation(
            dict: documentedBody(status: "approved"),
            statusCode: 201
        )

        XCTAssertEqual(
            result,
            .tokenised(
                authorizationCode: "ABC123",
                accountCode: "ABC123",
                cvnResponse: "none",
                status: "approved"
            )
        )
    }

    func testAnApprovedVerdictWithoutACardCodeIsStillUnclear() {
        // Approved, but nothing to charge later. That is not a stored card.
        let result = PayAdvantageParsing.tokenisation(
            dict: documentedBody(status: "approved", accountCode: nil),
            statusCode: 201
        )

        guard case .undetermined = result else {
            return XCTFail("expected undetermined, got \(result)")
        }
    }

    /// A word the app has never heard of must never be optimistically read as
    /// a success — which is exactly what used to happen to every real status.
    func testAnUnrecognisedStatusIsUnclearRatherThanStored() {
        let result = PayAdvantageParsing.tokenisation(
            dict: documentedBody(status: "whatever_comes_next"),
            statusCode: 201
        )

        guard case .undetermined = result else {
            return XCTFail("an unknown status was reported as \(result)")
        }
    }

    func testAStoredCardThatItselfFailedIsNotAStoredCard() {
        // The authorisation reads approved while the account it was meant to
        // create carries its own failure date.
        var body = documentedBody(status: "approved")
        body["CustomerPaymentAccount"] = [
            "Code": "ABC123",
            "DateFailed": "2026-01-01T00:00:00Z",
        ]

        let result = PayAdvantageParsing.tokenisation(dict: body, statusCode: 201)

        guard case .declined = result else {
            return XCTFail("a failed stored card was reported as \(result)")
        }
    }

    func testTheExplicitUndeterminedFlagIsRead() {
        let result = PayAdvantageParsing.tokenisation(
            dict: ["IsUndetermined": true, "CustomerPaymentAccount": ["Code": "Y1"]],
            statusCode: 201
        )

        guard case .undetermined = result else {
            return XCTFail("the undetermined flag was ignored, got \(result)")
        }
    }

    func testTheDeclineReasonIsReadFromInsideThePaymentObject() {
        // Where a charge puts its failure. Reading only the top level meant
        // every real decline reason arrived empty.
        let result = PayAdvantageParsing.tokenisation(
            dict: documentedBody(
                status: "declined",
                payment: [
                    "Code": "123456",
                    "Status": "failed",
                    "FailReason": "Card reported lost",
                    "FailCode": 41,
                ]
            ),
            statusCode: 201
        )

        XCTAssertEqual(
            result,
            .declined(reason: "Card reported lost", failCode: "41", cvnResponse: "none")
        )
    }

    /// An approved charge whose payment failed behind it is a failure. An
    /// approved charge whose payment is merely pending is not.
    func testAFailedPaymentOutranksAnApprovedCharge() {
        let failed = PayAdvantageParsing.tokenisation(
            dict: documentedBody(
                status: "approved",
                payment: ["Status": "failed", "FailCode": "insufficient_funds"]
            ),
            statusCode: 201
        )
        guard case .declined = failed else {
            return XCTFail("a failed payment was reported as \(failed)")
        }

        let pending = PayAdvantageParsing.tokenisation(
            dict: documentedBody(status: "approved", payment: ["Status": "pending"]),
            statusCode: 201
        )
        guard case .tokenised = pending else {
            return XCTFail("a pending settlement should not spoil an approval, got \(pending)")
        }
    }

    func testADocumentedFailCodeSpellsItselfOut() {
        let result = PayAdvantageParsing.tokenisation(
            dict: documentedBody(status: "declined", failCode: "insufficient_funds"),
            statusCode: 201
        )

        XCTAssertEqual(
            result,
            .declined(
                reason: "There was not enough money on the card.",
                failCode: "insufficient_funds",
                cvnResponse: "none"
            )
        )
    }

    func testATopLevelReasonWinsOverTheNestedOne() {
        let result = PayAdvantageParsing.tokenisation(
            dict: documentedBody(
                status: "declined",
                payment: ["FailReason": "nested", "FailCode": "99"],
                failReason: "top level",
                failCode: "51"
            ),
            statusCode: 201
        )

        XCTAssertEqual(
            result,
            .declined(reason: "top level", failCode: "51", cvnResponse: "none")
        )
    }

    func testRateLimitingMeansNothingWasSentRatherThanUnclear() {
        let result = PayAdvantageParsing.tokenisation(
            data: moneyData(["message": "Request limit exceeded."]),
            statusCode: 429
        )

        guard case .notAttempted = result else {
            return XCTFail("a rate limit must read as not sent, got \(result)")
        }
    }

    func testAResponseWithNoVerdictStillFallsBackToTheOldEvidence() {
        // Older gateways answer without a Status at all; the previous rules
        // have to keep working for them.
        let stored = PayAdvantageParsing.tokenisation(
            dict: ["Code": "Z1", "CustomerPaymentAccount": ["Code": "Y1"]],
            statusCode: 200
        )
        guard case .tokenised(_, let account, _, _) = stored else {
            return XCTFail("expected tokenised, got \(stored)")
        }
        XCTAssertEqual(account, "Y1")

        let processing = PayAdvantageParsing.tokenisation(dict: ["IsProcessing": true], statusCode: 200)
        guard case .undetermined = processing else {
            return XCTFail("expected undetermined, got \(processing)")
        }
    }

    func testAFailedDateOutranksAStoredCodeWhenThereIsNoVerdict() {
        let result = PayAdvantageParsing.tokenisation(
            dict: [
                "DateFailed": "2026-01-01T00:00:00Z",
                "FailReason": "Declined",
                "CustomerPaymentAccount": ["Code": "Y1"],
            ],
            statusCode: 200
        )

        guard case .declined = result else {
            return XCTFail("a failure must never read as stored, got \(result)")
        }
    }

    func testTheVerdictIsReadWhateverCaseItArrivesIn() {
        for text in ["UNDETERMINED", "Undetermined", " undetermined "] {
            let result = PayAdvantageParsing.tokenisation(
                dict: ["Status": text, "CustomerPaymentAccount": ["Code": "Y1"]],
                statusCode: 201
            )
            guard case .undetermined = result else {
                return XCTFail("\(text) was read as \(result)")
            }
        }
    }

    /// The envelope a search really answers with. Reading only `Data`/`Items`
    /// meant every status check reported "no record of this attempt".
    func testTheDocumentedSearchEnvelopeIsUnwrapped() {
        let payload = moneyData([
            "Records": [["Status": "approved", "Code": "A1", "CustomerPaymentAccount": ["Code": "Y9"]]],
            "Meta": ["TotalRecords": 1, "Page": 1],
        ])

        let result = PayAdvantageParsing.lookup(data: payload, statusCode: 200)

        guard case .tokenised(_, let account, _, _) = result else {
            return XCTFail("expected tokenised, got \(result)")
        }
        XCTAssertEqual(account, "Y9")
    }

    func testTheOlderEnvelopeNamesStillWork() {
        let payload = moneyData([
            "Data": [["Status": "approved", "Code": "A1", "CustomerPaymentAccount": ["Code": "Y9"]]]
        ])

        guard case .tokenised = PayAdvantageParsing.lookup(data: payload, statusCode: 200) else {
            return XCTFail("the older envelope stopped being read")
        }
    }

    /// The documented error body: a list of messages beside an error code.
    /// Neither name was being read, so every reason was replaced by "HTTP 400".
    func testTheDocumentedErrorBodyBecomesTheMessage() {
        let payload = moneyData([
            "Messages": ["Amount is required.", "Customer not found."],
            "ErrorCode": "invalid_request",
        ])

        let result = PayAdvantageParsing.tokenisation(data: payload, statusCode: 422)

        guard case .requestRejected(let reason, let code) = result else {
            return XCTFail("expected requestRejected, got \(result)")
        }
        XCTAssertEqual(code, 422)
        XCTAssertTrue(reason.contains("Amount is required."), reason)
        XCTAssertTrue(reason.contains("Customer not found."), reason)
        XCTAssertTrue(reason.contains("invalid_request"), reason)
    }

    func testTheOlderErrorListStillWorks() {
        let payload = moneyData(["Errors": [["Message": "Amount is required."]]])

        guard case .requestRejected(let reason, _) =
            PayAdvantageParsing.tokenisation(data: payload, statusCode: 422) else {
            return XCTFail("expected requestRejected")
        }
        XCTAssertEqual(reason, "Amount is required.")
    }

    /// The fault that could condemn a whole library: a refused *request* filed
    /// as the bank refusing the *card*.
    func testARejectedRequestNeverMarksTheCardDead() {
        for status in [400, 404, 409, 422] {
            let result = PayAdvantageParsing.tokenisation(
                data: moneyData(["Messages": ["Customer code is not valid."]]),
                statusCode: status
            )
            guard case .requestRejected = result else {
                return XCTFail("HTTP \(status) was reported as \(result)")
            }
        }
    }

    func testARefusedLoginIsARejectedRequestRatherThanADecline() {
        for status in [401, 403] {
            let result = PayAdvantageParsing.tokenisation(
                data: moneyData(["Messages": ["No permission."]]),
                statusCode: status
            )
            guard case .requestRejected = result else {
                return XCTFail("HTTP \(status) was reported as \(result)")
            }
        }
    }

    /// A rejection that does carry the bank's own verdict is still a decline.
    func testARejectionCarryingABankCodeIsStillADecline() {
        let result = PayAdvantageParsing.tokenisation(
            data: moneyData(["FailCode": "suspected_fraud", "Messages": ["Refused."]]),
            statusCode: 422
        )

        guard case .declined(_, let failCode, _) = result else {
            return XCTFail("expected declined, got \(result)")
        }
        XCTAssertEqual(failCode, "suspected_fraud")
    }

    /// `undetermined` is a documented fail code, but it means nobody knows —
    /// never that the card is bad.
    func testAnUndeterminedFailCodeIsNotABankVerdict() {
        XCTAssertFalse(PayAdvantageFailCode.undetermined.isBankVerdict)
        XCTAssertTrue(PayAdvantageFailCode.declined.isBankVerdict)
        XCTAssertTrue(PayAdvantageFailCode.insufficientFunds.isBankVerdict)

        let result = PayAdvantageParsing.tokenisation(
            data: moneyData(["FailCode": "undetermined", "Messages": ["No answer."]]),
            statusCode: 422
        )
        guard case .requestRejected = result else {
            return XCTFail("an undetermined code must not mark a card dead, got \(result)")
        }
    }

    func testTheRateLimitHeadersAreRead() {
        let limit = PayAdvantageParsing.rateLimit(from: [
            "X-RateLimit-Limit": "100",
            "X-RateLimit-Remaining": "0",
            "X-RateLimit-Reset": "30",
        ])

        XCTAssertEqual(limit.limit, 100)
        XCTAssertEqual(limit.remaining, 0)
        XCTAssertTrue(limit.isExhausted)
        XCTAssertEqual(limit.suggestedPause, 30)
    }

    func testTheRateLimitHeadersAreReadWhateverTheirCasing() {
        let limit = PayAdvantageParsing.rateLimit(from: ["retry-after": "12"])
        XCTAssertEqual(limit.suggestedPause, 12)
    }
}

// MARK: - Money verdicts

/// The same vocabulary fault, on the side where real money is at stake.
final class MoneyVerdictTests: XCTestCase {
    func testAPaymentStillProcessingIsNeverReportedAsMoneyTaken() {
        for status in ["pending", "processing"] {
            let result = PayAdvantageParsing.money(
                dict: ["Code": "A1", "Status": status, "Payment": ["Code": "P1"]],
                statusCode: 201
            )
            guard case .undetermined = result else {
                return XCTFail("a \(status) payment was reported as \(result)")
            }
        }
    }

    func testAFailedPaymentWithoutACodeIsStillAFailure() {
        // No fail code, no fail date — this used to fall past every check and
        // land on success.
        let result = PayAdvantageParsing.money(
            dict: ["Code": "A1", "Status": "failed"],
            statusCode: 201
        )

        guard case .declined = result else {
            return XCTFail("a failed payment was reported as \(result)")
        }
    }

    func testAStatuslessChargeReplyIsUnclearRatherThanSuccessful() {
        let result = PayAdvantageParsing.money(dict: [:], statusCode: 201)

        guard case .undetermined = result else {
            return XCTFail("an empty charge reply was reported as \(result)")
        }
    }

    /// A void answers 200 with nothing in it, and that really is its success.
    func testAnEmptyVoidReplyIsStillASuccess() {
        let result = PayAdvantageParsing.money(dict: [:], statusCode: 200, kind: .void)

        guard case .succeeded = result else {
            return XCTFail("an empty void reply was reported as \(result)")
        }
    }

    func testAVoidedStatusSettlesAReleaseAndSurprisesEverythingElse() {
        let released = PayAdvantageParsing.money(
            dict: ["Status": "voided"],
            statusCode: 200,
            kind: .void
        )
        guard case .succeeded = released else {
            return XCTFail("a voided release was reported as \(released)")
        }

        let charged = PayAdvantageParsing.money(dict: ["Status": "voided"], statusCode: 200)
        guard case .undetermined = charged else {
            return XCTFail("a voided charge was reported as \(charged)")
        }
    }

    /// An accepted-but-unfinished reply is never a success on its own.
    ///
    /// This used to have one exception: a refund, which the service only ever
    /// confirms as *created*. With refunds gone the exception goes too, and
    /// “pending” means the same thing everywhere — nobody knows yet.
    func testAPendingReplyIsUnclearForEveryActionThereIsLeft() {
        for kind in [MoneyRequestKind.authorization, .capture, .void] {
            let result = PayAdvantageParsing.money(
                dict: ["Code": "A1", "Status": "pending"],
                statusCode: 201,
                kind: kind
            )
            guard case .undetermined = result else {
                return XCTFail("a pending \(kind) was reported as \(result)")
            }
        }
    }

    @MainActor
    func testTheFeeInclusiveAmountIsTheOneRecorded() {
        let result = PayAdvantageParsing.money(
            dict: [
                "Code": "A1",
                "Status": "approved",
                "AmountCaptured": 100,
                "AmountCapturedIncludingFees": 101.75,
                "Payment": ["Code": "P1", "Status": "pending"],
            ],
            statusCode: 201
        )

        guard case .succeeded(let receipt) = result else {
            return XCTFail("expected success, got \(result)")
        }
        XCTAssertEqual(receipt.amountIncludingFees, "101.75")

        let record = MoneyLedger.record(
            from: result,
            kind: .charge,
            cardID: "c1",
            amount: "100.00",
            externalID: "ref-1"
        )
        XCTAssertEqual(record.amount, "101.75", "the real figure is the fee-inclusive one")
    }

    func testARejectedMoneyRequestIsNeverADecline() {
        for status in [400, 404, 409, 422, 401, 403] {
            let result = PayAdvantageParsing.money(
                data: moneyData(["Messages": ["Already captured."]]),
                statusCode: status
            )
            guard case .notAttempted = result else {
                return XCTFail("HTTP \(status) was reported as \(result)")
            }
        }
    }
}

// MARK: - The status check path

final class StatusCheckRoutingTests: XCTestCase {
    private func makeService(transport: any PayAdvantageTransport) -> PayAdvantageService {
        PayAdvantageService(
            baseURLString: PayAdvantageStore.defaultBaseURL,
            credentials: PayAdvantageCredentials(
                alias: "Testing0",
                username: "u",
                password: "p"
            ),
            customerCode: PayAdvantageTestCards.customerCode,
            transport: transport
        )
    }

    func testAStatusCheckAsksByTheServicesOwnCodeWhenItHasOne() async throws {
        let transport = MoneyTransport { request in
            if request.url?.path.hasSuffix("/token") == true { return moneyAuth() }
            return (
                moneyData(["Status": "approved", "Code": "ABC123", "CustomerPaymentAccount": ["Code": "Y1"]]),
                moneyResponse(200)
            )
        }
        let service = makeService(transport: transport)

        let result = await service.checkStatus(externalID: "ppsr-vincheck-xyz", authorizationCode: "ABC123")

        guard case .tokenised = result else {
            return XCTFail("expected tokenised, got \(result)")
        }
        let lookups = await transport.paths(method: "GET")
        XCTAssertEqual(
            lookups,
            ["/v3/payment_authorizations/ABC123"],
            "the by-code endpoint takes the service's code, and one call settles it"
        )
    }

    func testTheExternalReferenceIsNeverPutInThePath() async throws {
        // The old fallback did exactly this, so it 404'd every single time.
        let transport = MoneyTransport { request in
            if request.url?.path.hasSuffix("/token") == true { return moneyAuth() }
            return (moneyData([:]), moneyResponse(200))
        }
        let service = makeService(transport: transport)

        _ = await service.checkStatus(externalID: "ppsr-vincheck-xyz", authorizationCode: nil)

        let lookups = await transport.paths(method: "GET")
        for path in lookups {
            XCTAssertFalse(
                path.hasSuffix("/payment_authorizations/ppsr-vincheck-xyz"),
                "the app's own reference is not a path identifier: \(path)"
            )
        }
        XCTAssertTrue(
            lookups.contains { $0.hasSuffix("/payment_authorizations") },
            "it should fall back to the documented search instead"
        )
    }

    func testAMissingCodeFallsBackToTheSearchAndSettlesFromIt() async throws {
        let transport = MoneyTransport { request in
            if request.url?.path.hasSuffix("/token") == true { return moneyAuth() }
            if request.url?.absoluteString.contains("externalId=") == true {
                return (
                    moneyData(["Records": [[
                        "Status": "approved",
                        "Code": "A1",
                        "CustomerPaymentAccount": ["Code": "Y2"],
                    ]]]),
                    moneyResponse(200)
                )
            }
            return (Data(), moneyResponse(404))
        }
        let service = makeService(transport: transport)

        let result = await service.checkStatus(externalID: "ref-1", authorizationCode: "GONE")

        guard case .tokenised(_, let account, _, _) = result else {
            return XCTFail("expected tokenised, got \(result)")
        }
        XCTAssertEqual(account, "Y2")
    }

    func testARateLimitedStatusCheckSaysNothingWasSent() async {
        let transport = MoneyTransport { request in
            request.url?.path.hasSuffix("/token") == true
                ? moneyAuth()
                : (moneyData(["message": "Request limit exceeded."]), moneyResponse(429))
        }
        let service = makeService(transport: transport)

        let result = await service.checkStatus(externalID: "ref-1", authorizationCode: nil)

        guard case .notAttempted = result else {
            return XCTFail("expected notAttempted, got \(result)")
        }
    }
}

// MARK: - Part 2: the money calls

final class MoneyRequestTests: XCTestCase {
    private func makeService(transport: any PayAdvantageTransport) -> PayAdvantageService {
        PayAdvantageService(
            baseURLString: PayAdvantageStore.defaultBaseURL,
            credentials: PayAdvantageCredentials(alias: "Testing0", username: "u", password: "p"),
            customerCode: PayAdvantageTestCards.customerCode,
            transport: transport
        )
    }

    private func authThen(_ payload: @escaping @Sendable () -> (Data, HTTPURLResponse)) -> MoneyTransport {
        MoneyTransport { request in
            request.url?.path.hasSuffix("/token") == true ? moneyAuth() : payload()
        }
    }

    func testAChargeGoesOutAgainstTheStoredCodeAndCaptures() async throws {
        let transport = authThen {
            (
                moneyData([
                    "Code": "AUTH1",
                    "ChargeStatus": "approved",
                    "AmountCaptured": 25.5,
                    "Payment": ["Code": "PAY1", "Status": "succeeded"],
                ]),
                moneyResponse(201)
            )
        }
        let service = makeService(transport: transport)

        let result = await service.charge(
            accountCode: "YBRU6A",
            amount: "25.50",
            externalID: "ref-1",
            description: "Card charge"
        )

        guard case .succeeded(let receipt) = result else {
            return XCTFail("expected success, got \(result)")
        }
        XCTAssertEqual(receipt.paymentCode, "PAY1")
        XCTAssertEqual(receipt.amountCaptured, "25.5")

        let bodyResponse = await transport.body(forPathSuffix: "/payment_authorizations")
        let body = try XCTUnwrap(bodyResponse)
        let account = try XCTUnwrap(body["customerPaymentAccount"] as? [String: Any])
        XCTAssertEqual(account["code"] as? String, "YBRU6A")
        XCTAssertEqual(body["performCapture"] as? Bool, true)
        XCTAssertEqual(body["onchargeFees"] as? Bool, false)
        XCTAssertEqual((body["amount"] as? NSNumber)?.stringValue, "25.5")
        XCTAssertNil(body["creditCard"], "a stored-card charge never re-sends the number")
        XCTAssertNil(body["cvn"], "the security code is never sent again, and never stored")
    }

    func testAHoldDoesNotCapture() async throws {
        let transport = authThen {
            (
                moneyData([
                    "Code": "AUTH2",
                    "Status": "approved",
                    "AmountAuthorized": 10,
                    "DateExpires": "2026-09-25T00:15:22.0000000+10:00",
                ]),
                moneyResponse(201)
            )
        }
        let service = makeService(transport: transport)

        let result = await service.hold(
            accountCode: "YBRU6A",
            amount: "10.00",
            externalID: "ref-2",
            description: "Card liveness hold"
        )

        guard case .succeeded(let receipt) = result else {
            return XCTFail("expected success, got \(result)")
        }
        XCTAssertEqual(receipt.authorizationCode, "AUTH2")
        XCTAssertNotNil(receipt.expiresAt, "seven fractional digits must still parse")

        let bodyResponse = await transport.body(forPathSuffix: "/payment_authorizations")
        let body = try XCTUnwrap(bodyResponse)
        XCTAssertEqual(body["performCapture"] as? Bool, false, "a hold must never take the money")
    }

    func testCaptureAndReleaseUseTheDocumentedVerbsAndPath() async throws {
        let captureTransport = authThen {
            (moneyData(["Code": "AUTH3", "Status": "captured", "AmountCaptured": 10]), moneyResponse(200))
        }
        let capturing = makeService(transport: captureTransport)
        _ = await capturing.capture(authorizationCode: "AUTH3", amount: "10.00")

        let captureMethods = await captureTransport.methods
        XCTAssertTrue(captureMethods.contains("PATCH"))
        let patchPaths = await captureTransport.paths(method: "PATCH")
        XCTAssertEqual(
            patchPaths,
            ["/v3/payment_authorizations/AUTH3"]
        )
        let captureBodyResponse = await captureTransport.body(forPathSuffix: "/payment_authorizations/AUTH3")
        let body = try XCTUnwrap(captureBodyResponse)
        XCTAssertEqual((body["amount"] as? NSNumber)?.stringValue, "10")

        let releaseTransport = authThen { (Data(), moneyResponse(200)) }
        let releasing = makeService(transport: releaseTransport)
        let released = await releasing.release(authorizationCode: "AUTH3")

        guard case .succeeded = released else {
            return XCTFail("an empty 200 is how a void succeeds, got \(released)")
        }
        let deletePaths = await releaseTransport.paths(method: "DELETE")
        XCTAssertEqual(
            deletePaths,
            ["/v3/payment_authorizations/AUTH3"]
        )
    }

    func testAChargeWithNoStoredCodeIsNeverSent() async {
        let transport = authThen { (Data(), moneyResponse(201)) }
        let service = makeService(transport: transport)

        let result = await service.charge(
            accountCode: "   ",
            amount: "25.00",
            externalID: "ref-1",
            description: "Card charge"
        )

        guard case .notAttempted = result else {
            return XCTFail("expected notAttempted, got \(result)")
        }
        let seenRequests = await transport.seen
        XCTAssertTrue(seenRequests.isEmpty, "nothing at all should have left the device")
    }

    func testAZeroAmountIsNeverChargeable() async {
        let transport = authThen { (Data(), moneyResponse(201)) }
        let service = makeService(transport: transport)

        for amount in ["0", "0.00", "", "free"] {
            let result = await service.charge(
                accountCode: "YBRU6A",
                amount: amount,
                externalID: "ref-1",
                description: "Card charge"
            )
            guard case .notAttempted = result else {
                return XCTFail("\(amount) produced \(result)")
            }
        }
        let seenRequests = await transport.seen
        XCTAssertTrue(seenRequests.isEmpty, "a bad figure never reaches the wire")
    }

    /// Checked before sending, so a mistyped figure costs nothing.
    func testAmountsOutsideTheAllowedRangeAreRefusedBeforeSending() async {
        let transport = authThen { (Data(), moneyResponse(201)) }
        let service = makeService(transport: transport)

        for amount in ["0.50", "100000.00", "1.234"] {
            let result = await service.charge(
                accountCode: "YBRU6A",
                amount: amount,
                externalID: "ref-1",
                description: "Card charge"
            )
            guard case .notAttempted = result else {
                return XCTFail("\(amount) produced \(result)")
            }
        }
        let seenRequests = await transport.seen
        XCTAssertTrue(seenRequests.isEmpty, "nothing out of range should have been sent")
    }

    /// An unreadable answer on a charge is unclear, never "nothing happened":
    /// at a zero amount that is harmless, but here the money may already be gone.
    func testAnUnreadableMoneyAnswerIsUnclearRatherThanNotSent() {
        let result = PayAdvantageParsing.money(
            data: moneyData(["Status": "undetermined", "FailReason": "Processing Error"]),
            statusCode: 201
        )

        guard case .undetermined = result else {
            return XCTFail("expected undetermined, got \(result)")
        }
    }

    func testARejectedMoneyRequestIsNotSentRatherThanADecline() {
        // A 422 is the request being wrong, not the bank saying no. Filing it
        // as a decline would mark a perfectly good card dead.
        let result = PayAdvantageParsing.money(
            data: moneyData(["message": "Amount exceeds the authorization."]),
            statusCode: 422
        )

        guard case .notAttempted = result else {
            return XCTFail("expected notAttempted, got \(result)")
        }
    }
}

// MARK: - The ledger

final class MoneyLedgerTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("money-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor
    private func makeLedger() -> MoneyLedger {
        MoneyLedger(directory: directory, makeReference: { "ref-fixed" })
    }

    @MainActor
    private func makeCard(payPrice: String = "25.00", accountCode: String? = "YBRU6A") -> TestCard {
        let card = TestCard(number: "4631770080000000", expiryMonth: "09", expiryYear: "30", cvv: "123")
        // A fixed identifier, so the leak test below cannot match a random UUID
        // that happens to contain the digits it is hunting for.
        card.overrideId("card-under-test")
        var billing = BillingAddress()
        billing.payPrice = payPrice
        card.billing = billing
        if let accountCode {
            card.tokenisation = TokenisationRecord.make(
                cardID: card.id,
                number: card.number,
                brand: "Visa",
                formattedExpiry: "09/30",
                externalID: "tok-1",
                outcome: .tokenised,
                accountCode: accountCode
            )
        }
        return card
    }

    @MainActor
    func testAChargeUsesTheCardsOwnPayPrice() async {
        let ledger = makeLedger()
        let card = makeCard(payPrice: "25.50")
        let service = ScriptedMoney([
            .succeeded(MoneyReceipt(authorizationCode: "A1", paymentCode: "P1", amountCaptured: "25.50"))
        ])

        let record = await ledger.charge(card, using: service)

        let calls = await service.calls
        XCTAssertEqual(calls, [ScriptedMoney.Call(kind: .charge, amount: "25.50", reference: "YBRU6A")])
        XCTAssertEqual(record?.outcome, .succeeded)
        XCTAssertEqual(record?.amount, "25.50")
        XCTAssertEqual(ledger.totalMoved, Decimal(string: "25.50"))
    }

    @MainActor
    func testACardWithNoPayPriceIsSkippedAndSaysSo() async {
        let ledger = makeLedger()
        let card = makeCard(payPrice: "")
        let service = ScriptedMoney([.succeeded(MoneyReceipt())])

        let record = await ledger.charge(card, using: service)

        let chargeCalls = await service.calls
        XCTAssertTrue(chargeCalls.isEmpty, "nothing may be charged at a guessed amount")
        XCTAssertEqual(record?.outcome, .failed)
        XCTAssertEqual(ledger.totalMoved, 0)
        XCTAssertTrue(record?.message?.contains("no pay price") == true)
    }

    @MainActor
    func testACardThatWasNeverStoredCannotBeCharged() async {
        let ledger = makeLedger()
        let card = makeCard(accountCode: nil)
        let service = ScriptedMoney([.succeeded(MoneyReceipt())])

        let record = await ledger.charge(card, using: service)

        let chargeCalls = await service.calls
        XCTAssertTrue(chargeCalls.isEmpty)
        XCTAssertEqual(record?.outcome, .failed)
    }

    @MainActor
    func testTheLivenessHoldIsPlacedAndLetGoAgain() async {
        let ledger = makeLedger()
        let card = makeCard()
        let service = ScriptedMoney([
            .succeeded(MoneyReceipt(authorizationCode: "A1", amountAuthorized: "1.00")),
            .succeeded(MoneyReceipt(authorizationCode: "A1")),
        ])

        _ = await ledger.holdAndRelease(card, using: service)

        let calls = await service.calls
        XCTAssertEqual(calls.map(\.kind), [.hold, .release], "placed, then let go")
        XCTAssertNil(ledger.openHold(for: card.id), "nothing is left sitting on the card")
        XCTAssertEqual(ledger.totalHeld, 0, "no money is held once it is released")
        XCTAssertEqual(ledger.totalMoved, 0, "a liveness check never moves money")
    }

    @MainActor
    func testAHoldWhoseReleaseFailsStaysOpenForTheUserToDealWith() async {
        let ledger = makeLedger()
        let card = makeCard()
        let service = ScriptedMoney([
            .succeeded(MoneyReceipt(authorizationCode: "A1", amountAuthorized: "1.00")),
            .undetermined(reason: "connection lost"),
        ])

        _ = await ledger.holdAndRelease(card, using: service)

        let open = ledger.openHold(for: card.id)
        XCTAssertNotNil(open, "the hold is left visible rather than quietly retried")
        XCTAssertEqual(open?.authorizationCode, "A1")
        XCTAssertEqual(ledger.totalHeld, Decimal(1))
    }

    @MainActor
    func testCapturingAHoldClosesItAndCountsAsMoneyMoved() async {
        let ledger = makeLedger()
        let card = makeCard()
        let placing = ScriptedMoney([
            .succeeded(MoneyReceipt(authorizationCode: "A1", amountAuthorized: "1.00")),
            .undetermined(reason: "left open on purpose"),
        ])
        _ = await ledger.holdAndRelease(card, using: placing)
        let hold = try! XCTUnwrap(ledger.openHold(for: card.id))

        let capturing = ScriptedMoney([
            .succeeded(MoneyReceipt(authorizationCode: "A1", paymentCode: "P1", amountCaptured: "1.00"))
        ])
        _ = await ledger.capture(hold, card: card, using: capturing)

        XCTAssertNil(ledger.openHold(for: card.id), "a captured hold is no longer open")
        XCTAssertEqual(ledger.totalHeld, 0)
        XCTAssertEqual(ledger.totalMoved, Decimal(1))
    }

    /// A charge that went through stays gone. There is nothing to press.
    @MainActor
    func testAChargeIsFinalOnceItGoesThrough() async {
        let ledger = makeLedger()
        let card = makeCard(payPrice: "40.00")

        let charging = ScriptedMoney([
            .succeeded(MoneyReceipt(authorizationCode: "A1", paymentCode: "P1", amountCaptured: "40.00"))
        ])
        let charge = await ledger.charge(card, using: charging)

        XCTAssertEqual(charge?.outcome, .succeeded)
        XCTAssertEqual(ledger.totalMoved, 40, "the charge is on the record for good")
        XCTAssertFalse(charge?.isSettled ?? true, "nothing has closed it, because nothing can")
        let chargingCalls = await charging.calls
        XCTAssertEqual(chargingCalls.count, 1, "one charge, one request")
    }

    @MainActor
    func testAnUnclearAnswerIsRecordedAndNeverResent() async {
        let ledger = makeLedger()
        let card = makeCard()
        let service = ScriptedMoney([.undetermined(reason: "the service did not answer")])

        let record = await ledger.charge(card, using: service)

        let chargeCalls = await service.calls
        XCTAssertEqual(chargeCalls.count, 1, "an unclear answer is never retried on the spot")
        XCTAssertEqual(record?.outcome, .undetermined)
        XCTAssertTrue(ledger.hasUnclearAction(for: card.id))
        XCTAssertEqual(ledger.totalMoved, 0, "unclear money is never counted as moved")
    }

    @MainActor
    func testADeclineIsRecordedWithItsReasonAndMovesNothing() async {
        let ledger = makeLedger()
        let card = makeCard()
        let service = ScriptedMoney([.declined(reason: "Insufficient Funds", failCode: "51")])

        let record = await ledger.charge(card, using: service)

        XCTAssertEqual(record?.outcome, .declined)
        XCTAssertTrue(record?.message?.contains("Insufficient Funds") == true)
        XCTAssertTrue(record?.message?.contains("51") == true)
        XCTAssertEqual(ledger.totalMoved, 0)
    }

    @MainActor
    func testTheServicesOwnFigureBeatsTheOneThatWasAskedFor() async {
        // A partial capture settles at a different number from the request.
        let ledger = makeLedger()
        let card = makeCard(payPrice: "40.00")
        let service = ScriptedMoney([
            .succeeded(MoneyReceipt(authorizationCode: "A1", paymentCode: "P1", amountCaptured: "35.00"))
        ])

        let record = await ledger.charge(card, using: service)

        XCTAssertEqual(record?.amount, "35.00")
        XCTAssertEqual(ledger.totalMoved, Decimal(35))
    }

    @MainActor
    func testRecordsSurviveARestart() async {
        let ledger = makeLedger()
        let card = makeCard()
        let service = ScriptedMoney([
            .succeeded(MoneyReceipt(authorizationCode: "A1", paymentCode: "P1", amountCaptured: "25.00"))
        ])
        _ = await ledger.charge(card, using: service)

        let reopened = MoneyLedger(directory: directory)

        XCTAssertEqual(reopened.records(for: card.id).count, 1)
        XCTAssertEqual(reopened.totalMoved, Decimal(25))
        XCTAssertEqual(reopened.records.first?.paymentCode, "P1")
    }

    @MainActor
    func testNoMoneyRecordEverCarriesACardNumberOrSecurityCode() async {
        let ledger = makeLedger()
        let card = makeCard()
        let service = ScriptedMoney([.declined(reason: "Declined", failCode: "51")])
        _ = await ledger.charge(card, using: service)

        for record in ledger.records {
            // Only the text fields, and not the record's own identifier: the
            // timestamp is a float and the id is a UUID, and either could carry
            // "123" by coincidence rather than by leaking anything.
            let text = record.storageDictionary()
                .filter { $0.key != "id" }
                .compactMap { $0.value as? String }
                .joined(separator: " ")
            XCTAssertFalse(text.contains("4631770080000000"), "a card number reached storage: \(text)")
            XCTAssertFalse(text.contains("123"), "a security code reached storage: \(text)")
        }
    }
}

// MARK: - Amounts

final class MoneyAmountTests: XCTestCase {
    func testAmountsNeverGoThroughFloatingPoint() {
        XCTAssertEqual(MoneyAmount.decimal("25.50"), Decimal(string: "25.50"))
        XCTAssertEqual(MoneyAmount.decimal("$1,299.99"), Decimal(string: "1299.99"))
        XCTAssertNil(MoneyAmount.decimal(""))
        XCTAssertNil(MoneyAmount.decimal("free"))
    }

    func testOnlyAPositiveAmountBecomesAJSONNumber() {
        XCTAssertEqual(MoneyAmount.jsonNumber("25.50")?.stringValue, "25.5")
        XCTAssertNil(MoneyAmount.jsonNumber("0"))
        XCTAssertNil(MoneyAmount.jsonNumber("0.00"))
        XCTAssertNil(MoneyAmount.jsonNumber(""))
    }

    func testDisplayAlwaysCarriesTwoDecimalsAndASign() {
        XCTAssertEqual(MoneyAmount.display("25.5"), "$25.50")
        XCTAssertEqual(MoneyAmount.display("1299"), "$1,299.00")
        XCTAssertEqual(MoneyAmount.display(""), "")
    }

    func testTheServiceAddressIsNamedPlainlyAndSandboxIsRecognised() {
        XCTAssertEqual(
            PayAdvantageStore.hostLabel("https://api.test.payadvantage.com.au/v3"),
            "api.test.payadvantage.com.au"
        )
        XCTAssertTrue(PayAdvantageStore.isSandbox(PayAdvantageStore.defaultBaseURL))
        XCTAssertFalse(PayAdvantageStore.isSandbox("https://api.payadvantage.com.au/v3"))
    }

    func testARecordSurvivesAStorageRoundTrip() {
        let record = MoneyActionRecord(
            cardID: "card-1",
            kind: .hold,
            outcome: .succeeded,
            amount: "1.00",
            externalID: "ref-1",
            authorizationCode: "A1",
            expiresAt: Date(timeIntervalSince1970: 1_800_000_000)
        )

        let restored = MoneyActionRecord(storage: record.storageDictionary())

        XCTAssertEqual(restored, record)
        XCTAssertEqual(restored?.isOpenHold, true)
    }
}
