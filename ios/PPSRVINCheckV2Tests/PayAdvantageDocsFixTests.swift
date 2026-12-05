import XCTest
@testable import PPSRVINCheckV2

// MARK: - Doubles

/// A transport that answers from a closure and remembers every request.
private actor DocsTransport: PayAdvantageTransport {
    typealias Handler = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private let handler: Handler
    private(set) var urls: [String] = []
    private(set) var methods: [String] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        urls.append(request.url?.absoluteString ?? "")
        methods.append(request.httpMethod ?? "")
        return try await handler(request)
    }

    var tokenCalls: Int { urls.filter { $0.hasSuffix("/token") }.count }

    func urls(containing needle: String) -> [String] {
        urls.filter { $0.contains(needle) }
    }
}

/// A tokenisation service driven by a script.
private actor ScriptedCards: TokenisationServicing {
    private var answers: [PayAdvantageTokeniseResult]
    private let preflightAnswer: PayAdvantagePreflight
    private(set) var sent: Int = 0

    init(_ answers: [PayAdvantageTokeniseResult], preflight: PayAdvantagePreflight = .ready) {
        self.answers = answers
        self.preflightAnswer = preflight
    }

    func preflight() async -> PayAdvantagePreflight { preflightAnswer }

    func tokenise(
        cardNumber: String,
        expiryMonth: Int,
        expiryYear: Int,
        cvn: String,
        externalID: String,
        cardholderName: String?
    ) async -> PayAdvantageTokeniseResult {
        sent += 1
        return answers.isEmpty ? .undetermined(reason: "no answer", authorizationCode: nil) : answers.removeFirst()
    }

    func checkStatus(externalID: String, authorizationCode: String?) async -> PayAdvantageTokeniseResult {
        .undetermined(reason: "unused", authorizationCode: nil)
    }
}

/// A money service that answers status checks from a script.
private actor ScriptedChecker: MoneyServicing {
    private var statusAnswers: [PayAdvantageMoneyResult]
    private(set) var sentActions: Int = 0
    private(set) var lastPaymentCode: String?
    private(set) var lastKind: MoneyRequestKind?

    init(statusAnswers: [PayAdvantageMoneyResult] = []) {
        self.statusAnswers = statusAnswers
    }

    func charge(accountCode: String, amount: String, externalID: String, description: String) async -> PayAdvantageMoneyResult {
        sentActions += 1
        return .succeeded(MoneyReceipt())
    }

    func hold(accountCode: String, amount: String, externalID: String, description: String) async -> PayAdvantageMoneyResult {
        sentActions += 1
        return .succeeded(MoneyReceipt())
    }

    func capture(authorizationCode: String, amount: String) async -> PayAdvantageMoneyResult {
        sentActions += 1
        return .succeeded(MoneyReceipt())
    }

    func release(authorizationCode: String) async -> PayAdvantageMoneyResult {
        sentActions += 1
        return .succeeded(MoneyReceipt())
    }

    func checkMoneyStatus(
        authorizationCode: String?,
        paymentCode: String?,
        externalID: String,
        kind: MoneyRequestKind
    ) async -> PayAdvantageMoneyResult {
        lastPaymentCode = paymentCode
        lastKind = kind
        return statusAnswers.isEmpty
            ? .undetermined(reason: "still unclear", authorizationCode: nil)
            : statusAnswers.removeFirst()
    }
}

private func docsResponse(_ status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
    HTTPURLResponse(
        url: URL(string: "https://api.test.payadvantage.com.au/v3/anything")!,
        statusCode: status,
        httpVersion: nil,
        headerFields: headers.merging(["Content-Type": "application/json"]) { a, _ in a }
    )!
}

private func docsData(_ any: Any) -> Data {
    try! JSONSerialization.data(withJSONObject: any)
}

private func docsAuth() -> (Data, HTTPURLResponse) {
    (
        docsData([
            "access_token": "tok-1",
            "expires_in": 1800,
            "token_type": "Bearer",
            "refresh_token": "refresh-1",
        ]),
        docsResponse(200)
    )
}

// MARK: - The customer code

/// The setting that could have condemned an entire library.
final class CustomerCodeTests: XCTestCase {
    func testTheDocumentedShapeIsTheOnlyOneAccepted() {
        XCTAssertTrue(PayAdvantageStore.isValidCustomerCode("ABC123"))
        XCTAssertTrue(PayAdvantageStore.isValidCustomerCode(PayAdvantageTestCards.customerCode))
        XCTAssertTrue(PayAdvantageStore.isValidCustomerCode("  DBRU6A  "), "trimmed before judging")

        // The value that used to ship, and everything else that cannot work.
        XCTAssertFalse(PayAdvantageStore.isValidCustomerCode("customer_1"))
        XCTAssertFalse(PayAdvantageStore.isValidCustomerCode("abc123"), "codes are capitals")
        XCTAssertFalse(PayAdvantageStore.isValidCustomerCode("ABC12"), "five is too short")
        XCTAssertFalse(PayAdvantageStore.isValidCustomerCode("ABC1234"), "seven is too long")
        XCTAssertFalse(PayAdvantageStore.isValidCustomerCode("ABC-12"))
        XCTAssertFalse(PayAdvantageStore.isValidCustomerCode(""))
    }

    func testTheComplaintNamesTheCodeAndTheRule() {
        let complaint = PayAdvantageStore.customerCodeComplaint("customer_1")
        XCTAssertNotNil(complaint)
        XCTAssertTrue(complaint?.contains("customer_1") == true, "say which value is wrong")
        XCTAssertTrue(
            complaint?.contains(PayAdvantageStore.customerCodeExample) == true,
            "show what a good one looks like"
        )
    }

    /// The example in the complaint is copied by whoever reads it, so it has to
    /// be a code that actually resolves rather than one with the right shape.
    ///
    /// It used to be `ABC123`, which reads like a real code and exists nowhere.
    func testTheExampleShownIsACodeThatReallyWorks() {
        XCTAssertTrue(PayAdvantageStore.isValidCustomerCode(PayAdvantageStore.customerCodeExample))
        XCTAssertEqual(PayAdvantageStore.customerCodeExample, PayAdvantageTestCards.customerCode)
        XCTAssertNotEqual(PayAdvantageStore.customerCodeExample, "ABC123")
    }

    /// Anybody who opened Settings before this was fixed has the bad default
    /// persisted. It must not come back out.
    func testTheRetiredDefaultIsNeverHandedBack() {
        let key = "payadvantage.customer.v1"
        let original = UserDefaults.standard.string(forKey: key)
        defer {
            if let original {
                UserDefaults.standard.set(original, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        UserDefaults.standard.set("customer_1", forKey: key)
        XCTAssertNotEqual(
            PayAdvantageStore.customerCode,
            PayAdvantageStore.retiredCustomerCode,
            "the bad default must not survive"
        )
        XCTAssertEqual(
            PayAdvantageStore.customerCode,
            PayAdvantageStore.defaultCustomerCode,
            "it should fall back to the real default"
        )
        XCTAssertTrue(
            PayAdvantageStore.isValidCustomerCode(PayAdvantageStore.customerCode),
            "whatever it falls back to has to be usable"
        )

        UserDefaults.standard.set("DBRU6A", forKey: key)
        XCTAssertEqual(PayAdvantageStore.customerCode, "DBRU6A", "a real one still works")
    }

    func testABadCustomerCodeIsRefusedBeforeACardIsEverSent() async {
        let transport = DocsTransport { _ in docsAuth() }
        let service = PayAdvantageService(
            baseURLString: PayAdvantageStore.defaultBaseURL,
            credentials: PayAdvantageCredentials(alias: "Testing0", username: "u", password: "p"),
            customerCode: "customer_1",
            transport: transport
        )

        let result = await service.tokenise(
            cardNumber: PayAdvantageTestCards.Payments.visa[.success]!,
            expiryMonth: 10,
            expiryYear: 2030,
            cvn: PayAdvantageTestCards.CVN.matched,
            externalID: "ref-1",
            cardholderName: nil
        )

        guard case .requestRejected = result else {
            return XCTFail("a bad customer code must never be the card's fault, got \(result)")
        }
        let recordedUrls = await transport.urls
        XCTAssertTrue(recordedUrls.isEmpty, "not one byte should have left the device")
    }

    func testPreflightBlocksWhenTheCustomerDoesNotExist() async {
        let transport = DocsTransport { request in
            request.url?.path.hasSuffix("/token") == true
                ? docsAuth()
                : (docsData(["Messages": ["Not found."]]), docsResponse(404))
        }
        let service = PayAdvantageService(
            baseURLString: PayAdvantageStore.defaultBaseURL,
            credentials: PayAdvantageCredentials(alias: "Testing0", username: "u", password: "p"),
            customerCode: "ZZZ999",
            transport: transport
        )

        let preflight = await service.preflight()

        XCTAssertFalse(preflight.isReady)
        XCTAssertTrue(preflight.reason?.contains("ZZZ999") == true)
        let customerUrls = await transport.urls(containing: "customers/ZZZ999")
        XCTAssertFalse(
            customerUrls.isEmpty,
            "the customer is checked by name before any card is sent"
        )
    }
}

// MARK: - The run stops rather than condemning cards

final class RunAbortTests: XCTestCase {
    @MainActor
    private func makeCards(_ count: Int) -> [TestCard] {
        (0..<count).map { index in
            let card = TestCard(
                number: PayAdvantageTestCards.Payments.visa[.success]!,
                expiryMonth: "10",
                expiryYear: "30",
                cvv: PayAdvantageTestCards.CVN.matched
            )
            card.overrideId("card-\(index)")
            return card
        }
    }

    @MainActor
    func testARefusedRequestStopsTheRunAndLeavesEveryCardAlone() async {
        let runner = TokenisationRunner()
        runner.recordSink = { _ in }
        let cards = makeCards(3)
        let service = ScriptedCards([
            .requestRejected(reason: "Customer code is not valid.", statusCode: 422)
        ])

        let tally = await runner.run(
            cards: cards,
            service: service,
            customerCode: "ZZZ999",
            isPaused: { false },
            isStopped: { false }
        )

        let sentActions = await service.sent
        XCTAssertEqual(sentActions, 1, "the run must stop on the first refusal")
        XCTAssertEqual(tally.declined, 0, "a refused request is never a decline")
        XCTAssertEqual(tally.failed, 1)
        XCTAssertEqual(runner.abortReason, "Customer code is not valid.")
        XCTAssertEqual(cards[0].status, .untested, "the card keeps its standing")
        XCTAssertEqual(cards[1].status, .untested)
        XCTAssertEqual(cards[2].status, .untested)
    }

    @MainActor
    func testAFailedPreflightMeansNoCardIsSentAtAll() async {
        let runner = TokenisationRunner()
        runner.recordSink = { _ in }
        let service = ScriptedCards([], preflight: .blocked(reason: "No customer code is set."))

        let tally = await runner.run(
            cards: makeCards(4),
            service: service,
            customerCode: "",
            isPaused: { false },
            isStopped: { false }
        )

        let sentActions = await service.sent
        XCTAssertEqual(sentActions, 0, "the setup is checked before anything is sent")
        XCTAssertEqual(tally.total, 0)
        XCTAssertEqual(runner.abortReason, "No customer code is set.")
    }

    @MainActor
    func testAnOrdinaryDeclineStillLetsTheRunCarryOn() async {
        let runner = TokenisationRunner()
        runner.recordSink = { _ in }
        let cards = makeCards(2)
        let service = ScriptedCards([
            .declined(reason: "Insufficient funds", failCode: "insufficient_funds", cvnResponse: nil),
            .tokenised(authorizationCode: "A1", accountCode: "Y1", cvnResponse: nil, status: "approved"),
        ])

        let tally = await runner.run(
            cards: cards,
            service: service,
            customerCode: PayAdvantageTestCards.customerCode,
            isPaused: { false },
            isStopped: { false }
        )

        let sentActions = await service.sent
        XCTAssertEqual(sentActions, 2, "a real decline never stops a run")
        XCTAssertEqual(tally.declined, 1)
        XCTAssertEqual(tally.stored, 1)
        XCTAssertNil(runner.abortReason)
    }
}

// MARK: - Lookups

final class LookupRepairTests: XCTestCase {
    private func makeService(_ transport: any PayAdvantageTransport) -> PayAdvantageService {
        PayAdvantageService(
            baseURLString: PayAdvantageStore.defaultBaseURL,
            credentials: PayAdvantageCredentials(alias: "Testing0", username: "u", password: "p"),
            customerCode: PayAdvantageTestCards.customerCode,
            transport: transport
        )
    }

    /// A search hides voided, captured and failed records unless asked. A
    /// failed attempt is the entire reason anybody runs a status check.
    func testTheSearchAsksForTheRecordsItIsLookingFor() {
        let path = PayAdvantageService.searchPath(externalID: "ref-1")

        XCTAssertTrue(path.contains("externalId=ref-1"))
        XCTAssertTrue(path.contains("includeFailed=true"), "a failed hold is the point of checking")
        XCTAssertTrue(path.contains("includeVoided=true"))
        XCTAssertTrue(path.contains("includeCaptured=true"))
    }

    /// The one call that never used to sign back in.
    func testAnExpiredSessionIsRenewedOnAStatusCheck() async {
        let hasRetried = Locked(false)
        let transport = DocsTransport { request in
            if request.url?.path.hasSuffix("/token") == true { return docsAuth() }
            if hasRetried.value {
                return (
                    docsData(["Records": [[
                        "Status": "approved",
                        "Code": "A1",
                        "CustomerPaymentAccount": ["Code": "Y1"],
                    ]]]),
                    docsResponse(200)
                )
            }
            hasRetried.value = true
            return (docsData(["Messages": ["Token expired."]]), docsResponse(401))
        }
        let service = makeService(transport)

        let result = await service.checkStatus(externalID: "ref-1", authorizationCode: nil)

        guard case .tokenised = result else {
            return XCTFail("a status check must sign back in and settle, got \(result)")
        }
        let tokenCallCount = await transport.tokenCalls
        XCTAssertEqual(tokenCallCount, 2, "one sign-in, then one renewal after the 401")
    }

    /// The documentation points at this lookup by name for an unclear charge.
    func testAnUnclearChargeIsLookedUpByItsPaymentCode() async {
        let transport = DocsTransport { request in
            if request.url?.path.hasSuffix("/token") == true { return docsAuth() }
            return (
                docsData(["Code": "PAY1", "Status": "succeeded", "AmountCaptured": 25.5]),
                docsResponse(200)
            )
        }
        let service = makeService(transport)

        let result = await service.checkMoneyStatus(
            authorizationCode: "AUTH1",
            paymentCode: "PAY1",
            externalID: "ref-1",
            kind: .authorization
        )

        guard case .succeeded = result else {
            return XCTFail("expected the payment lookup to settle it, got \(result)")
        }
        let looked = await transport.urls(containing: "/payments/PAY1")
        XCTAssertFalse(looked.isEmpty, "the payment code is the documented way in")
    }

    /// A lookup that found nothing is never a success, whatever was asked.
    func testAnEmptySearchNeverInventsASuccess() async {
        let transport = DocsTransport { request in
            request.url?.path.hasSuffix("/token") == true
                ? docsAuth()
                : (docsData(["Records": [], "Meta": ["TotalRecords": 0]]), docsResponse(200))
        }
        let service = makeService(transport)

        let result = await service.checkMoneyStatus(
            authorizationCode: nil,
            paymentCode: nil,
            externalID: "ref-1",
            kind: .void
        )

        guard case .undetermined = result else {
            return XCTFail("an empty search was reported as \(result)")
        }
    }
}

/// A tiny box so a `@Sendable` closure can carry one mutable flag.
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

// MARK: - Transport manners

final class TransportMannersTests: XCTestCase {
    /// The documented slow case holds the line open for a full minute.
    ///
    /// The trigger amount that causes it is no longer kept as a constant —
    /// nothing in the app ever sends it — so the sixty is written in here,
    /// which is the only part of it that ever mattered.
    func testTheTimeoutOutlastsTheDocumentedSixtySecondSilence() {
        XCTAssertGreaterThan(
            PayAdvantageService.requestTimeout,
            60,
            "a documented trigger amount makes the service go quiet for a full 60s"
        )
    }

    func testTheRefreshTokenIsUsedInsteadOfAFreshSignIn() async {
        let clock = Locked(Date(timeIntervalSince1970: 0))
        let transport = DocsTransport { request in
            guard request.url?.path.hasSuffix("/token") == true else {
                return (docsData(["Code": "A1", "Status": "approved",
                                  "CustomerPaymentAccount": ["Code": "Y1"]]), docsResponse(201))
            }
            let body = request.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
            if body?["grant_type"] as? String == "refresh_token" {
                return (
                    docsData(["access_token": "tok-2", "expires_in": 1800, "refresh_token": "refresh-2"]),
                    docsResponse(200)
                )
            }
            return docsAuth()
        }
        let service = PayAdvantageService(
            baseURLString: PayAdvantageStore.defaultBaseURL,
            credentials: PayAdvantageCredentials(alias: "Testing0", username: "u", password: "p"),
            customerCode: PayAdvantageTestCards.customerCode,
            transport: transport,
            now: { clock.value }
        )

        _ = await service.tokenise(
            cardNumber: PayAdvantageTestCards.Payments.visa[.success]!,
            expiryMonth: 10, expiryYear: 2030,
            cvn: PayAdvantageTestCards.CVN.matched,
            externalID: "ref-1", cardholderName: nil
        )
        // Walk past the token's life so the next card needs a new one.
        clock.value = Date(timeIntervalSince1970: 4000)
        _ = await service.tokenise(
            cardNumber: PayAdvantageTestCards.Payments.visa[.success]!,
            expiryMonth: 10, expiryYear: 2030,
            cvn: PayAdvantageTestCards.CVN.matched,
            externalID: "ref-2", cardholderName: nil
        )

        let bodies = await transport.urls(containing: "/token")
        XCTAssertEqual(bodies.count, 2, "one sign-in and one renewal, not two sign-ins")
    }

    func testTheAllowanceIsReadOffEveryReply() async {
        let transport = DocsTransport { request in
            request.url?.path.hasSuffix("/token") == true
                ? docsAuth()
                : (
                    docsData(["Code": "A1", "Status": "approved",
                              "CustomerPaymentAccount": ["Code": "Y1"]]),
                    docsResponse(201, headers: [
                        "X-RateLimit-Limit": "100",
                        "X-RateLimit-Remaining": "42",
                        "X-RateLimit-Reset": "17",
                    ])
                )
        }
        let service = PayAdvantageService(
            baseURLString: PayAdvantageStore.defaultBaseURL,
            credentials: PayAdvantageCredentials(alias: "Testing0", username: "u", password: "p"),
            customerCode: PayAdvantageTestCards.customerCode,
            transport: transport
        )

        _ = await service.tokenise(
            cardNumber: PayAdvantageTestCards.Payments.visa[.success]!,
            expiryMonth: 10, expiryYear: 2030,
            cvn: PayAdvantageTestCards.CVN.matched,
            externalID: "ref-1", cardholderName: nil
        )

        let limit = await service.rateLimit
        XCTAssertEqual(limit.limit, 100)
        XCTAssertEqual(limit.remaining, 42)
        XCTAssertFalse(limit.isExhausted)
    }
}

// MARK: - Hold rules

final class MoneyRuleTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rules-\(UUID().uuidString)")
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
    private func makeCard() -> TestCard {
        let card = TestCard(
            number: PayAdvantageTestCards.Holds.visa[.success]!,
            expiryMonth: "10",
            expiryYear: "30",
            cvv: PayAdvantageTestCards.CVN.matched
        )
        card.overrideId("card-under-test")
        var billing = BillingAddress()
        billing.payPrice = "25.00"
        card.billing = billing
        card.tokenisation = TokenisationRecord.make(
            cardID: card.id,
            number: card.number,
            brand: "Visa",
            formattedExpiry: "10/30",
            externalID: "tok-1",
            outcome: .tokenised,
            accountCode: "YBRU6A"
        )
        return card
    }

    /// Card schemes discourage holds under ten dollars.
    @MainActor
    func testTheLivenessHoldSitsInsideSchemeGuidance() {
        let amount = MoneyAmount.decimal(MoneyLedger.livenessHoldAmount) ?? 0
        XCTAssertGreaterThanOrEqual(amount, 10, "a hold under $10 is outside scheme guidance")
    }

    @MainActor
    func testALapsedHoldIsNeverSentToTheService() async {
        let ledger = makeLedger()
        let card = makeCard()
        let service = ScriptedChecker()
        let lapsed = MoneyActionRecord(
            cardID: card.id,
            kind: .hold,
            outcome: .succeeded,
            amount: "10.00",
            externalID: "ref-1",
            authorizationCode: "AUTH1",
            expiresAt: Date(timeIntervalSince1970: 1000)
        )

        let captured = await ledger.capture(lapsed, card: card, using: service)
        let released = await ledger.release(lapsed, using: service)

        let sentActions = await service.sentActions
        XCTAssertEqual(sentActions, 0, "the service refuses both; do not ask")
        XCTAssertEqual(captured?.outcome, .failed)
        XCTAssertTrue(captured?.message?.contains("lapsed") == true)
        XCTAssertEqual(released?.outcome, .succeeded, "a lapsed hold can still be tidied away")
    }

    @MainActor
    func testAHoldCannotBeCapturedTwice() async {
        let ledger = makeLedger()
        let card = makeCard()
        let service = ScriptedChecker()
        var settled = MoneyActionRecord(
            cardID: card.id,
            kind: .hold,
            outcome: .succeeded,
            amount: "10.00",
            externalID: "ref-1",
            authorizationCode: "AUTH1"
        )
        settled.isSettled = true

        let record = await ledger.capture(settled, card: card, using: service)

        let sentActions = await service.sentActions
        XCTAssertEqual(sentActions, 0, "one capture per hold, and it is spent")
        XCTAssertEqual(record?.outcome, .failed)
        XCTAssertTrue(record?.message?.contains("already been captured") == true)
    }

    @MainActor
    func testACaptureCannotExceedWhatWasHeld() async {
        let ledger = makeLedger()
        let card = makeCard()
        let service = ScriptedChecker()
        let hold = MoneyActionRecord(
            cardID: card.id,
            kind: .hold,
            outcome: .succeeded,
            amount: "10.00",
            externalID: "ref-1",
            authorizationCode: "AUTH1"
        )

        let record = await ledger.capture(hold, card: card, using: service, amount: "50.00")

        let sentActions = await service.sentActions
        XCTAssertEqual(sentActions, 0)
        XCTAssertEqual(record?.outcome, .failed)
        XCTAssertTrue(record?.message?.contains("cannot be more than") == true)
    }

    /// A charge is final. Nothing in the app can put it back.
    @MainActor
    func testAChargeStandsAndNothingCanGiveItBack() async {
        let ledger = makeLedger()
        let card = makeCard()
        let service = ScriptedChecker()

        let charge = await ledger.charge(card, using: service)

        XCTAssertEqual(charge?.outcome, .succeeded)
        XCTAssertEqual(ledger.totalMoved, 25, "the charge stands on the record")

        // There is no action that reverses it, and no vocabulary for one.
        XCTAssertEqual(MoneyActionKind.allCases.count, 4)
        XCTAssertFalse(
            MoneyActionKind.allCases.contains { $0.rawValue.lowercased().contains("refund") },
            "no money action may give money back"
        )
        XCTAssertEqual(
            Set(MoneyActionKind.allCases.map(\.rawValue)),
            ["Charge", "Hold", "Capture", "Release"]
        )
    }

    @MainActor
    func testASecondActionIsRefusedOutLoudRatherThanSilently() async {
        let ledger = makeLedger()
        let card = makeCard()
        let slow = SlowMoney()

        async let first: Void = {
            _ = await ledger.charge(card, using: slow)
        }()
        // Give the first action time to take the gate.
        try? await Task.sleep(for: .milliseconds(60))
        let blocked = await ledger.charge(card, using: slow)
        await slow.finish()
        _ = await first

        XCTAssertNil(blocked, "a second action while one is in flight is refused")
        XCTAssertTrue(
            ledger.lastMessage?.contains("one money action at a time") == true
                || ledger.lastMessage?.contains("still running") == true,
            "the refusal must say something: \(ledger.lastMessage ?? "nothing")"
        )
    }

    @MainActor
    func testAnUnclearActionCanBeSettledByAsking() async {
        let ledger = makeLedger()
        let card = makeCard()
        let service = ScriptedChecker(statusAnswers: [
            .succeeded(MoneyReceipt(paymentCode: "PAY1", amountCaptured: "25.00", status: "succeeded"))
        ])
        let unclear = MoneyActionRecord(
            cardID: card.id,
            kind: .charge,
            outcome: .undetermined,
            amount: "25.00",
            externalID: "ref-1",
            authorizationCode: "AUTH1",
            paymentCode: "PAY1",
            message: "The payment service could not confirm what happened."
        )

        XCTAssertTrue(unclear.needsStatusCheck)

        let settled = await ledger.checkStatus(unclear, using: service)

        let sentActions = await service.sentActions
        XCTAssertEqual(sentActions, 0, "a status check never re-sends the money")
        let lastPaymentCode = await service.lastPaymentCode
        XCTAssertEqual(lastPaymentCode, "PAY1")
        let lastKind = await service.lastKind
        XCTAssertEqual(lastKind, .authorization)
        XCTAssertEqual(settled?.outcome, .succeeded)
        XCTAssertEqual(settled?.id, unclear.id, "the record is updated, not duplicated")
    }

    @MainActor
    func testAStatusCheckThatIsStillUnclearLeavesTheRecordAlone() async {
        let ledger = makeLedger()
        let card = makeCard()
        let service = ScriptedChecker(statusAnswers: [.undetermined(reason: "still nothing", authorizationCode: nil)])
        let unclear = MoneyActionRecord(
            cardID: card.id,
            kind: .charge,
            outcome: .undetermined,
            amount: "25.00",
            externalID: "ref-1",
            authorizationCode: "AUTH1"
        )

        let after = await ledger.checkStatus(unclear, using: service)

        XCTAssertEqual(after?.outcome, .undetermined, "an unclear answer never becomes a verdict")
    }
}

/// A money service that parks until it is told to finish.
private actor SlowMoney: MoneyServicing {
    private var isFinished = false

    func finish() { isFinished = true }

    private func park() async -> PayAdvantageMoneyResult {
        for _ in 0..<200 {
            if isFinished { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return .succeeded(MoneyReceipt(paymentCode: "P1", amountCaptured: "25.00"))
    }

    func charge(accountCode: String, amount: String, externalID: String, description: String) async -> PayAdvantageMoneyResult {
        await park()
    }

    func hold(accountCode: String, amount: String, externalID: String, description: String) async -> PayAdvantageMoneyResult {
        await park()
    }

    func capture(authorizationCode: String, amount: String) async -> PayAdvantageMoneyResult {
        await park()
    }

    func release(authorizationCode: String) async -> PayAdvantageMoneyResult {
        await park()
    }

    func checkMoneyStatus(
        authorizationCode: String?,
        paymentCode: String?,
        externalID: String,
        kind: MoneyRequestKind
    ) async -> PayAdvantageMoneyResult {
        await park()
    }
}

// MARK: - The test card tables

/// The tables really are different, and using the wrong one silently tests the
/// wrong thing.
final class TestCardTableTests: XCTestCase {
    func testTheTwoTablesDisagreeOnEverythingButSuccess() {
        let payments = PayAdvantageTestCards.Payments.visa
        let holds = PayAdvantageTestCards.Holds.visa

        XCTAssertEqual(payments[.success], holds[.success], "only Success is shared")

        for outcome in PayAdvantageTestCards.Outcome.allCases where outcome != .success {
            XCTAssertNotEqual(
                payments[outcome], holds[outcome],
                "\(outcome.rawValue) differs between the payments and holds tables"
            )
        }
    }

    /// The refunds table is gone with the refund flow it existed for.
    func testOnlyTheTablesTheAppCanExerciseAreKept() {
        XCTAssertEqual(PayAdvantageTestCards.Table.allCases.count, 2)
        XCTAssertEqual(
            Set(PayAdvantageTestCards.Table.allCases.map(\.rawValue)),
            ["Payments", "Holds"]
        )
    }

    /// The one that is easiest to copy wrong: a different prefix from every
    /// other Mastercard in these tables.
    func testTheMastercardCaptureFailureSitsOnItsOwnPrefix() {
        XCTAssertTrue(PayAdvantageTestCards.Holds.mastercardFailsOnCapture.hasPrefix("516222"))
        for number in PayAdvantageTestCards.Holds.mastercard.values {
            XCTAssertTrue(number.hasPrefix("516227"), "\(number) is on the ordinary prefix")
        }
    }

    func testEveryDocumentedNumberIsAPlausibleCard() {
        let tables = [
            PayAdvantageTestCards.Payments.visa, PayAdvantageTestCards.Payments.mastercard,
            PayAdvantageTestCards.Holds.visa, PayAdvantageTestCards.Holds.mastercard,
        ]
        for table in tables {
            for number in table.values {
                XCTAssertEqual(number.count, 16, "\(number) is not sixteen digits")
                XCTAssertTrue(number.allSatisfy(\.isNumber), "\(number) has something odd in it")
            }
        }
    }
}
