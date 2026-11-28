import Foundation

/// A transport that answers from a script and remembers everything it was
/// asked to send.
///
/// Lets the suite prove what leaves the device — the amount, the capture flag,
/// the customer code, the length of a reference — without a single byte
/// reaching Pay Advantage. These are the checks that would otherwise only be
/// provable by sending real cards to a real gateway and reading the bill.
actor ScriptedTransport: PayAdvantageTransport {
    /// One canned answer.
    struct Reply: Sendable {
        let status: Int
        let body: Data
        let headers: [String: String]

        init(status: Int = 200, body: Data = Data(), headers: [String: String] = [:]) {
            self.status = status
            self.body = body
            self.headers = headers
        }

        static func json(_ object: [String: Any], status: Int = 200) -> Reply {
            Reply(
                status: status,
                body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            )
        }
    }

    /// One request as it actually went out.
    struct SentRequest: Sendable {
        let method: String
        let url: String
        let bodyData: Data?
        let headers: [String: String]
        let timeout: TimeInterval

        /// The body as a dictionary, or empty when there was none.
        var body: [String: Any] {
            guard let bodyData else { return [:] }
            let object = try? JSONSerialization.jsonObject(with: bodyData)
            return object as? [String: Any] ?? [:]
        }

        /// A nested object from the body.
        func child(_ name: String) -> [String: Any] {
            body[name] as? [String: Any] ?? [:]
        }
    }

    private struct Rule {
        let match: String
        var replies: [Reply]
    }

    private var rules: [Rule]
    private let fallback: Reply
    private(set) var sent: [SentRequest] = []

    /// - Parameters:
    ///   - script: Replies keyed by a fragment of the URL. When a rule carries
    ///     several replies they are used in order, and the last one repeats —
    ///     which is how a "fails once, then works" sequence is written.
    init(script: [(String, [Reply])] = [], fallback: Reply = Reply()) {
        self.rules = script.map { Rule(match: $0.0, replies: $0.1) }
        self.fallback = fallback
    }

    /// The standard sign-in reply, so a script only has to describe the call it
    /// is actually about.
    static var signIn: (String, [Reply]) {
        ("token", [.json(["access_token": "test-token", "expires_in": 3600, "refresh_token": "test-refresh"])])
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url?.absoluteString ?? ""
        sent.append(
            SentRequest(
                method: request.httpMethod ?? "GET",
                url: url,
                bodyData: request.httpBody,
                headers: request.allHTTPHeaderFields ?? [:],
                timeout: request.timeoutInterval
            )
        )

        let reply = nextReply(for: url)
        guard let http = HTTPURLResponse(
            url: request.url ?? URL(fileURLWithPath: "/"),
            statusCode: reply.status,
            httpVersion: nil,
            headerFields: reply.headers
        ) else {
            throw PayAdvantageAPIError.unreadableResponse
        }
        return (reply.body, http)
    }

    private func nextReply(for url: String) -> Reply {
        for index in rules.indices where url.contains(rules[index].match) {
            let reply = rules[index].replies.first ?? fallback
            if rules[index].replies.count > 1 {
                rules[index].replies.removeFirst()
            }
            return reply
        }
        return fallback
    }

    /// Everything sent that was not the sign-in.
    func businessRequests() -> [SentRequest] {
        sent.filter { !$0.url.contains("token") }
    }
}

/// Proves what the app puts on the wire, without a network.
enum PayAdvantageRequestChecks {
    static func all() -> [LiveCheck] {
        [
            signInShape,
            tokeniseBodyShape,
            referenceIsCapped,
            chargeAndHoldShape,
            captureAndReleaseShape,
            retriesOnceAfterExpiredSession,
            statusCheckAsksInOrder,
            moneyStatusPrefersPaymentCode,
            preflightChecksTheCustomer,
            nothingSecretInAnyURL,
        ]
    }

    // MARK: - Sign-in

    private static let signInShape = LiveCheck(
        check: PayAdvantageCheck(
            id: "requests.sign-in",
            title: "Signing in sends the documented fields and waits long enough",
            matters: "The documented slow path holds a connection open for a full minute. Giving "
                + "up at thirty seconds abandons requests the service is still answering and files "
                + "them as unclear — manufacturing the exact doubt the design tries to avoid.",
            group: .requests
        )
    ) { _ in
        var proof = CheckProof()
        let transport = ScriptedTransport(script: [ScriptedTransport.signIn])
        let service = makeService(transport: transport)
        _ = await service.checkStatus(externalID: "ref", authorizationCode: nil)

        let sent = await transport.sent
        guard let login = sent.first(where: { $0.url.contains("token") }) else {
            proof.expect(false, "Nothing was sent to sign in.")
            return proof
        }
        proof.expect(login.method == "POST", "Signing in should be a POST.")
        proof.expect(login.body["username"] as? String != nil, "The username should be sent.")
        proof.expect(login.body["password"] as? String != nil, "The password should be sent.")
        proof.expect(
            login.headers["Authorization"] == nil,
            "The sign-in itself must not carry a bearer token."
        )
        proof.expect(
            login.timeout >= 60,
            "The wait should cover the documented sixty-second silence: got \(Int(login.timeout))s."
        )
        proof.expect(
            PayAdvantageService.requestTimeout >= 60,
            "The configured timeout should be at least sixty seconds."
        )
        proof.note("Timeout \(Int(PayAdvantageService.requestTimeout))s per request.")
        return proof
    }

    // MARK: - Tokenisation

    private static let tokeniseBodyShape = LiveCheck(
        check: PayAdvantageCheck(
            id: "requests.tokenise-body",
            title: "Storing a card charges nothing",
            matters: "The three rules the whole mode rests on: a zero amount, no capture, and no "
                + "fee pass-on. If any one of them is wrong, a run that is supposed to store cards "
                + "starts taking money instead.",
            group: .requests
        )
    ) { _ in
        var proof = CheckProof()
        let transport = ScriptedTransport(script: [
            ScriptedTransport.signIn,
            ("payment_authorizations", [.json([
                "Status": "approved",
                "Code": "auth_1",
                "CustomerPaymentAccount": ["Code": "acct_1"],
            ], status: 201)]),
        ])
        let service = makeService(transport: transport)
        let expiry = PayAdvantageTestCards.futureExpiry()
        _ = await service.tokenise(
            cardNumber: PayAdvantageTestCards.Holds.visa[.success] ?? "",
            expiryMonth: expiry.month,
            expiryYear: expiry.year,
            cvn: PayAdvantageTestCards.CVN.matched,
            externalID: "ref-tokenise",
            cardholderName: "Jane Smith"
        )

        let sent = await transport.businessRequests()
        guard let request = sent.first else {
            proof.expect(false, "Nothing was sent to store the card.")
            return proof
        }
        proof.expect(request.method == "POST", "Storing a card should be a POST.")
        proof.expect(
            request.url.hasSuffix("payment_authorizations"),
            "It should go to the authorisations endpoint: got \(request.url)."
        )

        let amount = request.body["amount"] as? NSNumber
        proof.expect(amount?.doubleValue == 0, "The amount must be zero: got \(amount?.stringValue ?? "nothing").")
        proof.expect(
            request.body["performCapture"] as? Bool == false,
            "Capture must be off."
        )
        proof.expect(
            request.body["onchargeFees"] as? Bool == false,
            "Fee pass-on must be off."
        )
        proof.expect(
            request.child("customer")["code"] as? String == PayAdvantageTestCards.customerCode,
            "The customer code should be sent."
        )
        proof.expect(request.body["cvn"] as? String != nil, "The security code should be sent.")

        let card = request.child("creditCard")
        proof.expect(card["cardNumber"] as? String != nil, "The card number should be in the body.")
        proof.expect(card["expiryMonth"] as? NSNumber != nil, "The expiry month should be sent.")
        let holder = card["cardholder"] as? [String: Any] ?? [:]
        proof.expect(
            holder["firstName"] as? String == "Jane" && holder["lastName"] as? String == "Smith",
            "The cardholder name should be split into first and last."
        )
        return proof
    }

    private static let referenceIsCapped = LiveCheck(
        check: PayAdvantageCheck(
            id: "requests.reference-cap",
            title: "A long reference is trimmed rather than refused",
            matters: "Every free-text field on this service stops at fifty characters. Being "
                + "refused for the length of a reference is a miserable way to lose a card.",
            group: .requests
        )
    ) { _ in
        var proof = CheckProof()
        let transport = ScriptedTransport(script: [
            ScriptedTransport.signIn,
            ("payment_authorizations", [.json(["Status": "approved"], status: 201)]),
        ])
        let service = makeService(transport: transport)
        let long = String(repeating: "R", count: 200)
        let expiry = PayAdvantageTestCards.futureExpiry()
        _ = await service.tokenise(
            cardNumber: PayAdvantageTestCards.Holds.visa[.success] ?? "",
            expiryMonth: expiry.month,
            expiryYear: expiry.year,
            cvn: PayAdvantageTestCards.CVN.matched,
            externalID: long,
            cardholderName: nil
        )
        let sent = await transport.businessRequests()
        let reference = sent.first?.body["externalID"] as? String ?? ""
        proof.expect(
            reference.count == 50,
            "The reference should be capped at fifty characters: got \(reference.count)."
        )
        return proof
    }

    // MARK: - Money

    private static let chargeAndHoldShape = LiveCheck(
        check: PayAdvantageCheck(
            id: "requests.charge-hold",
            title: "A charge captures and a hold does not",
            matters: "The single flag that separates taking somebody's money from merely reserving "
                + "it. Wrong either way and the app does the opposite of what the button said.",
            group: .requests
        )
    ) { _ in
        var proof = CheckProof()
        let transport = ScriptedTransport(script: [
            ScriptedTransport.signIn,
            ("payment_authorizations", [.json(["Status": "approved", "Code": "auth_2"])]),
        ])
        let service = makeService(transport: transport)

        _ = await service.charge(
            accountCode: "acct_1",
            amount: "10.00",
            externalID: "ref-charge",
            description: "Charge"
        )
        _ = await service.hold(
            accountCode: "acct_1",
            amount: "10.00",
            externalID: "ref-hold",
            description: "Hold"
        )

        let sent = await transport.businessRequests()
        guard sent.count >= 2 else {
            proof.expect(false, "Both the charge and the hold should have been sent.")
            return proof
        }
        proof.expect(
            sent[0].body["performCapture"] as? Bool == true,
            "A charge should capture immediately."
        )
        proof.expect(
            sent[1].body["performCapture"] as? Bool == false,
            "A hold must not capture."
        )
        for request in sent {
            proof.expect(
                request.child("customerPaymentAccount")["code"] as? String == "acct_1",
                "Money should go against the stored card, never a card number."
            )
            proof.expect(
                request.body["cardNumber"] == nil && request.child("creditCard").isEmpty,
                "No card number should be anywhere in a money request."
            )
            proof.expect(
                request.body["onchargeFees"] as? Bool == false,
                "Fee pass-on should stay off."
            )
            let amount = request.body["amount"] as? NSNumber
            proof.expect(
                amount?.stringValue == "10" || amount?.doubleValue == 10,
                "The amount should survive exactly: got \(amount?.stringValue ?? "nothing")."
            )
        }
        return proof
    }

    private static let captureAndReleaseShape = LiveCheck(
        check: PayAdvantageCheck(
            id: "requests.capture-release",
            title: "Capture and release use the right calls",
            matters: "Capturing is an update to the hold; releasing is a deletion of it. Sending "
                + "the wrong one leaves money reserved on somebody's card.",
            group: .requests
        )
    ) { _ in
        var proof = CheckProof()
        let transport = ScriptedTransport(script: [
            ScriptedTransport.signIn,
            ("payment_authorizations", [.json(["Status": "captured"])]),
        ])
        let service = makeService(transport: transport)

        _ = await service.capture(authorizationCode: "auth_9", amount: "10.00")
        _ = await service.release(authorizationCode: "auth_9")

        let sent = await transport.businessRequests()
        guard sent.count >= 2 else {
            proof.expect(false, "Both the capture and the release should have been sent.")
            return proof
        }
        proof.expect(sent[0].method == "PATCH", "A capture should update the hold.")
        proof.expect(
            sent[0].url.hasSuffix("payment_authorizations/auth_9"),
            "A capture should name the hold: got \(sent[0].url)."
        )
        proof.expect(
            sent[0].body["amount"] != nil,
            "A capture should say how much to take."
        )
        proof.expect(sent[1].method == "DELETE", "A release should delete the hold.")
        proof.expect(
            sent[1].url.hasSuffix("payment_authorizations/auth_9"),
            "A release should name the hold: got \(sent[1].url)."
        )

        // An amount that cannot work never reaches the wire at all.
        let before = await transport.sent.count
        let refused = await service.capture(authorizationCode: "auth_9", amount: "0")
        let after = await transport.sent.count
        proof.expect(after == before, "A zero capture should never be sent.")
        if case .notAttempted = refused {} else {
            proof.expect(false, "A zero capture should be refused before sending.")
        }
        return proof
    }

    // MARK: - Recovery

    private static let retriesOnceAfterExpiredSession = LiveCheck(
        check: PayAdvantageCheck(
            id: "requests.expired-session",
            title: "An expired session is retried exactly once, under the same reference",
            matters: "A refusal at the door proves the card was never processed, so one retry is "
                + "safe. The same reference has to ride both, or the retry becomes a second "
                + "attempt nobody can reconcile.",
            group: .requests
        )
    ) { _ in
        var proof = CheckProof()
        let transport = ScriptedTransport(script: [
            ScriptedTransport.signIn,
            ("payment_authorizations", [
                .json(["Messages": ["The session has expired."]], status: 401),
                .json([
                    "Status": "approved",
                    "Code": "auth_3",
                    "CustomerPaymentAccount": ["Code": "acct_3"],
                ], status: 201),
            ]),
        ])
        let service = makeService(transport: transport)
        let expiry = PayAdvantageTestCards.futureExpiry()
        let result = await service.tokenise(
            cardNumber: PayAdvantageTestCards.Holds.visa[.success] ?? "",
            expiryMonth: expiry.month,
            expiryYear: expiry.year,
            cvn: PayAdvantageTestCards.CVN.matched,
            externalID: "ref-retry",
            cardholderName: nil
        )

        if case .tokenised = result {} else {
            proof.expect(false, "The retry should have stored the card, got \(PayAdvantageReadingChecks.name(result)).")
        }
        let attempts = await transport.businessRequests()
        proof.expect(
            attempts.count == 2,
            "There should be exactly one retry, not \(attempts.count) attempts."
        )
        let references = attempts.compactMap { $0.body["externalID"] as? String }
        proof.expect(
            Set(references).count == 1,
            "Both attempts should carry the same reference."
        )
        return proof
    }

    private static let statusCheckAsksInOrder = LiveCheck(
        check: PayAdvantageCheck(
            id: "requests.status-order",
            title: "A status check asks by code first, then searches",
            matters: "The by-code endpoint only accepts the service's own code. It used to be "
                + "handed the app's reference instead, so the lookup answered “not found” every "
                + "single time and settled nothing.",
            group: .requests
        )
    ) { _ in
        var proof = CheckProof()
        let transport = ScriptedTransport(script: [
            ScriptedTransport.signIn,
            ("payment_authorizations/auth_4", [.json([
                "Status": "approved",
                "CustomerPaymentAccount": ["Code": "acct_4"],
            ])]),
        ])
        let service = makeService(transport: transport)
        _ = await service.checkStatus(externalID: "ref-status", authorizationCode: "auth_4")

        var sent = await transport.businessRequests()
        proof.expect(
            sent.first?.url.contains("payment_authorizations/auth_4") == true,
            "The service's own code should be asked first: got \(sent.first?.url ?? "nothing")."
        )
        proof.expect(sent.first?.method == "GET", "A status check must only ever read.")

        // With no code to go on, it should fall back to a search that asks for
        // the hidden records.
        let searching = ScriptedTransport(script: [
            ScriptedTransport.signIn,
            ("payment_authorizations", [.json(["Records": [], "Meta": ["TotalRecords": 0]])]),
        ])
        let searcher = makeService(transport: searching)
        _ = await searcher.checkStatus(externalID: "ref-status", authorizationCode: nil)
        sent = await searching.businessRequests()
        let url = sent.first?.url ?? ""
        proof.expect(url.contains("externalId="), "The fallback should search by reference.")
        proof.expect(url.contains("includeFailed=true"), "The search should ask for failed records.")
        proof.expect(url.contains("includeVoided=true"), "The search should ask for voided records.")
        proof.expect(url.contains("includeCaptured=true"), "The search should ask for captured records.")
        return proof
    }

    private static let moneyStatusPrefersPaymentCode = LiveCheck(
        check: PayAdvantageCheck(
            id: "requests.money-status-order",
            title: "An unclear charge is looked up by its payment first",
            matters: "The documentation points at the payment lookup by name for exactly this "
                + "case. Without it, an unclear charge stays unknowable from inside the app.",
            group: .requests
        )
    ) { _ in
        var proof = CheckProof()
        let transport = ScriptedTransport(script: [
            ScriptedTransport.signIn,
            ("payments/pay_5", [.json(["Status": "succeeded", "Code": "pay_5"])]),
        ])
        let service = makeService(transport: transport)
        let result = await service.checkMoneyStatus(
            authorizationCode: "auth_5",
            paymentCode: "pay_5",
            externalID: "ref-money",
            kind: .authorization
        )

        let sent = await transport.businessRequests()
        proof.expect(
            sent.first?.url.contains("payments/pay_5") == true,
            "The payment should be asked for first: got \(sent.first?.url ?? "nothing")."
        )
        proof.expect(
            sent.allSatisfy { $0.method == "GET" },
            "A status check must never send anything but a read."
        )
        if case .succeeded = result {} else {
            proof.expect(false, "A settled payment should come back as a success.")
        }

        // With no code to go on, the search falls back to the app's own
        // reference — and still only ever reads.
        let searchTransport = ScriptedTransport(script: [
            ScriptedTransport.signIn,
            ("payment_authorizations", [.json(["Records": [["Status": "success", "Code": "auth_9"]]])]),
        ])
        let searchService = makeService(transport: searchTransport)
        _ = await searchService.checkMoneyStatus(
            authorizationCode: nil,
            paymentCode: nil,
            externalID: "ref-search",
            kind: .authorization
        )
        let searchSent = await searchTransport.businessRequests()
        proof.expect(
            searchSent.first?.url.contains("externalId=ref-search") == true,
            "A codeless lookup should search by the app's reference: got \(searchSent.first?.url ?? "nothing")."
        )
        proof.expect(
            searchSent.allSatisfy { $0.method == "GET" },
            "A status check must never send anything but a read."
        )
        return proof
    }

    private static let preflightChecksTheCustomer = LiveCheck(
        check: PayAdvantageCheck(
            id: "requests.preflight",
            title: "The customer is confirmed before any card is sent",
            matters: "The alternative is discovering a bad customer code one card at a time, with "
                + "every one of those cards recorded as a failure it had nothing to do with.",
            group: .requests
        )
    ) { _ in
        var proof = CheckProof()
        let missing = ScriptedTransport(script: [
            ScriptedTransport.signIn,
            ("customers/", [.json(["Messages": ["No such customer."]], status: 404)]),
        ])
        let service = makeService(transport: missing)
        let blocked = await service.preflight()

        proof.expect(!blocked.isReady, "A missing customer should block the run.")
        proof.expect(
            blocked.reason?.contains(PayAdvantageTestCards.customerCode) == true,
            "The block should name the code that is wrong: got \(blocked.reason ?? "nothing")."
        )
        let sent = await missing.businessRequests()
        proof.expect(
            sent.contains { $0.url.contains("customers/\(PayAdvantageTestCards.customerCode)") },
            "The customer should be looked up by name."
        )
        proof.expect(
            sent.allSatisfy { $0.method == "GET" },
            "A preflight must only ever read."
        )

        // A misshapen code is caught without troubling the network at all.
        let unused = ScriptedTransport(script: [ScriptedTransport.signIn])
        let invalid = PayAdvantageService(
            baseURLString: PayAdvantageStore.defaultBaseURL,
            credentials: sandboxCredentials,
            customerCode: PayAdvantageStore.retiredCustomerCode,
            transport: unused
        )
        let refused = await invalid.preflight()
        proof.expect(!refused.isReady, "An invalid customer code should block the run.")
        proof.expect(
            await unused.sent.isEmpty,
            "A code that cannot work should be caught before anything is sent."
        )

        let good = ScriptedTransport(script: [
            ScriptedTransport.signIn,
            ("customers/", [.json(["Code": PayAdvantageTestCards.customerCode])]),
        ])
        let ready = await makeService(transport: good).preflight()
        proof.expect(ready.isReady, "A customer that exists should let the run start.")
        return proof
    }

    private static let nothingSecretInAnyURL = LiveCheck(
        check: PayAdvantageCheck(
            id: "requests.no-secrets-in-urls",
            title: "No card number or security code ever appears in a URL",
            matters: "A URL is the one part of a request that gets logged by proxies, gateways and "
                + "crash reporters. Nothing that could identify a card belongs in one.",
            group: .requests
        )
    ) { _ in
        var proof = CheckProof()
        let transport = ScriptedTransport(script: [
            ScriptedTransport.signIn,
            ("payment_authorizations", [.json([
                "Status": "approved",
                "Code": "auth_6",
                "CustomerPaymentAccount": ["Code": "acct_6"],
            ], status: 201)]),
        ])
        let service = makeService(transport: transport)
        let number = PayAdvantageTestCards.Holds.visa[.success] ?? ""
        let expiry = PayAdvantageTestCards.futureExpiry()
        _ = await service.tokenise(
            cardNumber: number,
            expiryMonth: expiry.month,
            expiryYear: expiry.year,
            cvn: PayAdvantageTestCards.CVN.failed,
            externalID: "ref-secrets",
            cardholderName: nil
        )
        _ = await service.checkStatus(externalID: "ref-secrets", authorizationCode: "auth_6")

        let sent = await transport.sent
        for request in sent {
            proof.expect(
                !request.url.contains(number),
                "A card number appeared in a URL: \(request.url)."
            )
            proof.expect(
                !request.url.contains("cvn") && !request.url.contains(PayAdvantageTestCards.CVN.failed),
                "A security code appeared in a URL: \(request.url)."
            )
        }
        // The security code goes in the body of the one call that needs it, and
        // is never stored on the reply that comes back.
        let stored = sent.filter { $0.method == "POST" && $0.url.contains("payment_authorizations") }
        proof.expect(
            stored.allSatisfy { $0.body["cvn"] as? String != nil },
            "The security code should travel in the body where it belongs."
        )
        proof.note("\(sent.count) requests inspected, none carrying a card number or code.")
        return proof
    }

    // MARK: - Helpers

    private static var sandboxCredentials: PayAdvantageCredentials {
        PayAdvantageCredentials(
            alias: PayAdvantageStore.prefilledAlias,
            username: PayAdvantageStore.prefilledUsername,
            password: PayAdvantageStore.prefilledPassword
        )
    }

    /// A service wired to a double, with a customer code known to be valid so
    /// the checks are about the request rather than the setup.
    private static func makeService(transport: ScriptedTransport) -> PayAdvantageService {
        PayAdvantageService(
            baseURLString: PayAdvantageStore.defaultBaseURL,
            credentials: sandboxCredentials,
            customerCode: PayAdvantageTestCards.customerCode,
            transport: transport
        )
    }
}
