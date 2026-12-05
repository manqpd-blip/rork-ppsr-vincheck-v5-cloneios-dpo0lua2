import XCTest
@testable import PPSRVINCheckV2

// MARK: - Doubles

/// A date source tests can move by hand, for token expiry.
private final class MutableDate: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Date

    init(_ date: Date) {
        stored = date
    }

    var current: Date {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            stored = newValue
        }
    }
}

/// A lock-guarded counter, for scripted responders.
private final class MutableInt: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int

    init(_ value: Int = 0) {
        self.value = value
    }

    var current: Int {
        get {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            value = newValue
        }
    }

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

/// An HTTP transport that answers from a script and records everything it saw.
private actor ScriptedTransport: PayAdvantageTransport {
    typealias Handler = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    struct Recorded: Sendable {
        let path: String
        let method: String
        let body: [String: Any]?
        let authorization: String?
    }

    private let handler: Handler
    private(set) var history: [Recorded] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var body: [String: Any]?
        if let data = request.httpBody {
            body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        history.append(Recorded(
            path: request.url?.path ?? "",
            method: request.httpMethod ?? "",
            body: body,
            authorization: request.value(forHTTPHeaderField: "Authorization")
        ))
        return try await handler(request)
    }

    func count(pathSuffix: String) -> Int {
        history.filter { $0.path.hasSuffix(pathSuffix) }.count
    }

    func firstBody(pathSuffix: String) -> [String: Any]? {
        history.first { $0.path.hasSuffix(pathSuffix) }?.body
    }

    func lastAuthorization(pathSuffix: String) -> String? {
        history.last { $0.path.hasSuffix(pathSuffix) }?.authorization
    }
}

/// A tokenisation service that answers from a script and records call order.
private actor ScriptedTokeniser: TokenisationServicing {
    typealias Responder = @Sendable (String) -> PayAdvantageTokeniseResult

    private let responder: Responder
    private(set) var tokeniseExternalIDs: [String] = []
    private(set) var statusChecks: [String] = []

    init(_ responder: @escaping Responder) {
        self.responder = responder
    }

    func tokenise(
        cardNumber: String,
        expiryMonth: Int,
        expiryYear: Int,
        cvn: String,
        externalID: String,
        cardholderName: String?
    ) async -> PayAdvantageTokeniseResult {
        tokeniseExternalIDs.append(externalID)
        return responder(externalID)
    }

    func checkStatus(externalID: String, authorizationCode: String?) async -> PayAdvantageTokeniseResult {
        statusChecks.append(externalID)
        return .undetermined(reason: "unused in this test", authorizationCode: nil)
    }
}

// MARK: - Shared fixtures

private func testHTTPResponse(_ status: Int) -> HTTPURLResponse {
    HTTPURLResponse(
        url: URL(string: "https://api.test.payadvantage.com.au/v3/anything")!,
        statusCode: status,
        httpVersion: nil,
        headerFields: ["Content-Type": "application/json"]
    )!
}

private func testPayload(_ dict: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: dict)
}

private func testAuthPayload(expiresIn: TimeInterval = 1800) -> (Data, HTTPURLResponse) {
    (testPayload(["token": "tok-1", "expires_in": expiresIn]), testHTTPResponse(200))
}

private func testTokenisedPayload(account: String = "YBRU6A") -> (Data, HTTPURLResponse) {
    (
        testPayload([
            "Code": "ZBRU6A",
            "CvnCheckResponse": "matched",
            "CustomerPaymentAccount": ["Code": account],
        ]),
        testHTTPResponse(200)
    )
}

// MARK: - The tests

@MainActor
final class PayAdvantageTests: XCTestCase {
    private func makeCard(
        _ number: String = "4200000000000000",
        month: String = "09",
        year: String = "26",
        cvv: String = "123"
    ) -> TestCard {
        TestCard(number: number, expiryMonth: month, expiryYear: year, cvv: cvv)
    }

    private func makeService(
        transport: any PayAdvantageTransport,
        now: @escaping @Sendable () -> Date = Date.init,
        customerCode: String = PayAdvantageTestCards.customerCode
    ) -> PayAdvantageService {
        PayAdvantageService(
            baseURLString: PayAdvantageStore.defaultBaseURL,
            credentials: PayAdvantageCredentials(
                alias: "Testing0",
                username: "test-user",
                password: "test-pass"
            ),
            customerCode: customerCode,
            transport: transport,
            now: now
        )
    }

    // MARK: Request shape

    func testTokeniseRequestCarriesZeroAmountNoCaptureNoFeesAndCustomer() async throws {
        let transport = ScriptedTransport { _ in testTokenisedPayload() }
        let service = makeService(transport: transport)

        let result = await service.tokenise(
            cardNumber: "4200000000000000",
            expiryMonth: 9,
            expiryYear: 2026,
            cvn: "123",
            externalID: "ref-1",
            cardholderName: nil
        )

        guard case .tokenised(_, let account, _, _) = result else {
            return XCTFail("expected tokenised, got \(result)")
        }
        XCTAssertEqual(account, "YBRU6A")

        let bodyResponse = await transport.firstBody(pathSuffix: "/payment_authorizations")
        let body = try XCTUnwrap(bodyResponse)
        XCTAssertEqual(body["amount"] as? Int, 0, "zero amount is the one rule nothing may break")
        XCTAssertEqual(body["performCapture"] as? Bool, false)
        XCTAssertEqual(body["onchargeFees"] as? Bool, false)
        XCTAssertEqual(body["externalID"] as? String, "ref-1")
        XCTAssertEqual(body["cvn"] as? String, "123")
        let customer = try XCTUnwrap(body["customer"] as? [String: Any])
        XCTAssertEqual(customer["code"] as? String, PayAdvantageTestCards.customerCode)
        let creditCard = try XCTUnwrap(body["creditCard"] as? [String: Any])
        XCTAssertEqual(creditCard["cardNumber"] as? String, "4200000000000000")
        XCTAssertEqual(creditCard["expiryMonth"] as? Int, 9)
        XCTAssertEqual(creditCard["expiryYear"] as? Int, 2026)
        XCTAssertNil(creditCard["cardholder"], "no cardholder without a billing name")
        let authorization = await transport.lastAuthorization(pathSuffix: "/payment_authorizations")
        XCTAssertEqual(authorization, "Bearer tok-1")
    }

    func testCardholderIncludedWhenNamePresent() async throws {
        let transport = ScriptedTransport { _ in testTokenisedPayload() }
        let service = makeService(transport: transport)

        _ = await service.tokenise(
            cardNumber: "4200000000000000",
            expiryMonth: 9,
            expiryYear: 2026,
            cvn: "123",
            externalID: "ref-1",
            cardholderName: "Michael Jordan"
        )

        let bodyResponse = await transport.firstBody(pathSuffix: "/payment_authorizations")
        let body = try XCTUnwrap(bodyResponse)
        let creditCard = try XCTUnwrap(body["creditCard"] as? [String: Any])
        let cardholder = try XCTUnwrap(creditCard["cardholder"] as? [String: Any])
        XCTAssertEqual(cardholder["firstName"] as? String, "Michael")
        XCTAssertEqual(cardholder["lastName"] as? String, "Jordan")
    }

    // MARK: Sign-in reuse

    func testSignInReusedUntilExpiry() async throws {
        let transport = ScriptedTransport { request in
            request.url?.path.hasSuffix("/token") == true
                ? testAuthPayload()
                : testTokenisedPayload()
        }
        let service = makeService(transport: transport)

        for ref in ["ref-1", "ref-2", "ref-3"] {
            _ = await service.tokenise(
                cardNumber: "4200000000000000",
                expiryMonth: 9,
                expiryYear: 2026,
                cvn: "123",
                externalID: ref,
                cardholderName: nil
            )
        }

        let authCalls = await transport.count(pathSuffix: "/token")
        XCTAssertEqual(authCalls, 1, "three cards, one sign-in")
    }

    func testSignInRenewedOnlyAfterExpiry() async throws {
        let clock = MutableDate(Date(timeIntervalSince1970: 1_800_000_000))
        let transport = ScriptedTransport { request in
            request.url?.path.hasSuffix("/token") == true
                ? testAuthPayload(expiresIn: 30)
                : testTokenisedPayload()
        }
        let service = makeService(transport: transport, now: { clock.current })

        for ref in ["ref-1", "ref-2"] {
            _ = await service.tokenise(
                cardNumber: "4200000000000000",
                expiryMonth: 9,
                expiryYear: 2026,
                cvn: "123",
                externalID: ref,
                cardholderName: nil
            )
        }
        // Inside the headroom window: still one sign-in.
        let tokenCount = await transport.count(pathSuffix: "/token")
        XCTAssertEqual(tokenCount, 1)

        // Past the one-minute headroom (expiresIn 30 -> 60s of validity).
        clock.current = clock.current.addingTimeInterval(61)
        _ = await service.tokenise(
            cardNumber: "4200000000000000",
            expiryMonth: 9,
            expiryYear: 2026,
            cvn: "123",
            externalID: "ref-3",
            cardholderName: nil
        )
        let tokenCountAfterExpiry = await transport.count(pathSuffix: "/token")
        XCTAssertEqual(tokenCountAfterExpiry, 2, "re-signed-in once the token expired")
    }

    func testUnauthorizedTriggersOneReauthenticationAndRetry() async throws {
        let tokeniseCalls = MutableInt()
        let transport = ScriptedTransport { request in
            if request.url?.path.hasSuffix("/token") == true {
                return testAuthPayload()
            }
            if tokeniseCalls.increment() == 1 {
                return (Data(), testHTTPResponse(401))
            }
            return testTokenisedPayload()
        }
        let service = makeService(transport: transport)

        let result = await service.tokenise(
            cardNumber: "4200000000000000",
            expiryMonth: 9,
            expiryYear: 2026,
            cvn: "123",
            externalID: "ref-1",
            cardholderName: nil
        )

        guard case .tokenised(_, let account, _, _) = result else {
            return XCTFail("expected tokenised after the retry, got \(result)")
        }
        XCTAssertEqual(account, "YBRU6A")
        XCTAssertEqual(tokeniseCalls.current, 2, "original plus exactly one retry")
        let tokenCount = await transport.count(pathSuffix: "/token")
        XCTAssertEqual(tokenCount, 2, "initial sign-in plus the re-authentication")
    }

    // MARK: Response classification

    func testDeclinedResponseMapsToDeclined() async {
        let transport = ScriptedTransport { request in
            request.url?.path.hasSuffix("/token") == true
                ? testAuthPayload()
                : (
                    testPayload([
                        "DateFailed": "2026-01-01T00:00:00Z",
                        "FailReason": "Declined",
                        "FailCode": "51",
                        "CvnCheckResponse": "not matched",
                    ]),
                    testHTTPResponse(200)
                )
        }
        let service = makeService(transport: transport)

        let result = await service.tokenise(
            cardNumber: "4200000000000000",
            expiryMonth: 9,
            expiryYear: 2026,
            cvn: "123",
            externalID: "ref-1",
            cardholderName: nil
        )

        XCTAssertEqual(
            result,
            .declined(reason: "Declined", failCode: "51", cvnResponse: "not matched")
        )
    }

    func testProcessingResponseMapsToUndetermined() async {
        let transport = ScriptedTransport { request in
            request.url?.path.hasSuffix("/token") == true
                ? testAuthPayload()
                : (testPayload(["IsProcessing": true]), testHTTPResponse(200))
        }
        let service = makeService(transport: transport)

        let result = await service.tokenise(
            cardNumber: "4200000000000000",
            expiryMonth: 9,
            expiryYear: 2026,
            cvn: "123",
            externalID: "ref-1",
            cardholderName: nil
        )

        guard case .undetermined = result else {
            return XCTFail("expected undetermined, got \(result)")
        }
    }

    func testServerErrorMapsToUndetermined() async {
        let transport = ScriptedTransport { request in
            request.url?.path.hasSuffix("/token") == true
                ? testAuthPayload()
                : (testPayload(["message": "Internal server error"]), testHTTPResponse(500))
        }
        let service = makeService(transport: transport)

        let result = await service.tokenise(
            cardNumber: "4200000000000000",
            expiryMonth: 9,
            expiryYear: 2026,
            cvn: "123",
            externalID: "ref-1",
            cardholderName: nil
        )

        guard case .undetermined = result else {
            return XCTFail("a 5xx may have been processed — it must read as undetermined, got \(result)")
        }
    }

    func testRejectionMapsToDeclined() async {
        let transport = ScriptedTransport { request in
            request.url?.path.hasSuffix("/token") == true
                ? testAuthPayload()
                : (testPayload(["message": "Card declined by bank"]), testHTTPResponse(422))
        }
        let service = makeService(transport: transport)

        let result = await service.tokenise(
            cardNumber: "4200000000000000",
            expiryMonth: 9,
            expiryYear: 2026,
            cvn: "123",
            externalID: "ref-1",
            cardholderName: nil
        )

        XCTAssertEqual(result, .declined(reason: "Card declined by bank", failCode: "422", cvnResponse: nil))
    }

    func testMissingLoginMeansNothingIsSent() async {
        let transport = ScriptedTransport { _ in testTokenisedPayload() }
        let service = PayAdvantageService(
            baseURLString: PayAdvantageStore.defaultBaseURL,
            credentials: PayAdvantageCredentials(alias: "", username: "", password: ""),
            customerCode: PayAdvantageTestCards.customerCode,
            transport: transport
        )

        let result = await service.tokenise(
            cardNumber: "4200000000000000",
            expiryMonth: 9,
            expiryYear: 2026,
            cvn: "123",
            externalID: "ref-1",
            cardholderName: nil
        )

        guard case .notAttempted = result else {
            return XCTFail("expected notAttempted, got \(result)")
        }
        let authorizationCount = await transport.count(pathSuffix: "/payment_authorizations")
        XCTAssertEqual(authorizationCount, 0)
    }

    // MARK: Status checks

    func testCheckStatusParsesListResponse() async {
        let transport = ScriptedTransport { request in
            if request.url?.path.hasSuffix("/token") == true {
                return testAuthPayload()
            }
            let single: [String: Any] = [
                "Code": "ZBRU6A",
                "CvnCheckResponse": "matched",
                "CustomerPaymentAccount": ["Code": "YBRU6A"],
            ]
            return (try! JSONSerialization.data(withJSONObject: [single]), testHTTPResponse(200))
        }
        let service = makeService(transport: transport)

        let result = await service.checkStatus(externalID: "ref-1", authorizationCode: nil)

        XCTAssertEqual(
            result,
            .tokenised(authorizationCode: "ZBRU6A", accountCode: "YBRU6A", cvnResponse: "matched", status: nil)
        )
    }

    func testCheckStatusNotFoundIsUndetermined() async {
        let transport = ScriptedTransport { request in
            request.url?.path.hasSuffix("/token") == true
                ? testAuthPayload()
                : (Data(), testHTTPResponse(404))
        }
        let service = makeService(transport: transport)

        let result = await service.checkStatus(externalID: "ref-1", authorizationCode: nil)

        guard case .undetermined = result else {
            return XCTFail("expected undetermined, got \(result)")
        }
    }

    // MARK: Runner sequencing

    func testRunnerProcessesStrictlyInOrder() async {
        let cards = (0..<5).map { index in
            makeCard(String(format: "42000000000000%02d", index))
        }
        let tokeniser = ScriptedTokeniser { _ in
            .tokenised(authorizationCode: "ZBRU6A", accountCode: "YBRU6A", cvnResponse: "matched", status: nil)
        }
        var records: [TokenisationRecord] = []
        let runner = TokenisationRunner()
        runner.recordSink = { records.append($0) }

        let tally = await runner.run(
            cards: cards,
            service: tokeniser,
            customerCode: PayAdvantageTestCards.customerCode,
            isPaused: { false },
            isStopped: { false }
        )

        let externalIDs = await tokeniser.tokeniseExternalIDs
        XCTAssertEqual(externalIDs.count, 5)
        XCTAssertEqual(Set(externalIDs).count, 5, "one unique reference per card")
        XCTAssertEqual(records.map(\.externalID), externalIDs, "records land in run order")
        for card in cards {
            // A tokenisation is a badge, never a result. The card was untested
            // before the run and is untested after it: only PPSR decides that.
            XCTAssertEqual(card.status, .untested)
            XCTAssertNotNil(card.tokenisation)
            XCTAssertTrue(card.isStoredWithPaymentService)
        }
        XCTAssertEqual(tally.stored, 5)
        XCTAssertEqual(tally.total, 5)
    }

    func testRunnerContinuesAfterFailures() async {
        let call = MutableInt()
        let tokeniser = ScriptedTokeniser { _ in
            switch call.increment() {
            case 1: .undetermined(reason: "connection lost mid-send", authorizationCode: nil)
            case 2: .declined(reason: "Declined", failCode: "51", cvnResponse: nil)
            default:
                .tokenised(authorizationCode: nil, accountCode: "YBRU6A", cvnResponse: nil, status: nil)
            }
        }
        let cards = [
            makeCard("4200000000000001"),
            makeCard("4200000000000002"),
            makeCard("4200000000000003"),
        ]
        let runner = TokenisationRunner()

        let tally = await runner.run(
            cards: cards,
            service: tokeniser,
            customerCode: PayAdvantageTestCards.customerCode,
            isPaused: { false },
            isStopped: { false }
        )

        XCTAssertEqual(tally.undetermined, 1)
        XCTAssertEqual(tally.declined, 1)
        XCTAssertEqual(tally.stored, 1)
        XCTAssertEqual(tally.total, 3, "every card processed despite the failures")
        // The run tallies all three outcomes and moves none of the cards. A
        // decline in particular must not mark a card dead — that was the whole
        // fault this rule exists to prevent.
        for card in cards {
            XCTAssertEqual(card.status, .untested, "a tokenise run decided a card's result")
        }
        XCTAssertEqual(cards[1].tokenisation?.outcome, .declined, "the decline is kept as a badge")
    }

    func testUndeterminedIsRecordedButNeverRetried() async {
        let tokeniser = ScriptedTokeniser { _ in .undetermined(reason: "ambiguous", authorizationCode: nil) }
        let card = makeCard()
        var records: [TokenisationRecord] = []
        let runner = TokenisationRunner()
        runner.recordSink = { records.append($0) }

        let tally = await runner.run(
            cards: [card],
            service: tokeniser,
            customerCode: PayAdvantageTestCards.customerCode,
            isPaused: { false },
            isStopped: { false }
        )

        let calls = await tokeniser.tokeniseExternalIDs
        XCTAssertEqual(calls.count, 1, "an undetermined result is never retried on the spot")
        XCTAssertEqual(tally.undetermined, 1)
        XCTAssertEqual(card.status, .untested)
        XCTAssertTrue(records.first?.isUndetermined == true)
    }

    func testUnreadableExpiryIsNotSent() async {
        let tokeniser = ScriptedTokeniser { _ in
            .tokenised(authorizationCode: nil, accountCode: "YBRU6A", cvnResponse: nil, status: nil)
        }
        let card = makeCard(month: "00")
        var records: [TokenisationRecord] = []
        let runner = TokenisationRunner()
        runner.recordSink = { records.append($0) }

        let tally = await runner.run(
            cards: [card],
            service: tokeniser,
            customerCode: PayAdvantageTestCards.customerCode,
            isPaused: { false },
            isStopped: { false }
        )

        let calls = await tokeniser.tokeniseExternalIDs
        XCTAssertEqual(calls.count, 0, "nothing is sent when the expiry cannot be read")
        XCTAssertEqual(tally.failed, 1)
        XCTAssertEqual(card.status, .untested)
        XCTAssertEqual(records.first?.outcome, .failed)
    }

    // MARK: Nothing is hidden

    /// The record keeps the whole number, grouped for reading.
    ///
    /// These three tests replace the masking suite outright. Kept as tests
    /// rather than deleted because what they guard is the *absence* of a mask,
    /// and an absence is exactly the kind of thing that creeps back.
    func testRecordCarriesTheWholeNumber() {
        let record = TokenisationRecord.make(
            cardID: "card-1",
            number: "4200000000000000",
            brand: "Visa",
            formattedExpiry: "09/26",
            externalID: "ppsr-vincheck-abc",
            outcome: .tokenised
        )

        XCTAssertEqual(record.number, "4200 0000 0000 0000")
        XCTAssertEqual(record.digits, "4200000000000000")
        XCTAssertFalse(record.number.contains("\u{2022}"))
    }

    func testRunnerLogsCarryTheWholeCard() async {
        let tokeniser = ScriptedTokeniser { _ in .declined(reason: "Declined", failCode: "51", cvnResponse: nil) }
        let card = makeCard("4200000000000000", cvv: "999")
        var logs: [String] = []
        let runner = TokenisationRunner()
        runner.onLog = { message, _ in logs.append(message) }

        _ = await runner.run(
            cards: [card],
            service: tokeniser,
            customerCode: PayAdvantageTestCards.customerCode,
            isPaused: { false },
            isStopped: { false }
        )

        XCTAssertFalse(logs.isEmpty)
        let joined = logs.joined(separator: "\n")
        XCTAssertTrue(
            joined.contains("4200 0000 0000 0000"),
            "the run log shows the whole card: \(joined)"
        )
        for line in logs {
            XCTAssertFalse(line.contains("\u{2022}"), "a mask character reached a log line: \(line)")
        }
    }

    // MARK: Record storage

    func testRecordStorageRoundTrip() {
        let record = TokenisationRecord.make(
            cardID: "card-1",
            number: "4200000000000000",
            brand: "Visa",
            formattedExpiry: "09/26",
            externalID: "ppsr-vincheck-abc",
            outcome: .tokenised,
            authorizationCode: "ZBRU6A",
            accountCode: "YBRU6A",
            cvnResponse: "matched",
            status: "authorized"
        )

        let restored = TokenisationRecord(storage: record.storageDictionary())

        XCTAssertEqual(restored, record)
        XCTAssertEqual(restored?.digits, "4200000000000000", "the whole number survives storage")
    }

    func testUpdatedRecordFoldsInACheck() {
        let record = TokenisationRecord.make(
            cardID: "card-1",
            number: "4200000000000000",
            brand: "Visa",
            formattedExpiry: "09/26",
            externalID: "ppsr-vincheck-abc",
            outcome: .undetermined,
            errorMessage: "connection lost"
        )

        let settled = record.updated(
            outcome: .tokenised,
            authorizationCode: "ZBRU6A",
            accountCode: "YBRU6A",
            cvnResponse: "matched",
            status: nil,
            errorMessage: nil
        )

        XCTAssertEqual(settled.id, record.id, "a check updates the same attempt, never replaces it")
        XCTAssertEqual(settled.externalID, record.externalID)
        XCTAssertEqual(settled.outcome, .tokenised)
        XCTAssertEqual(settled.accountCode, "YBRU6A")
        XCTAssertNil(settled.errorMessage)
        XCTAssertNotNil(settled.checkedAt)
    }

    // MARK: Search

    func testRecordCarriesTheNumberAndTheCode() {
        let record = TokenisationRecord.make(
            cardID: "card-1",
            number: "4200000000000000",
            brand: "Visa",
            formattedExpiry: "09/26",
            externalID: "ppsr-vincheck-abc",
            outcome: .tokenised,
            cvv: "999"
        )

        XCTAssertEqual(record.digits, "4200000000000000")
        XCTAssertEqual(record.cvv, "999")
    }

    /// Search now matches what is on screen, not fragments kept beside it.
    func testRecordSearchMatchesAnyPartOfTheNumberOrTheCode() {
        let record = TokenisationRecord.make(
            cardID: "card-1",
            number: "4200000000000000",
            brand: "Visa",
            formattedExpiry: "09/26",
            externalID: "ppsr-vincheck-abc",
            outcome: .tokenised,
            cvv: "999"
        )

        XCTAssertTrue(record.matches(searchTerm: "4200"), "the leading digits")
        XCTAssertTrue(record.matches(searchTerm: "2000"), "digits from the middle")
        XCTAssertTrue(record.matches(searchTerm: "000000"), "a long run from the tail")
        XCTAssertTrue(record.matches(searchTerm: "999"), "the security code")
        XCTAssertTrue(record.matches(searchTerm: "99"), "part of the security code")
        XCTAssertTrue(record.matches(searchTerm: "42 00"), "spaces between groups are ignored")
        XCTAssertTrue(record.matches(searchTerm: "4200000000000000"), "a pasted full number")
        XCTAssertFalse(record.matches(searchTerm: "111111"), "a fragment that appears nowhere")
        XCTAssertFalse(record.matches(searchTerm: "visa"), "letters never match")
    }

    func testTheNumberAndCodeSurviveStorageRoundTrip() {
        let record = TokenisationRecord.make(
            cardID: "card-1",
            number: "4200000000000000",
            brand: "Visa",
            formattedExpiry: "09/26",
            externalID: "ppsr-vincheck-abc",
            outcome: .tokenised,
            cvv: "999"
        )

        let restored = TokenisationRecord(storage: record.storageDictionary())

        XCTAssertEqual(restored?.number, "4200 0000 0000 0000")
        XCTAssertEqual(restored?.cvv, "999")
        XCTAssertEqual(restored, record)
    }

    /// Rows written while the mask still existed only ever stored a masked
    /// number, and the middle digits are not recoverable from what was kept.
    /// They must still load rather than being dropped on the floor.
    func testARowWrittenUnderTheOldMaskStillLoads() {
        let storage: [String: Any] = [
            "id": UUID().uuidString,
            "cardID": "card-1",
            "maskedNumber": "4200 \u{2022}\u{2022}\u{2022}\u{2022} \u{2022}\u{2022}\u{2022}\u{2022} 0000",
            "brand": "Visa",
            "formattedExpiry": "09/26",
            "externalID": "ppsr-vincheck-abc",
            "timestamp": Date().timeIntervalSince1970,
            "outcome": TokenisationOutcome.tokenised.rawValue,
        ]

        let legacy = TokenisationRecord(storage: storage)

        XCTAssertNotNil(legacy)
        XCTAssertEqual(legacy?.digits, "42000000", "only what the old row actually kept")
        XCTAssertTrue(legacy?.matches(searchTerm: "4200") == true)
    }

    func testRunnerRecordsAndLogsBothCarryTheCard() async {
        let tokeniser = ScriptedTokeniser { _ in
            .tokenised(authorizationCode: "ZBRU6A", accountCode: "YBRU6A", cvnResponse: "matched", status: nil)
        }
        let card = makeCard("4200000000000000", cvv: "999")
        var records: [TokenisationRecord] = []
        var logs: [String] = []
        let runner = TokenisationRunner()
        runner.recordSink = { records.append($0) }
        runner.onLog = { message, _ in logs.append(message) }

        _ = await runner.run(
            cards: [card],
            service: tokeniser,
            customerCode: PayAdvantageTestCards.customerCode,
            isPaused: { false },
            isStopped: { false }
        )

        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.cvv, "999")
        XCTAssertEqual(records.first?.digits, "4200000000000000")
        XCTAssertTrue(
            logs.contains { $0.contains("4200 0000 0000 0000") },
            "the run log names the card in full"
        )
    }
}
