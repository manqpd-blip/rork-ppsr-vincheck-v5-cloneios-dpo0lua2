import Foundation

/// The answer one tokenisation attempt produced, classified for the app.
nonisolated enum PayAdvantageTokeniseResult: Sendable, Equatable {
    /// Stored: the card now has an account code at the payment service.
    case tokenised(authorizationCode: String?, accountCode: String, cvnResponse: String?, status: String?)
    /// The bank refused the card.
    case declined(reason: String?, failCode: String?, cvnResponse: String?)
    /// The answer could not be read. A status check may settle it — and only a
    /// status check ever re-asks. Never retried on the spot.
    /// Unclear answer. `authorizationCode` is kept when the 504/Result wrapper
    /// already returned one so the settler can look the attempt up by code.
    case undetermined(reason: String, authorizationCode: String?)

    /// Convenience when no authorisation code is available yet.
    static func unclear(_ reason: String, authorizationCode: String? = nil) -> PayAdvantageTokeniseResult {
        .undetermined(reason: reason, authorizationCode: authorizationCode)
    }
    /// Nothing was sent — a login or input problem, safe for the user to
    /// retry the card later.
    case notAttempted(reason: String)
    /// The service refused the *request*, not the card: a bad customer code, a
    /// malformed body, no permission on the account.
    ///
    /// Kept apart from `declined` on purpose. These used to be filed as the
    /// bank refusing the card, so a single setup mistake marked every card in
    /// the library dead without a bank ever seeing one of them. Every card in
    /// the run would be refused the same way, so the run stops here.
    case requestRejected(reason: String, statusCode: Int)
}

/// Whether the setup is fit to start a run.
nonisolated enum PayAdvantagePreflight: Sendable, Equatable {
    case ready
    /// Something in the setup would refuse every card. The run must not start.
    case blocked(reason: String)

    var isReady: Bool { self == .ready }

    var reason: String? {
        if case .blocked(let reason) = self { return reason }
        return nil
    }
}

/// What the runner needs from a payment service.
nonisolated protocol TokenisationServicing: Sendable {
    func tokenise(
        cardNumber: String,
        expiryMonth: Int,
        expiryYear: Int,
        cvn: String,
        externalID: String,
        cardholderName: String?
    ) async -> PayAdvantageTokeniseResult

    /// Re-asks about one attempt.
    ///
    /// - Parameters:
    ///   - externalID: The app's own reference for the attempt.
    ///   - authorizationCode: The code the service gave back, when the attempt
    ///     got far enough to produce one. Preferred, because it is the
    ///     identifier the by-code endpoint actually accepts.
    func checkStatus(externalID: String, authorizationCode: String?) async -> PayAdvantageTokeniseResult

    /// Checks the setup before a single card is sent.
    ///
    /// Cheap, read-only, and worth it: the alternative is discovering a bad
    /// customer code one card at a time, with every one of them recorded
    /// against a card that was never actually tried.
    func preflight() async -> PayAdvantagePreflight
}

extension TokenisationServicing {
    /// Services that cannot check anything are assumed fit, so a test double
    /// need not implement this.
    func preflight() async -> PayAdvantagePreflight { .ready }
}

/// One HTTP exchange, replaceable in tests.
nonisolated protocol PayAdvantageTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

nonisolated struct URLSessionPayAdvantageTransport: PayAdvantageTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // Same routed session as PayWay / BIN / Cloud Vision — never the phone's
        // default network, or exit-country and SOCKS/DoH vouch for a path money
        // never uses.
        let session = try await NetworkController.authorizedSession()
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PayAdvantageAPIError.unreadableResponse
        }
        return (data, http)
    }
}

nonisolated enum PayAdvantageAPIError: Error, Sendable {
    case missingCredentials
    case authenticationFailed(String)
    case unreadableResponse

    var message: String {
        switch self {
        case .missingCredentials:
            "The payment service login is missing."
        case .authenticationFailed(let detail):
            "The payment service refused the login: \(detail)"
        case .unreadableResponse:
            "The payment service answered in an unexpected form."
        }
    }
}

/// Login details for the payment service. Never logged, never persisted
/// outside the Keychain.
nonisolated struct PayAdvantageCredentials: Sendable, Equatable {
    var alias: String
    var username: String
    var password: String

    var isComplete: Bool {
        !alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }
}

/// Talks to the Pay Advantage v3 API: sign-in, tokenise, status checks, and
/// everything that moves money.
///
/// One bearer token is held until just before it expires — a run signs in once
/// and reuses the login across every card, renewing with the refresh token
/// rather than paying for a fresh sign-in each time. A 401 is re-signed-in for
/// exactly one retry, because a 401 proves the first attempt was never
/// processed. Everything else ambiguous is left ambiguous: only the status
/// checks ever re-ask, and they never re-send.
actor PayAdvantageService: TokenisationServicing, MoneyServicing {
    /// How long to wait on one request.
    ///
    /// Ninety seconds because the sandbox has a documented trigger — an amount
    /// of exactly $60.00 — that holds the connection open for a full sixty
    /// seconds without answering, and card processing adds a few seconds on
    /// top. The old thirty seconds abandoned requests the service was still
    /// answering and filed them as unclear, manufacturing the exact ambiguity
    /// the whole design exists to avoid. The trigger amount itself is not kept
    /// as a constant anywhere: nothing in the app ever sends it, and the only
    /// thing worth remembering about it is this number.
    static let requestTimeout: TimeInterval = 90

    private let baseURL: URL
    private let credentials: PayAdvantageCredentials
    private let customerCode: String
    private let transport: any PayAdvantageTransport
    private let now: @Sendable () -> Date

    private var token: String?
    private var refreshToken: String?
    private var tokenExpiresAt: Date?

    /// The most recent allowance the service reported.
    private(set) var rateLimit = PayAdvantageRateLimit()
    /// Wall-clock time before which nothing new should be sent.
    private var throttledUntil: Date?

    init(
        baseURLString: String,
        credentials: PayAdvantageCredentials,
        customerCode: String,
        transport: any PayAdvantageTransport = URLSessionPayAdvantageTransport(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        var normalised = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalised.hasSuffix("/") { normalised += "/" }
        if let url = URL(string: normalised) {
            self.baseURL = url
        } else {
            self.baseURL = URL(string: PayAdvantageStore.defaultBaseURL + "/")
                ?? URL(fileURLWithPath: "/")
        }
        self.credentials = credentials
        self.customerCode = customerCode.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport
        self.now = now
    }

    // MARK: - Preflight

    func preflight() async -> PayAdvantagePreflight {
        guard credentials.isComplete else {
            return .blocked(reason: PayAdvantageAPIError.missingCredentials.message)
        }
        if let complaint = PayAdvantageStore.liveHostWithSandboxLoginComplaint(
            baseURL: baseURL.absoluteString
        ) {
            return .blocked(reason: complaint)
        }
        if let complaint = PayAdvantageStore.customerCodeComplaint(customerCode) {
            return .blocked(reason: complaint)
        }
        do {
            try await ensureToken()
        } catch {
            return .blocked(reason: Self.describe(error))
        }
        guard let code = Self.pathSegment(customerCode) else {
            return .blocked(reason: "The customer code is empty.")
        }
        do {
            let request = try makeRequest(path: "customers/\(code)", method: "GET")
            let (data, response) = try await perform(request)
            switch response.statusCode {
            case 200...299:
                return .ready
            case 404:
                return .blocked(
                    reason: "No customer \(customerCode) exists at \(PayAdvantageStore.hostLabel(baseURL.absoluteString)). "
                        + "Set the right customer code in Settings before running cards."
                )
            case 401, 403:
                return .blocked(
                    reason: PayAdvantageParsing.serverMessage(data)
                        ?? "This login is not allowed to use customer \(customerCode)."
                )
            case 500...599:
                return .blocked(
                    reason: PayAdvantageParsing.serverMessage(data)
                        ?? "The payment service is failing (HTTP \(response.statusCode)). Fix that before burning a library on it."
                )
            default:
                // Unexpected 2xx/3xx/4xx body shape is a soft courtesy — proceed
                // and judge each card on its own reply. Transport and 5xx are not.
                return .ready
            }
        } catch {
            return .blocked(reason: Self.describe(error))
        }
    }

    // MARK: - Tokenisation

    func tokenise(
        cardNumber: String,
        expiryMonth: Int,
        expiryYear: Int,
        cvn: String,
        externalID: String,
        cardholderName: String?
    ) async -> PayAdvantageTokeniseResult {
        guard credentials.isComplete else {
            return .notAttempted(reason: PayAdvantageAPIError.missingCredentials.message)
        }
        if let complaint = PayAdvantageStore.liveHostWithSandboxLoginComplaint(
            baseURL: baseURL.absoluteString
        ) {
            return .notAttempted(reason: complaint)
        }
        if let complaint = PayAdvantageStore.customerCodeComplaint(customerCode) {
            return .requestRejected(reason: complaint, statusCode: 0)
        }
        do {
            try await ensureToken()
        } catch {
            return .notAttempted(reason: Self.describe(error))
        }

        var creditCard: [String: Any] = [
            "cardNumber": cardNumber,
            "expiryMonth": expiryMonth,
            "expiryYear": expiryYear,
        ]
        // Not optional, whatever the documentation implies: the gateway answers
        // HTTP 400 "The Cardholder field is required." when it is left out, and
        // that is a refused *request*, which stops the whole run. A card with no
        // name on it is ordinary, so a placeholder goes in rather than letting
        // one blank field take the batch down.
        let holder = (cardholderName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = holder.isEmpty ? (first: "Card", last: "Holder") : Self.splitName(holder)
        creditCard["cardholder"] = [
            "firstName": parts.first.isEmpty ? "Card" : parts.first,
            "lastName": parts.last.isEmpty ? "Holder" : parts.last,
        ]
        let body: [String: Any] = [
            "creditCard": creditCard,
            "customer": ["code": customerCode],
            // Capped like every other reference on this service. An over-long
            // one is refused outright, and being refused for the length of a
            // reference is a miserable way to lose a card.
            "externalID": String(externalID.prefix(Self.referenceLimit)),
            "cvn": cvn,
            // Zero amount, no capture, no fee pass-on: this stores the card
            // and charges nothing. The three rules the whole mode rests on.
            "amount": 0,
            "performCapture": false,
            "onchargeFees": false,
            "description": "Card tokenisation",
        ]

        do {
            let request = try makeRequest(path: "payment_authorizations", method: "POST", body: body)
            let (data, response) = try await perform(request)
            if response.statusCode == 401 {
                // The login died mid-run. A 401 proves the card was never
                // processed, so one re-authentication and one retry are safe —
                // and the same reference rides both, since only the second can
                // have reached the service. A re-authentication that itself
                // fails is a login problem, not an unclear answer: the 401
                // already proved nothing was sent, so the card stays in the
                // "safe to retry later" bucket rather than the ambiguous one.
                guard let retried = await retriedAfterReauth(
                    path: "payment_authorizations",
                    method: "POST",
                    body: body
                ) else {
                    return .notAttempted(reason: Self.reauthFailureReason)
                }
                let (retryData, retryResponse) = try await perform(retried)
                return PayAdvantageParsing.tokenisation(data: retryData, statusCode: retryResponse.statusCode)
            }
            return PayAdvantageParsing.tokenisation(data: data, statusCode: response.statusCode)
        } catch {
            // A run you stopped is not an unclear answer. Cancellation is the
            // one failure here that carries its own explanation: the request
            // was abandoned, so nothing reached the bank and there is nothing
            // for a status check to settle.
            if Self.isCancellation(error) {
                return .notAttempted(reason: Self.cancelledReason)
            }
            // A transport failure after the request left is ambiguous: the
            // service may have processed it. Never retried on the spot — only
            // a status check re-asks.
            return .undetermined(reason: Self.describe(error), authorizationCode: nil)
        }
    }

    // MARK: - Status check

    /// Re-asks about one attempt, preferring the service's own code and
    /// falling back to the reference search when the by-code door says
    /// nothing — including when it says so with a server fault.
    func checkStatus(
        externalID: String,
        authorizationCode: String? = nil
    ) async -> PayAdvantageTokeniseResult {
        guard credentials.isComplete else {
            return .notAttempted(reason: PayAdvantageAPIError.missingCredentials.message)
        }
        do {
            try await ensureToken()
        } catch {
            return .notAttempted(reason: Self.describe(error))
        }

        do {
            // Asked by the service's own code first when there is one: that is
            // the identifier `/payment_authorizations/{code}` actually takes.
            // It used to be handed the app's external reference instead, so the
            // fallback answered 404 every single time and settled nothing.
            //
            // A 404 or a 5xx from that door is the door failing, not the
            // attempt being absent: the search below still gets its turn.
            if let code = Self.pathSegment(authorizationCode) {
                let (data, response) = try await performAuthorized(
                    path: "payment_authorizations/\(code)",
                    method: "GET"
                )
                if response.statusCode != 404, !(500...599).contains(response.statusCode) {
                    return PayAdvantageParsing.lookup(data: data, statusCode: response.statusCode)
                }
            }

            let (data, response) = try await performAuthorized(
                path: Self.searchPath(externalID: externalID),
                method: "GET"
            )
            if response.statusCode == 404 {
                return .undetermined(reason: "The payment service has no record of this attempt.", authorizationCode: nil)
            }
            return PayAdvantageParsing.lookup(data: data, statusCode: response.statusCode)
        } catch {
            if Self.isCancellation(error) {
                return .notAttempted(reason: Self.cancelledReason)
            }
            // A refused login is not an ambiguous answer about the attempt —
            // the question was never asked. Reporting it as unclear would keep
            // a settler waiting out every wait for an answer that cannot come.
            if let api = error as? PayAdvantageAPIError, case .authenticationFailed = api {
                return .notAttempted(reason: api.message)
            }
            return .undetermined(reason: Self.describe(error), authorizationCode: nil)
        }
    }

    /// The search a status check runs.
    ///
    /// The flags matter as much as the reference: a search hides voided,
    /// captured and failed records unless it is asked for them, and a failed
    /// attempt is the entire reason anybody is checking.
    static func searchPath(externalID: String) -> String {
        let query = queryValue(externalID)
        return "payment_authorizations"
            + "?externalId=\(query)"
            + "&includeFailed=true&includeVoided=true&includeCaptured=true"
    }

    // MARK: - Money

    /// Takes the amount from a stored card and captures it in one call.
    func charge(
        accountCode: String,
        amount: String,
        externalID: String,
        description: String
    ) async -> PayAdvantageMoneyResult {
        await authorize(
            accountCode: accountCode,
            amount: amount,
            capture: true,
            externalID: externalID,
            description: description
        )
    }

    /// Places the amount on hold. Nothing is taken until it is captured.
    func hold(
        accountCode: String,
        amount: String,
        externalID: String,
        description: String
    ) async -> PayAdvantageMoneyResult {
        await authorize(
            accountCode: accountCode,
            amount: amount,
            capture: false,
            externalID: externalID,
            description: description
        )
    }

    /// Takes the money from a hold that is still open.
    func capture(authorizationCode: String, amount: String) async -> PayAdvantageMoneyResult {
        guard credentials.isComplete else {
            return .notAttempted(reason: PayAdvantageAPIError.missingCredentials.message)
        }
        guard let code = Self.pathSegment(authorizationCode) else {
            return .notAttempted(reason: "There is no hold to capture.")
        }
        if let complaint = MoneyAmount.complaint(amount) {
            return .notAttempted(reason: complaint)
        }
        guard let value = MoneyAmount.jsonNumber(amount) else {
            return .notAttempted(reason: "There is no amount to capture.")
        }
        do {
            try await ensureToken()
        } catch {
            return .notAttempted(reason: Self.describe(error))
        }
        return await sendMoney(
            path: "payment_authorizations/\(code)",
            method: "PATCH",
            body: ["amount": value],
            kind: .capture
        )
    }

    /// Lets a hold go without taking anything.
    func release(authorizationCode: String) async -> PayAdvantageMoneyResult {
        guard credentials.isComplete else {
            return .notAttempted(reason: PayAdvantageAPIError.missingCredentials.message)
        }
        guard let code = Self.pathSegment(authorizationCode) else {
            return .notAttempted(reason: "There is no hold to release.")
        }
        do {
            try await ensureToken()
        } catch {
            return .notAttempted(reason: Self.describe(error))
        }
        return await sendMoney(
            path: "payment_authorizations/\(code)",
            method: "DELETE",
            body: nil,
            kind: .void
        )
    }

    /// Re-asks what became of one money action. Read-only, always.
    ///
    /// Three doors, tried in order: the payment's own code, the
    /// authorisation's, then the reference search. A server fault on one door
    /// is not an answer — the remaining doors still get their turn, and the
    /// first fault's wording is kept for when every door fails.
    func checkMoneyStatus(
        authorizationCode: String?,
        paymentCode: String?,
        externalID: String,
        kind: MoneyRequestKind
    ) async -> PayAdvantageMoneyResult {
        guard credentials.isComplete else {
            return .notAttempted(reason: PayAdvantageAPIError.missingCredentials.message)
        }
        do {
            try await ensureToken()
        } catch {
            return .notAttempted(reason: Self.describe(error))
        }

        var firstFault: PayAdvantageMoneyResult?

        // The payment's own code first: for a charge whose result was unclear,
        // this is the lookup the documentation points at by name.
        if let payment = Self.pathSegment(paymentCode) {
            let (result, fault) = await moneyLookup(path: "payments/\(payment)", kind: kind)
            if fault { firstFault = firstFault ?? result }
            else if !Self.isMissingRecord(result) { return result }
        }
        if let code = Self.pathSegment(authorizationCode) {
            let (result, fault) = await moneyLookup(path: "payment_authorizations/\(code)", kind: kind)
            if fault { firstFault = firstFault ?? result }
            else if !Self.isMissingRecord(result) { return result }
        }
        let reference = externalID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reference.isEmpty else {
            return firstFault ?? .undetermined(reason: "There is nothing to look this up by.")
        }
        let (result, fault) = await moneyLookup(path: Self.searchPath(externalID: reference), kind: kind)
        if !fault, Self.isMissingRecord(result), let firstFault {
            // The search found nothing definite, but an earlier door fell over.
            // The fault says more than an absence does.
            return firstFault
        }
        return result
    }

    /// A read-only fetch that never claims success from an empty answer.
    ///
    /// The second element is true when the service itself failed — a 5xx, or a
    /// transport error — which the caller reads as "this door said nothing",
    /// not as "there is no record".
    private func moneyLookup(path: String, kind: MoneyRequestKind) async -> (result: PayAdvantageMoneyResult, serverFault: Bool) {
        do {
            let (data, response) = try await performAuthorized(path: path, method: "GET")
            if response.statusCode == 404 {
                return (.undetermined(reason: Self.missingRecordReason), false)
            }
            if (500...599).contains(response.statusCode) {
                return (
                    PayAdvantageParsing.money(data: data, statusCode: response.statusCode, kind: kind),
                    true
                )
            }
            guard (200...299).contains(response.statusCode) else {
                return (
                    PayAdvantageParsing.money(data: data, statusCode: response.statusCode, kind: kind),
                    false
                )
            }
            guard let rows = PayAdvantageParsing.records(in: data), let first = rows.first else {
                // A lookup that found nothing is never a success, whatever the
                // action was. Only a live void may read a bare 200 as done.
                return (.undetermined(reason: Self.missingRecordReason), false)
            }
            return (PayAdvantageParsing.money(dict: first, statusCode: 200, kind: kind), false)
        } catch {
            if Self.isCancellation(error) {
                return (.notAttempted(reason: Self.cancelledReason), false)
            }
            // A refused login is the question not being asked, not the answer
            // being unclear — the record it was asked about stands as it is.
            if let api = error as? PayAdvantageAPIError, case .authenticationFailed = api {
                return (.notAttempted(reason: api.message), false)
            }
            return (.undetermined(reason: Self.describe(error)), true)
        }
    }

    private static let missingRecordReason = "The payment service has no record of this action."

    private static func isMissingRecord(_ result: PayAdvantageMoneyResult) -> Bool {
        if case .undetermined(let reason) = result { return reason == missingRecordReason }
        return false
    }

    /// The one path every charge and hold goes down.
    private func authorize(
        accountCode: String,
        amount: String,
        capture: Bool,
        externalID: String,
        description: String
    ) async -> PayAdvantageMoneyResult {
        guard credentials.isComplete else {
            return .notAttempted(reason: PayAdvantageAPIError.missingCredentials.message)
        }
        if let complaint = PayAdvantageStore.liveHostWithSandboxLoginComplaint(
            baseURL: baseURL.absoluteString
        ) {
            return .notAttempted(reason: complaint)
        }
        let account = accountCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty else {
            return .notAttempted(
                reason: "This card has not been stored with the payment service yet."
            )
        }
        if let complaint = MoneyAmount.complaint(amount) {
            return .notAttempted(reason: complaint)
        }
        guard let value = MoneyAmount.jsonNumber(amount) else {
            return .notAttempted(reason: "There is no amount to send.")
        }
        do {
            try await ensureToken()
        } catch {
            return .notAttempted(reason: Self.describe(error))
        }

        // The stored-card variant of the request: no card number leaves the
        // device for any of this, only the code the service gave back.
        let body: [String: Any] = [
            "customerPaymentAccount": ["code": account],
            "amount": value,
            "description": String(description.prefix(Self.referenceLimit)),
            "externalID": String(externalID.prefix(Self.referenceLimit)),
            "onchargeFees": false,
            "performCapture": capture,
        ]
        return await sendMoney(path: "payment_authorizations", method: "POST", body: body)
    }

    private func sendMoney(
        path: String,
        method: String,
        body: [String: Any]?,
        kind: MoneyRequestKind = .authorization
    ) async -> PayAdvantageMoneyResult {
        if let complaint = PayAdvantageStore.liveHostWithSandboxLoginComplaint(
            baseURL: baseURL.absoluteString
        ) {
            return .notAttempted(reason: complaint)
        }
        do {
            let request = try makeRequest(path: path, method: method, body: body)
            var (data, response) = try await perform(request)
            if response.statusCode == 401 {
                // A 401 is refused at the door, so nothing was processed and one
                // retry cannot double-charge anybody. A re-authentication that
                // itself fails is a login problem, not money in flight.
                guard let retried = await retriedAfterReauth(path: path, method: method, body: body) else {
                    return .notAttempted(reason: Self.reauthFailureReason)
                }
                (data, response) = try await perform(retried)
            }
            return PayAdvantageParsing.money(
                data: data,
                statusCode: response.statusCode,
                kind: kind
            )
        } catch {
            if Self.isCancellation(error) {
                return .notAttempted(reason: Self.cancelledReason)
            }
            // The request may well have been processed. Never retried on the
            // spot: money that may already have moved is checked, not resent.
            return .undetermined(reason: Self.describe(error))
        }
    }

    // MARK: - Sign-in

    private func ensureToken() async throws {
        if let token, !token.isEmpty, let expiresAt = tokenExpiresAt, expiresAt > now() {
            return
        }
        // A refresh is the cheap renewal the service hands back for exactly
        // this. Only a failed refresh costs a full sign-in.
        if refreshToken != nil {
            do {
                try await renewToken()
                return
            } catch {
                AppLog.failure(AppLog.auth, "PayAdvantage token refresh failed; falling back to sign-in", error: error)
            }
        }
        try await authenticate()
    }

    private func renewToken() async throws {
        guard let refresh = refreshToken, !refresh.isEmpty else {
            throw PayAdvantageAPIError.authenticationFailed("no refresh token")
        }
        let body: [String: Any] = [
            "grant_type": "refresh_token",
            "refresh_token": refresh,
        ]
        let request = try makeRequest(path: "token", method: "POST", body: body, authorized: false)
        let (data, response) = try await perform(request)
        guard response.statusCode == 200, adoptToken(from: data) else {
            refreshToken = nil
            throw PayAdvantageAPIError.authenticationFailed(
                PayAdvantageParsing.serverMessage(data) ?? "HTTP \(response.statusCode)"
            )
        }
    }

    private func authenticate() async throws {
        token = nil
        tokenExpiresAt = nil
        let body: [String: Any] = [
            "alias": credentials.alias,
            "username": credentials.username,
            "password": credentials.password,
        ]
        let request = try makeRequest(path: "token", method: "POST", body: body, authorized: false)
        let (data, response) = try await perform(request)
        guard response.statusCode == 200, adoptToken(from: data) else {
            let detail = PayAdvantageParsing.serverMessage(data) ?? "HTTP \(response.statusCode)"
            throw PayAdvantageAPIError.authenticationFailed(detail)
        }
    }

    /// Takes the token, its lifetime and its refresh token out of a sign-in
    /// reply. Returns false when there was no usable token in it.
    private func adoptToken(from data: Data) -> Bool {
        guard let dict = PayAdvantageParsing.jsonObject(data),
              let raw = dict["access_token"] as? String
                ?? dict["token"] as? String
                ?? dict["accessToken"] as? String,
              !raw.isEmpty else {
            return false
        }
        let expiresIn = PayAdvantageParsing.seconds(
            dict["expires_in"] ?? dict["expiresIn"] ?? dict["expires"]
        ) ?? 1800
        token = raw
        refreshToken = (dict["refresh_token"] as? String ?? dict["refreshToken"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? refreshToken
        // One minute of headroom, so a token never dies between two cards.
        tokenExpiresAt = now().addingTimeInterval(max(60, expiresIn - 60))
        return true
    }

    // MARK: - Requests

    /// The longest any reference, description or reason may be.
    private static let referenceLimit = 50

    private func makeRequest(
        path: String,
        method: String,
        body: [String: Any]? = nil,
        authorized: Bool = true
    ) throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: baseURL)?.absoluteURL else {
            throw PayAdvantageAPIError.unreadableResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = Self.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if authorized, let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// What a failed re-authentication after a 401 records against a card.
    ///
    /// The 401 already proved the original request was never processed, so a
    /// login that cannot be renewed leaves the card *untried* — never unclear,
    /// which would read as money possibly in flight when nothing left.
    static let reauthFailureReason =
        "The payment service login could not be renewed, so nothing was sent. Check the login in Settings."

    /// Re-authenticates and rebuilds the request, or `nil` when the login could
    /// not be renewed. The rebuild re-runs `makeRequest` so the fresh token is
    /// the one on the wire.
    private func retriedAfterReauth(
        path: String,
        method: String,
        body: [String: Any]? = nil
    ) async -> URLRequest? {
        do {
            try await authenticate()
        } catch {
            return nil
        }
        return try? makeRequest(path: path, method: method, body: body)
    }

    /// Builds and sends in one step, for the read-only lookups.
    private func performAuthorized(
        path: String,
        method: String
    ) async throws -> (Data, HTTPURLResponse) {
        let request = try makeRequest(path: path, method: method)
        let (data, response) = try await perform(request)
        guard response.statusCode == 401 else { return (data, response) }
        // The one call that never used to sign back in. A lookup is read-only,
        // so re-authenticating and asking again cannot move any money. A login
        // that cannot be renewed throws, and the callers read it as "the
        // question was never asked", not as an answer about the record.
        try await authenticate()
        let retried = try makeRequest(path: path, method: method)
        return try await perform(retried)
    }

    /// Sends one request, waiting out any allowance the service has already
    /// told us we have run through.
    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if let until = throttledUntil {
            let wait = until.timeIntervalSince(now())
            if wait > 0 {
                // Not `try?`. Swallowing the error here meant a run stopped
                // during a throttle wait went straight on and sent the request
                // anyway, and the card it belonged to came back "unclear".
                try await Task.sleep(for: .seconds(min(wait, 120)))
            }
            throttledUntil = nil
        }
        let (data, response) = try await transport.send(request)
        noteRateLimit(from: response)
        return (data, response)
    }

    /// Reads the allowance off a reply and, when it is spent, records how long
    /// to sit still. Walking a whole batch of cards into a wall of refusals is
    /// the alternative, and every one of them comes back untried.
    private func noteRateLimit(from response: HTTPURLResponse) {
        let limit = PayAdvantageParsing.rateLimit(from: response.allHeaderFields)
        rateLimit = limit
        let shouldPause = response.statusCode == 429 || limit.isExhausted
        guard shouldPause, let pause = limit.suggestedPause ?? (response.statusCode == 429 ? 5 : nil) else {
            return
        }
        throttledUntil = now().addingTimeInterval(pause)
    }

    // MARK: - Small helpers

    /// The characters RFC 3986 calls unreserved: they never need escaping, in a
    /// path or in a query.
    ///
    /// This was `.alphanumerics` once, which escaped the `-` and `_` that appear
    /// in every code this service issues and every reference this app generates.
    /// `auth_9` went out as `auth%5F9` and `ref-123` as `ref%2D123`, so a status
    /// check could ask about a record the service had no name for.
    private static let unreservedCharacters: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    /// A trimmed, escaped path component, or `nil` when there is nothing usable.
    private static func pathSegment(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed.addingPercentEncoding(withAllowedCharacters: unreservedCharacters) ?? trimmed
    }

    /// Everything outside the unreserved set is escaped, so a reference carrying
    /// an `&` or a space cannot invent a second query parameter.
    private static func queryValue(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: unreservedCharacters) ?? raw
    }

    private static func describe(_ error: Error) -> String {
        if let api = error as? PayAdvantageAPIError { return api.message }
        return error.localizedDescription
    }

    /// What a deliberately stopped run records against its cards.
    static let cancelledReason = "The run was stopped before this card was sent."

    /// True when the failure is the run being stopped rather than anything the
    /// service did.
    ///
    /// Both spellings are needed: a structured concurrency cancellation throws
    /// `CancellationError`, while `URLSession` reports the same thing as
    /// `NSURLErrorCancelled`.
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    private static func splitName(_ name: String) -> (first: String, last: String) {
        let parts = name.split(separator: " ", maxSplits: 1)
        guard let first = parts.first else { return ("", "") }
        let last = parts.count > 1 ? String(parts[1]) : ""
        return (String(first), last)
    }
}
