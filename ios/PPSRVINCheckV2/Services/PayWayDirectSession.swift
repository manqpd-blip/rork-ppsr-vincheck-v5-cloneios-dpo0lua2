import Foundation
import Network

/// How one direct attempt ended.
///
/// The distinction that matters is not success versus failure — it is whether
/// the attempt ever got far enough for money to be at stake. Everything before
/// the transaction call is recoverable and may be retried by another method;
/// everything after it is a verdict that must be reported as it stands.
nonisolated enum PayWayDirectOutcome: Sendable {
    /// The transaction call was made and answered. Final, whatever it says.
    case reachedVerdict(PayWayPaymentOutcome)
    /// The attempt stopped before the transaction call. Nothing was sent, so
    /// the same card may safely be tried again by another method.
    case neverReachedConfirm(reason: String, fault: PayWayFault)
}

/// Whose mistake a failure was.
///
/// The distinction decides whether the page is allowed to rescue the attempt.
/// A biller that is down or a network that will not carry the call is exactly
/// what a backup route is for. A call the app itself addressed wrongly is not:
/// letting the page quietly cover for it is how a one-line defect survives a
/// release, since every card still goes through and nothing ever reads as
/// broken. An app fault is therefore said out loud and left unrescued.
nonisolated enum PayWayFault: Sendable, Equatable {
    /// The biller, the network or the route. A backup is worth trying.
    case external
    /// The app addressed the service wrongly. No backup — this must be fixed.
    case app

    var isApp: Bool { self == .app }
}

/// Everything that can go wrong before a verdict exists.
nonisolated enum PayWayDirectError: Error, Sendable {
    /// The app's own routing would not authorize the traffic.
    case routeRefused(String)
    /// The request never completed.
    case transport(step: String, detail: String)
    /// The service answered, but not with success.
    case refused(step: String, code: Int, errors: [String], snippet: String)
    /// The answer could not be read as the service's own format.
    case unreadable(step: String)
    /// The biller's entry page did not contain its sign-in handoff form.
    case handoffMissing
    /// The handoff completed but did not land on a payment scope.
    case noScopeToken
}

/// One reading of the biller's scope — the object every REST call answers with.
nonisolated struct PayWayScope: Sendable, Equatable {
    /// `READY`, `TRANSACTING`, `COMPLETE`, `THREEDS2`, and so on.
    let state: String
    /// `APPROVED`, `DECLINED` or `SUSPENDED`, once a transaction exists.
    let transactionStatus: String?
    /// The biller's own summary code. "0" is an approval.
    let summaryCode: String?
    /// What the bank said, in words.
    let responseText: String?
    let receiptNumber: String?
    /// Field-level complaints. Their presence means the service rejected the
    /// submission rather than acting on it.
    let errors: [String]

    var firstError: String? { errors.first }

    /// The one line a receipt is worth keeping.
    var receiptLine: String? {
        let parts = [receiptNumber.map { "receipt \($0)" }, responseText]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " — ")
    }

    /// Reads a scope out of whatever the service answered with.
    ///
    /// Deliberately forgiving: this is parsing someone else's private API, and
    /// a shape that has moved must degrade into "unclear" rather than throwing
    /// away a payment that may have happened.
    static func parse(_ data: Data) -> PayWayScope {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let transaction = root["transaction"] as? [String: Any] ?? [:]
        return PayWayScope(
            state: root["state"] as? String ?? "",
            transactionStatus: transaction["status"] as? String,
            summaryCode: Self.string(transaction["summaryCode"]),
            responseText: transaction["responseText"] as? String
                ?? transaction["responseCode"] as? String,
            receiptNumber: Self.string(transaction["receiptNumber"]),
            errors: Self.flattenErrors(root)
        )
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    /// Collects complaints out of any of the shapes the service uses for them.
    private static func flattenErrors(_ root: [String: Any]) -> [String] {
        var found: [String] = []

        // A bare message, which is what a rejected header answers with.
        if let message = root["message"] as? String, !message.isEmpty {
            found.append(message)
        }

        switch root["errors"] {
        case let list as [String]:
            found.append(contentsOf: list)
        case let list as [[String: Any]]:
            found.append(contentsOf: list.compactMap {
                $0["message"] as? String ?? $0["defaultMessage"] as? String
            })
        case let byField as [String: Any]:
            for (field, value) in byField.sorted(by: { $0.key < $1.key }) {
                if let messages = value as? [String] {
                    found.append(contentsOf: messages.map { "\(field): \($0)" })
                } else if let message = value as? String {
                    found.append("\(field): \(message)")
                }
            }
        default:
            break
        }

        return found.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

/// Pays a card by talking to the biller's own service the way its page does.
///
/// The biller's payment page is a client-rendered app: the server sends an
/// empty shell and the visitor's browser draws everything. That makes the page
/// a liability — when its scripts do not finish there is nothing to fill and
/// nothing to explain why. Underneath it, though, the page is only calling a
/// small, ordinary sequence of endpoints, and this drives that sequence
/// directly.
///
/// Every step below was recorded against the live biller site, in order:
///
/// 1. `GET /MakePayment?BillerCode=…&merchant_id=…` returns a tiny page whose
///    only content is a hidden form that submits itself.
/// 2. `POST /hpp/HandoffAction` with that form's fields redirects to
///    `/hpp/enter-payment-details/{token}` and opens a session. Following the
///    redirect also fetches the shell, exactly as a browser would.
/// 3. `GET /rest/internal/hpp/schema/{token}/payment-details` returns the
///    form's own definition, which proves the scope is live before a card is
///    put anywhere near it.
/// 4. `POST /rest/internal/hpp/scopes/{token}/payment-details` submits the
///    details and answers `state: READY` — the review step. **No money has
///    moved at this point.**
/// 5. `POST /rest/internal/hpp/scopes/{token}/transactions` is the
///    confirmation. This is the only call in the app that can move money.
///
/// The service is fussy about being addressed the way its own page addresses
/// it: without `X-Requested-With` every REST call is refused as
/// `invalidCsrfHeader`, so that header is not optional decoration.
@MainActor
final class PayWayDirectSession {

    /// The biller's entry point — biller code and merchant number both.
    static let entryURL = PayWayWebSession.paymentPageURL

    private static let origin = "https://www.payway.com.au"
    private static let restRoot = "\(origin)/rest/internal"

    /// How long any one call is given before the attempt is abandoned.
    private static let callTimeout: TimeInterval = 30

    /// Told what the payment is doing, for the live view's header.
    var onPhase: ((String) -> Void)?

    /// A note for the run log — which route, which step, what the biller said.
    var onNote: ((String) -> Void)?

    /// Told about each troubleshooting check the moment it finishes, so a
    /// diagnostic screen fills in as it goes rather than after everything.
    var onCheck: ((PayWayCheck) -> Void)?

    /// The identity this attempt presents. Drawn from the payment shortlist,
    /// never from the full catalogue: a payment endpoint is the most heavily
    /// fingerprinted thing the app talks to.
    private let identity: BrowserDevice

    /// Deliberately ignores the chosen route and goes out on the phone's own
    /// network.
    ///
    /// Only ever set by the troubleshooter, and only to answer one question:
    /// whether a failure belongs to the route or to the biller. A payment is
    /// never sent this way — the mode the user chose is not a suggestion.
    private let bypassingRoute: Bool

    private var session: URLSession?

    /// Generation of `NetworkController.routeGeneration` when `session` was built.
    /// Compared on reuse so a fallback/heal/port rebind rebuilds before the next call.
    private var configuredRouteGeneration: UInt64 = 0

    /// Cookie jar shared across session rebuilds so a mid-payment route flip
    /// keeps the handoff cookies instead of starting a blank ephemeral store.
    private let cookieStorage = HTTPCookieStorage()

    /// The headers the session itself adds to every call, kept so a recorded
    /// exchange shows what actually went out rather than only what the request
    /// object carried.
    private var sessionHeaders: [String: String] = [:]

    // MARK: - Evidence

    /// Whether calls are being written down. Off for real payments: a payment
    /// has no use for the bodies and no reason to hold them in memory.
    private var isRecordingExchanges = false

    /// Which check the calls being made right now belong to.
    private var currentStepKey = ""

    /// Which pass of the sequence is running.
    private var pass = 1

    /// Every call this run made, whole and already scrubbed.
    private(set) var exchanges: [PayWayExchange] = []

    /// The scope this attempt is working in, once the handoff has opened one.
    private(set) var actionContextId: String?

    /// True when the confirmation was refused and the biller's own complaint
    /// named its security check.
    ///
    /// Recorded structurally rather than left to be re-read out of the refusal
    /// text later. The runner has to decide what happens next, and deciding it
    /// by matching prose the app wrote about wording the biller chose is two
    /// guesses stacked on each other.
    private(set) var refusedOverSecurityCheck = false

    /// Every step this attempt took, in order, with what each one cost.
    ///
    /// Recorded as the attempt runs rather than reconstructed afterwards: the
    /// difference between "the payment failed" and "the form definition took
    /// nine seconds and then the details call was refused" is the whole value
    /// of a payment history, and it cannot be recovered from the ending alone.
    private(set) var steps: [WayPaymentStep] = []

    init(attempt: Int = 0, bypassingRoute: Bool = false) {
        self.identity = BrowserFingerprintShortlist.identity(forAttempt: attempt).device
            ?? BrowserFingerprintShortlist.preferred
        self.bypassingRoute = bypassingRoute
    }

    /// What this attempt is presenting itself as, for the record.
    var identityLabel: String { identity.displayName }

    /// Which of the two networks this attempt is on, for a comparison that has
    /// to be unambiguous in the export.
    var routeLabel: String { bypassingRoute ? "phone network" : "route" }

    // MARK: - Entry points

    /// Proves the whole route works, without a card anywhere near it.
    ///
    /// Runs the handoff and reads the form's definition, then stops. A success
    /// here means the handoff, the session, the CSRF handling and the scope
    /// are all live — everything that can fail for reasons that have nothing
    /// to do with a particular card.
    ///
    /// - Returns: nil when the route is good, or the reason it is not.
    func probe() async -> String? {
        defer { tearDown() }
        do {
            phase("Checking PayWay")
            let token = try await openScope()
            _ = try await fetchSchema(token: token, form: "payment-details")
            note("PayWay direct route is live — scope opened and the form definition read as \(identityLabel)")
            return nil
        } catch {
            return Self.describe(error)
        }
    }

    /// Pays one card.
    ///
    /// - Parameter stoppingBeforeMoney: when true the attempt runs the whole
    ///   sequence up to and including the review step and then stops, without
    ///   ever making the transaction call. This is how the route is verified
    ///   against the live site without moving a cent.
    func pay(
        _ charge: PayWayCharge,
        stoppingBeforeMoney: Bool = false
    ) async -> PayWayDirectOutcome {
        defer { tearDown() }
        steps = []

        let token: String
        let review: PayWayScope
        do {
            phase("Opening PayWay")
            token = try await timed("Opening the payment session") {
                try await self.openScope()
            }
        } catch {
            return .neverReachedConfirm(reason: Self.describe(error), fault: Self.fault(of: error))
        }

        // The form's own definition, read while nothing is at stake.
        //
        // Advisory, not a gate. This step is the app asking a question about
        // the form, and a question that goes unanswered is not evidence that
        // the form will refuse a payment — the details step is the step that
        // actually knows. Treating it as a gate is what turned one wrong header
        // into every card being sent the long way round, so a failure here is
        // written into this payment's own step log and the attempt carries on.
        phase("Reading the payment form")
        let schemaClock = Stopwatch()
        do {
            _ = try await fetchSchema(token: token, form: "payment-details")
            note(
                step: "Reading the payment form",
                isPass: true,
                detail: nil,
                milliseconds: schemaClock.elapsedMs
            )
        } catch {
            note(
                step: "Reading the payment form",
                isPass: false,
                detail: "\(Self.describe(error)) — noted only. The card details step was still tried, because that is the step that decides.",
                milliseconds: schemaClock.elapsedMs
            )
            note("The payment form definition could not be read (\(Self.describe(error))) — carrying on to the details step")
        }

        do {
            phase("Sending the payment details")
            review = try await timed("Sending the card details") {
                try await self.submitDetails(charge, token: token)
            }
        } catch {
            return .neverReachedConfirm(reason: Self.describe(error), fault: Self.fault(of: error))
        }

        // The review step. Everything up to here is reversible and unsent.
        guard review.state == "READY" else {
            let said = review.firstError ?? (review.state.isEmpty ? "no state given" : review.state)
            note(step: "Reaching the review step", isPass: false, detail: said, milliseconds: 0)
            return .neverReachedConfirm(
                reason: "PayWay stopped at the review step (\(said)). Nothing was sent.",
                fault: .external
            )
        }
        note(step: "Reaching the review step", isPass: true, detail: "PayWay answered READY — the details were accepted.", milliseconds: 0)
        note("PayWay accepted the details — ready to confirm (reference \(charge.reference))")

        if stoppingBeforeMoney {
            note(
                step: "Stopping before the money boundary",
                isPass: true,
                detail: "Everything up to the confirmation was proven. The confirmation itself was never called.",
                milliseconds: 0
            )
            return .neverReachedConfirm(
                reason: "Stopped deliberately at the review step. Nothing was sent.",
                fault: .external
            )
        }

        // The confirmation step's own definition. It carries the security
        // check the biller marks optional; reading it first means a refusal
        // over that check can be named exactly rather than guessed at.
        var carriesSecurityCheck = false
        do {
            phase("Reading the confirmation")
            let schema = try await fetchSchema(token: token, form: "confirm-payment-details")
            // Match PayWaySchemaReader: Turnstile / hCaptcha / captcha, not only
            // the literal "recaptcha" string — otherwise CapSolver page fallback
            // opens without expectsSecurityCheck.
            let lowered = schema.lowercased()
            carriesSecurityCheck = PayWaySchemaField.securityCheckTypes
                .contains { lowered.contains($0) }
        } catch {
            // Not fatal on its own — the confirmation can still be attempted —
            // but worth saying, because it changes how a refusal should read.
            note("The confirmation step could not be read first: \(Self.describe(error))")
        }

        // MARK: The money boundary
        //
        // Past this call the payment may exist whatever happens next, so no
        // ending below is allowed to be a tidy failure unless the service
        // itself said it rejected the submission.
        phase("Confirming payment")
        let confirmClock = Stopwatch()
        do {
            let settled = try await submitTransaction(token: token)
            let verdict = Self.verdict(from: settled)
            note(
                step: "Confirming the payment",
                isPass: true,
                detail: "The biller answered: \(settled.transactionStatus ?? settled.state)",
                milliseconds: confirmClock.elapsedMs
            )
            return .reachedVerdict(verdict)
        } catch {
            // Deliberately not recorded as a plain failure. Past this call the
            // payment may exist whatever the answer looked like, so the step
            // says what is actually known rather than implying nothing was sent.
            note(
                step: "Confirming the payment",
                isPass: false,
                detail: "\(Self.describe(error)) — this call is the money boundary, so it is only safe to say nothing was sent when the biller itself refused the submission.",
                milliseconds: confirmClock.elapsedMs
            )
            let verdict = Self.verdictAfterConfirm(error, securityCheck: carriesSecurityCheck)
            if case .failed(let reason) = verdict, reason.contains("security check") {
                refusedOverSecurityCheck = true
            }
            return .reachedVerdict(verdict)
        }
    }

    // MARK: - Step recording

    /// Runs one step, timing it and recording whether it got through.
    ///
    /// Only used before the money boundary, where a thrown error genuinely does
    /// mean the step did not happen. The confirmation records itself.
    private func timed<T>(_ title: String, _ work: () async throws -> T) async throws -> T {
        let clock = Stopwatch()
        do {
            let value = try await work()
            note(step: title, isPass: true, detail: nil, milliseconds: clock.elapsedMs)
            return value
        } catch {
            note(step: title, isPass: false, detail: Self.describe(error), milliseconds: clock.elapsedMs)
            throw error
        }
    }

    private func note(step title: String, isPass: Bool, detail: String?, milliseconds: Int) {
        steps.append(
            WayPaymentStep(title: title, isPass: isPass, detail: detail, milliseconds: milliseconds)
        )
    }

    // MARK: - Troubleshooting

    /// The card used to prove the details endpoint answers.
    ///
    /// The published test number, never a real one. It is submitted only as
    /// far as the details step, which validates and stages a payment — the
    /// transaction call that would actually take money is never made, here or
    /// anywhere in this method.
    private static let checkCardNumber = "4111111111111111"

    /// How slow the biller's first byte has to be before slowness is itself the
    /// fault.
    ///
    /// The page's own scripts give up well before the app's 30-second call
    /// timeout, so a service answering this late is one a person would
    /// experience as broken even though every call eventually succeeds.
    static let slowFirstByteMs = 5_000

    /// Tests each piece of the payment path separately and stops before money.
    ///
    /// Written as one method on the session rather than a separate service
    /// because it has to exercise the *same* plumbing a real payment uses — a
    /// diagnostic that builds its own requests proves only that the diagnostic
    /// works. Every call below goes through the same routed session, the same
    /// headers and the same parsing as a live attempt.
    func troubleshoot(pass passNumber: Int = 1) async -> [PayWayCheck] {
        defer { tearDown() }
        isRecordingExchanges = true
        pass = passNumber
        exchanges = []
        var checks: [PayWayCheck] = []

        func add(
            _ step: PayWayCheckStep,
            _ state: PayWayCheck.State,
            _ detail: String?,
            _ milliseconds: Int,
            errorName: String? = nil,
            notes: [String] = [],
            evidence: [PayWayExchange]? = nil
        ) {
            // Guarded rather than trusted: several endings mark the remaining
            // steps skipped, and a step recorded twice would appear in the
            // report as two contradictory findings.
            guard !checks.contains(where: { $0.step == step }) else { return }
            let check = PayWayCheck(
                step: step,
                state: state,
                detail: detail,
                milliseconds: milliseconds,
                errorName: errorName,
                notes: notes,
                exchanges: evidence ?? recordedExchanges(for: step),
                pass: passNumber
            )
            emit(check)
        }

        /// Files an already-built check.
        func emit(_ check: PayWayCheck) {
            guard !checks.contains(where: { $0.step == check.step }) else { return }
            checks.append(check)
            onCheck?(check)
        }

        /// Everything after a failed step is meaningless, not passing. Marking
        /// them skipped keeps the report honest about what was actually proven.
        ///
        /// Steps answered from the payment history are left alone. They do not
        /// depend on this sequence reaching them — a payment either completed
        /// on this device or it did not — so marking them skipped would throw
        /// away the one finding that survives a failure here.
        func skipEverythingAfter(_ step: PayWayCheckStep, reason: String) {
            let all = PayWayCheckStep.allCases
            guard let index = all.firstIndex(of: step) else { return }
            for later in all[(index + 1)...] where !later.isAnsweredFromHistory {
                add(later, .skipped, reason, 0)
            }
        }

        /// Ends a run the user stopped.
        ///
        /// Checked between steps. Cancellation alone is not enough: the step in
        /// flight fails, is caught, and the next step would quietly build a
        /// fresh session and keep making real calls to the payment endpoint —
        /// Stop would stop nothing but the picture on screen. This marks every
        /// untested step skipped and ends the run at the next boundary.
        func stopNowIfCancelled() -> Bool {
            guard Task.isCancelled else { return false }
            for step in PayWayCheckStep.allCases where !step.isAnsweredFromHistory {
                add(step, .skipped, "The run was stopped before this was tested.", 0)
            }
            return true
        }

        let controller = NetworkController.shared

        // 1. What route this is about to take. No call is made, so it is safe
        // to read first — and every failure below has to be read against it.
        currentStepKey = PayWayCheckStep.routeState.rawValue
        phase("Reading the route")
        var routeNotes: [String] = [
            "mode: \(controller.mode.displayName)",
            "route label: \(controller.preferredLabel)",
            "strict: \(controller.isStrict ? "on" : "off")",
            "gate: \(controller.gate.detail)",
            "dns resolver: \(controller.dnsResolverLabel)",
            "proxy configured: \(controller.webKitProxyConfigurations.isEmpty ? "no" : "yes, 127.0.0.1:\(controller.proxyPort)")",
            "identity: \(identityLabel)",
        ]
        if bypassingRoute {
            add(
                .routeState,
                .skipped,
                "This pass runs on the phone's own network on purpose, so there is no chosen route to judge.",
                0,
                notes: routeNotes
            )
        } else if controller.gate.isBlocked {
            add(
                .routeState,
                .failed,
                "\(controller.mode.displayName) cannot carry traffic right now: \(controller.gate.detail)",
                0,
                errorName: "gateBlocked",
                notes: routeNotes
            )
        } else if controller.isOnFallback {
            let why = controller.fallbackReason ?? "no reason given"
            routeNotes.append("fallback reason: \(why)")
            add(
                .routeState,
                .failed,
                "\(controller.mode.displayName) is not carrying this run — it fell back to the phone's own network (\(why)), so everything below was tested on that network instead.",
                0,
                errorName: "routeFellBack",
                notes: routeNotes
            )
        } else {
            add(
                .routeState,
                .passed,
                "\(controller.preferredLabel) is carrying this run\(controller.isStrict ? ", with Strict on" : "").",
                0,
                notes: routeNotes
            )
        }

        // 2. The name, before anything is connected to. A failure here is
        // resolution alone, which is a different repair from an unreachable
        // address and looks identical without this step.
        if stopNowIfCancelled() { phase(""); return checks }
        currentStepKey = PayWayCheckStep.nameResolves.rawValue
        phase("Resolving the biller's name")
        let host = Self.entryURL.host ?? "www.payway.com.au"
        let dnsClock = Stopwatch()
        var dnsNotes: [String] = ["hostname: \(host)"]
        let resolution: PayWayHostResolution?
        if !bypassingRoute, controller.mode == .encryptedDNS {
            if controller.dnsRotates {
                dnsNotes.append("asked the rotating pool over HTTPS, the way this mode resolves names")
                resolution = await PayWayHostResolver.overRotatingHTTPS(hostname: host)
            } else {
                dnsNotes.append("asked \(controller.dnsResolver.name) over HTTPS, which is the resolver this mode uses")
                resolution = await PayWayHostResolver.overHTTPS(
                    hostname: host,
                    resolver: controller.dnsResolver
                )
            }
        } else {
            if !bypassingRoute, controller.mode.usesLoopbackProxy {
                dnsNotes.append("this mode resolves names at the far end of the proxy, so this is the phone's own resolver as a sanity check rather than the one the payment used")
            }
            resolution = await PayWayHostResolver.system(hostname: host)
        }
        if let resolution {
            dnsNotes.append("addresses: \(resolution.addresses.joined(separator: ", "))")
            add(
                .nameResolves,
                .passed,
                "\(host) resolved to \(resolution.addresses.count) address\(resolution.addresses.count == 1 ? "" : "es") via \(resolution.resolverLabel).",
                resolution.milliseconds,
                notes: dnsNotes
            )
        } else {
            add(
                .nameResolves,
                .failed,
                "\(host) did not resolve to any address.",
                dnsClock.elapsedMs,
                errorName: "nameResolutionFailed",
                notes: dnsNotes
            )
        }

        // 3 and 4. One call answers both: the timing check reads the system's
        // own metrics for the page load rather than making a second request.
        // A diagnostic has no business being the heaviest visitor a payment
        // endpoint has.
        if stopNowIfCancelled() { phase(""); return checks }
        currentStepKey = PayWayCheckStep.pageLoads.rawValue
        phase("Loading the payment address")
        let pageClock = Stopwatch()
        var html = ""
        var pageFailure: String?
        var pageErrorName: String?
        var pageNotes: [String] = ["url: \(Self.entryURL.absoluteString)"]
        do {
            var entry = URLRequest(url: Self.entryURL)
            entry.setValue(Self.htmlAccept, forHTTPHeaderField: "Accept")
            let (data, http) = try await perform(entry, step: "loading the payment address")
            html = String(decoding: data, as: UTF8.self)
            pageNotes.append("status: \(http.statusCode)")
            pageNotes.append("bytes: \(data.count)")
            if http.statusCode != 200 {
                pageFailure = "The address answered \(http.statusCode)."
                pageErrorName = "badStatus(http \(http.statusCode))"
            }
        } catch {
            pageFailure = Self.describe(error)
            pageErrorName = Self.errorName(error)
        }

        let entryCall = exchanges.last { $0.step == PayWayCheckStep.pageLoads.rawValue }
        emit(Self.timingCheck(from: entryCall, pass: passNumber))

        if let pageFailure {
            add(
                .pageLoads,
                .failed,
                pageFailure,
                pageClock.elapsedMs,
                errorName: pageErrorName,
                notes: pageNotes
            )
            skipEverythingAfter(.pageLoads, reason: "The payment address did not load, so nothing past it could be tested.")
            phase("")
            return checks
        }
        add(
            .pageLoads,
            .passed,
            "Answered 200 with \(html.count) characters, as \(identityLabel).",
            pageClock.elapsedMs,
            notes: pageNotes
        )

        // 5. The hidden form the page hands off with.
        if stopNowIfCancelled() { phase(""); return checks }
        currentStepKey = PayWayCheckStep.handoffFound.rawValue
        let handoffClock = Stopwatch()
        let handoffFields = Self.handoffFieldNames(html: html)
        guard let handoff = Self.parseHandoff(html: html, relativeTo: Self.entryURL) else {
            add(
                .handoffFound,
                .failed,
                "The page loaded but carried no handoff form. The biller has changed the page.",
                handoffClock.elapsedMs,
                errorName: "handoffMissing",
                notes: [
                    "fields found on the page: \(handoffFields.isEmpty ? "none" : handoffFields.joined(separator: ", "))",
                    "the page's own markup is in the page-load step's exchange, recorded once rather than copied here",
                ],
                // Deliberately empty. The markup that proves this is the page
                // load's own answer, already in the report under that step;
                // attaching it again would put the largest body in the export
                // in twice for one finding.
                evidence: []
            )
            skipEverythingAfter(.handoffFound, reason: "Without the handoff there is no session to open.")
            phase("")
            return checks
        }
        add(
            .handoffFound,
            .passed,
            "Found the handoff to \(handoff.url.host ?? handoff.url.absoluteString).",
            handoffClock.elapsedMs,
            notes: [
                "action: \(handoff.url.absoluteString)",
                "fields forwarded: \(handoffFields.joined(separator: ", "))",
            ]
        )

        // 6. Forwarding it, and the token that comes back.
        if stopNowIfCancelled() { phase(""); return checks }
        currentStepKey = PayWayCheckStep.scopeOpens.rawValue
        phase("Opening a payment session")
        let scopeClock = Stopwatch()
        let token: String
        do {
            var post = URLRequest(url: handoff.url)
            post.httpMethod = "POST"
            post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            post.setValue(Self.htmlAccept, forHTTPHeaderField: "Accept")
            post.setValue(Self.entryURL.absoluteString, forHTTPHeaderField: "Referer")
            post.setValue(Self.origin, forHTTPHeaderField: "Origin")
            post.httpBody = handoff.body
            let (_, http) = try await perform(post, step: "opening a payment session")
            guard let landed = http.url, let found = Self.scopeToken(from: landed) else {
                add(
                    .scopeOpens,
                    .failed,
                    "The handoff was accepted but did not land on a payment session (answered \(http.statusCode)).",
                    scopeClock.elapsedMs,
                    errorName: "noScopeToken(http \(http.statusCode))",
                    notes: ["landed on: \(http.url?.path ?? "nowhere")"]
                )
                skipEverythingAfter(.scopeOpens, reason: "Without a session token nothing else can be asked.")
                phase("")
                return checks
            }
            token = found
            actionContextId = found
            // The call that opened the session was written down before its
            // answer was read, and that answer is what carries the token.
            rescrubExchanges(token: found)
            add(
                .scopeOpens,
                .passed,
                "A session opened and returned its token.",
                scopeClock.elapsedMs,
                notes: ["token length: \(found.count) characters (the value itself is never exported)"]
            )
        } catch {
            add(
                .scopeOpens,
                .failed,
                Self.describe(error),
                scopeClock.elapsedMs,
                errorName: Self.errorName(error)
            )
            skipEverythingAfter(.scopeOpens, reason: "Without a session token nothing else can be asked.")
            phase("")
            return checks
        }

        // 7. The form's own definition.
        if stopNowIfCancelled() { phase(""); return checks }
        currentStepKey = PayWayCheckStep.formSchema.rawValue
        phase("Reading the form definition")
        let schemaClock = Stopwatch()
        var detailsShape: PayWaySchemaShape?
        do {
            let schema = try await fetchSchema(token: token, form: "payment-details")
            let shape = PayWaySchemaReader.shape(ofJSON: schema)
            detailsShape = shape
            var schemaNotes = [
                "fields named: \(shape.fieldNames.isEmpty ? "none" : shape.fieldNames.joined(separator: ", "))"
            ]
            if !shape.containerNames.isEmpty {
                schemaNotes.append(
                    "sections holding those fields, which are not fields themselves: \(shape.containerNames.joined(separator: ", "))"
                )
            }
            add(
                .formSchema,
                .passed,
                "The service described the form in \(shape.characterCount) characters, naming \(shape.fieldNames.count) field\(shape.fieldNames.count == 1 ? "" : "s") in \(shape.containerNames.count) section\(shape.containerNames.count == 1 ? "" : "s").",
                schemaClock.elapsedMs,
                notes: schemaNotes
            )
        } catch {
            add(
                .formSchema,
                .failed,
                Self.describe(error),
                schemaClock.elapsedMs,
                errorName: Self.errorName(error)
            )
        }

        // 8. What the biller asks for against what the app sends. The failure
        // this catches is a renamed field, which breaks payments while every
        // other step in the sequence keeps passing.
        if stopNowIfCancelled() { phase(""); return checks }
        currentStepKey = PayWayCheckStep.fieldShape.rawValue
        let sent = Self.submittedDetailFields
        if let shape = detailsShape, !shape.isEmpty {
            let known = Set(shape.fieldNames)
            let unknown = sent.filter { !known.contains($0) }
            // Judged against how this app actually fills the form. The biller
            // gates whole sections on the payment option — `payToName` is
            // shown only for PayTo — and comparing against every field of
            // every payment method reported a field required that the app is
            // never asked for, as a warning, every single run.
            let context = PayWaySchemaShape.creditCardContext
            let applicable = shape.fields(filledAs: context)
            let requiredHere = shape.requiredNames(filledAs: context)
            let unsentRequired = requiredHere.filter { !sent.contains($0) }
            let gatedOut = shape.fields.filter { !$0.applies(when: context) }
            var shapeNotes: [String] = [
                "the app sends: \(sent.joined(separator: ", "))",
                "the form names: \(shape.fieldNames.joined(separator: ", "))",
                "the app pays by card, so \(applicable.count) of those \(shape.fields.count) fields apply to it",
            ]
            if !requiredHere.isEmpty {
                shapeNotes.append("the form marks required, for paying by card: \(requiredHere.joined(separator: ", "))")
            }
            for field in gatedOut {
                guard let gate = field.gateLine else { continue }
                shapeNotes.append(
                    "not asked of this app: \(field.name) — the form shows it only when \(gate)"
                )
            }
            if !handoffFields.isEmpty {
                shapeNotes.append("the page's handoff carries: \(handoffFields.joined(separator: ", "))")
            }

            // Only one direction of drift is unambiguous, and only that one
            // fails. A field the app sends that the form no longer names is
            // certainly broken. A field the definition marks required but the
            // app does not send may simply be internal to the biller — the
            // definition is somebody else's private shape, read defensively,
            // and crying wolf every run would make this check worthless.
            if !unsentRequired.isEmpty {
                shapeNotes.append("worth a look: the form marks \(unsentRequired.joined(separator: ", ")) required for paying by card, and the app sends none of them — possibly internal to the biller rather than form fields")
            }

            if unknown.isEmpty {
                add(
                    .fieldShape,
                    .passed,
                    "All \(sent.count) fields the app sends are fields the form still asks for.",
                    0,
                    notes: shapeNotes,
                    evidence: []
                )
            } else {
                add(
                    .fieldShape,
                    .failed,
                    "The app sends \(unknown.joined(separator: ", ")), which the form no longer names — renamed or removed at the biller's end.",
                    0,
                    errorName: "fieldDrift(\(unknown.joined(separator: ",")))",
                    notes: shapeNotes,
                    evidence: []
                )
            }
        } else {
            add(
                .fieldShape,
                .skipped,
                detailsShape == nil
                    ? "The form definition could not be read, so there was nothing to compare against."
                    : "The form definition named no fields, so there was nothing to compare against.",
                0,
                notes: ["the app sends: \(sent.joined(separator: ", "))"],
                evidence: []
            )
        }

        // 9. The details endpoint, with a test card and no confirmation.
        if stopNowIfCancelled() { phase(""); return checks }
        currentStepKey = PayWayCheckStep.detailsAccepted.rawValue
        phase("Testing the card details step")
        let detailsClock = Stopwatch()
        let probeCharge = PayWayCharge(
            brand: "Visa",
            cardNumber: Self.checkCardNumber,
            expiryMonth: "12",
            expiryYear: String(format: "%02d", (Calendar.current.component(.year, from: Date()) + 3) % 100),
            cvn: "123",
            cardholderName: "Route Check",
            amount: "1.00",
            reference: PayWayRunner.makeReference()
        )
        let detailNotes = [
            "card used: the published test number, never a real one",
            "reference: \(probeCharge.reference)",
            "amount asked for: \(probeCharge.amount)",
            "the confirmation call is not made by this check, so nothing was sent",
        ]
        do {
            let review = try await submitDetails(probeCharge, token: token)
            if review.state == "READY" {
                add(
                    .detailsAccepted,
                    .passed,
                    "The step accepted the test details and reached the review stage. The confirmation was never called, so nothing was sent.",
                    detailsClock.elapsedMs,
                    notes: detailNotes + ["scope state: READY"]
                )
            } else {
                let said = review.firstError ?? (review.state.isEmpty ? "no state given" : review.state)
                add(
                    .detailsAccepted,
                    .passed,
                    "The step answered and stopped at \(said). The endpoint is live; the test card not being taken is expected.",
                    detailsClock.elapsedMs,
                    notes: detailNotes + ["scope state: \(review.state.isEmpty ? "none" : review.state)"]
                )
            }
        } catch {
            // A refusal carrying the service's own field complaints is proof
            // the endpoint is live and validating — the opposite of broken.
            if case PayWayDirectError.refused(_, let code, let errors, _) = error, !errors.isEmpty {
                add(
                    .detailsAccepted,
                    .passed,
                    "The step answered \(code) with its own complaints (\(errors.joined(separator: "; "))), so it is live and checking what it is sent.",
                    detailsClock.elapsedMs,
                    notes: detailNotes + ["the biller's complaints: \(errors.joined(separator: " | "))"]
                )
            } else {
                add(
                    .detailsAccepted,
                    .failed,
                    Self.describe(error),
                    detailsClock.elapsedMs,
                    errorName: Self.errorName(error),
                    notes: detailNotes
                )
            }
        }

        // 10 and 11. The confirmation's definition — read, never called.
        if stopNowIfCancelled() { phase(""); return checks }
        currentStepKey = PayWayCheckStep.confirmSchema.rawValue
        phase("Reading the confirmation step")
        let confirmClock = Stopwatch()
        do {
            let schema = try await fetchSchema(token: token, form: "confirm-payment-details")
            let shape = PayWaySchemaReader.shape(ofJSON: schema)
            add(
                .confirmSchema,
                .passed,
                "The confirmation step answered and described itself in \(shape.characterCount) characters.",
                confirmClock.elapsedMs
            )
            let enforced = shape.requiredSecurityCheckFields
            let optional = shape.optionalSecurityCheckFields
            let anyCheck = shape.securityCheckFields
            var confirmNotes = [
                "fields named: \(shape.fieldNames.isEmpty ? "none" : shape.fieldNames.joined(separator: ", "))",
                "robot check fields listed: \(anyCheck.isEmpty ? "none" : anyCheck.joined(separator: ", "))",
                "marked required by the form: \(enforced.isEmpty ? "no" : enforced.joined(separator: ", "))",
            ]
            if !shape.containerNames.isEmpty {
                confirmNotes.append(
                    "sections holding those fields, which are not fields themselves: \(shape.containerNames.joined(separator: ", "))"
                )
            }
            if !shape.requiredNames.isEmpty {
                confirmNotes.append("the step marks required: \(shape.requiredNames.joined(separator: ", "))")
            }
            if !optional.isEmpty {
                // The single most important note in this report. `required:
                // false` is the biller describing their own form validation.
                // It is not a statement about what their server does with a
                // transaction call carrying no verification token — and this
                // app's confirmation call sends exactly that: an empty body.
                confirmNotes.append(
                    "\(optional.joined(separator: ", ")) is marked optional by the form, which governs the biller's own validation only — it is not evidence their server will accept a confirmation with no verification token"
                )
                confirmNotes.append(
                    "this app's confirmation call sends an empty body and no token, so an enforced-but-optional robot check would look exactly like a payment that goes unclear after every check passes"
                )
            }
            if shape.hasUnaccountedSecurityCheck {
                confirmNotes.append(
                    "the definition mentions a robot check that could not be pinned to a named field — read the confirmation's own answer in the data below rather than trusting this count"
                )
            }
            add(
                .confirmFields,
                enforced.isEmpty ? .passed : .failed,
                enforced.isEmpty
                    ? Self.confirmFieldsDetail(fieldCount: shape.fieldNames.count, optional: optional, unaccounted: shape.hasUnaccountedSecurityCheck)
                    : "The confirmation *requires* a robot check (\(enforced.joined(separator: ", "))), which the app cannot answer. A payment would be refused at the last step.",
                0,
                errorName: enforced.isEmpty ? nil : "securityCheckRequired",
                notes: confirmNotes,
                evidence: []
            )
        } catch {
            add(
                .confirmSchema,
                .failed,
                Self.describe(error),
                confirmClock.elapsedMs,
                errorName: Self.errorName(error)
            )
            add(
                .confirmFields,
                .skipped,
                "The confirmation step could not be read, so what it expects is unknown.",
                0,
                evidence: []
            )
        }

        phase("")
        return checks
    }

    /// What the confirmation-fields check says when nothing is outright
    /// required.
    ///
    /// Deliberately never the words "and no robot check" unless one genuinely
    /// could not be found. A listed check is stated plainly, along with the
    /// fact that the biller calling it optional settles nothing about their
    /// server.
    nonisolated static func confirmFieldsDetail(
        fieldCount: Int,
        optional: [String],
        unaccounted: Bool
    ) -> String {
        let fields = "The confirmation lists \(fieldCount) field\(fieldCount == 1 ? "" : "s")"
        if !optional.isEmpty {
            return "\(fields), including a robot check (\(optional.joined(separator: ", "))) the form marks optional. That flag is the biller's own form validation, not proof their server will take a confirmation without it."
        }
        if unaccounted {
            return "\(fields). A robot check is mentioned in the definition but could not be pinned to a field, so this cannot be read as 'no robot check'."
        }
        return "\(fields) and no robot check anywhere in the definition."
    }

    /// The timing check, answered from the page load's own metrics.
    ///
    /// A separate call purely to time the biller would make the diagnostic the
    /// heaviest visitor a payment endpoint has, so this reads what the system
    /// already measured for the call the sequence had to make anyway.
    /// A call that never arrived is not a timing failure. The step that made
    /// the call owns that failure and names a suspect worth acting on; timing
    /// would only report the same cause a second time, ahead of it in the list,
    /// under the wrong suspect — and drag a second off-route comparison behind
    /// it for a question already being asked.
    nonisolated static func timingCheck(from call: PayWayExchange?, pass: Int) -> PayWayCheck {
        guard let call else {
            return PayWayCheck(
                step: .answerTiming,
                state: .skipped,
                detail: "No call to the biller completed, so there was nothing to time. The payment address step says why.",
                milliseconds: 0,
                pass: pass
            )
        }

        // The exchange itself is deliberately not attached: these figures come
        // from the page load's own call, which is already in the report in full
        // under that step. Copying it here would put the largest body in the
        // export in twice.
        var notes = [
            "breakdown: \(call.timing.line)",
            "measured from the payment address step's own call, not a second one",
        ]
        if !call.connectionLine.isEmpty {
            notes.append("connection: \(call.connectionLine)")
        }

        if let transportError = call.transportError {
            notes.append("transport error: \(transportError)")
            return PayWayCheck(
                step: .answerTiming,
                state: .skipped,
                detail: "The call never completed, so there is no first byte to time (\(call.timing.line)). The payment address step says why.",
                milliseconds: call.timing.totalMs,
                notes: notes,
                pass: pass
            )
        }

        if let firstByte = call.timing.firstByteMs, firstByte > slowFirstByteMs {
            return PayWayCheck(
                step: .answerTiming,
                state: .failed,
                detail: "The biller took \(firstByte)ms to say its first word — slow enough that the page's own scripts give up (\(call.timing.line)).",
                milliseconds: call.timing.totalMs,
                errorName: "slowFirstByte(\(firstByte)ms)",
                notes: notes,
                pass: pass
            )
        }

        return PayWayCheck(
            step: .answerTiming,
            state: .passed,
            detail: call.timing.line + ".",
            milliseconds: call.timing.totalMs,
            notes: notes,
            pass: pass
        )
    }

    // MARK: - The sequence

    /// The handoff, its redirect, and the scope token it lands on.
    private func openScope() async throws -> String {
        var entry = URLRequest(url: Self.entryURL)
        entry.setValue(Self.htmlAccept, forHTTPHeaderField: "Accept")
        let (entryData, entryHTTP) = try await perform(entry, step: "opening the biller link")
        guard entryHTTP.statusCode == 200 else {
            throw PayWayDirectError.refused(
                step: "opening the biller link",
                code: entryHTTP.statusCode,
                errors: [],
                snippet: Self.snippet(entryData)
            )
        }

        let html = String(decoding: entryData, as: UTF8.self)
        guard let handoff = Self.parseHandoff(html: html, relativeTo: Self.entryURL) else {
            throw PayWayDirectError.handoffMissing
        }

        // The redirect is followed for us, so this one call also fetches the
        // shell and settles the session cookies — exactly what a browser does.
        var post = URLRequest(url: handoff.url)
        post.httpMethod = "POST"
        post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        post.setValue(Self.htmlAccept, forHTTPHeaderField: "Accept")
        post.setValue(Self.entryURL.absoluteString, forHTTPHeaderField: "Referer")
        post.setValue(Self.origin, forHTTPHeaderField: "Origin")
        post.httpBody = handoff.body

        let (_, handoffHTTP) = try await perform(post, step: "following the sign-in handoff")
        guard let landed = handoffHTTP.url, let token = Self.scopeToken(from: landed) else {
            throw PayWayDirectError.noScopeToken
        }
        actionContextId = token
        return token
    }

    /// One of the service's form definitions, as raw JSON.
    private func fetchSchema(token: String, form: String) async throws -> String {
        let step = "reading the \(form) definition"
        let request = try restRequest(
            path: "hpp/schema/\(token)/\(form)",
            method: "GET",
            body: nil,
            token: token
        )
        let (data, http) = try await perform(request, step: step)
        guard http.statusCode == 200 else {
            throw PayWayDirectError.refused(
                step: step,
                code: http.statusCode,
                errors: PayWayScope.parse(data).errors,
                snippet: Self.snippet(data)
            )
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Exactly what the app puts on the details form, in order.
    ///
    /// One place on purpose: the field comparison check reads the same list the
    /// submission is built from, so a name changed here cannot pass a check
    /// that is supposed to catch names changing.
    nonisolated static func detailFields(_ charge: PayWayCharge) -> [(String, String)] {
        [
            ("paymentReference", charge.reference),
            ("paymentAmount", charge.amount),
            ("paymentOption", "CREDIT_CARD"),
            ("cardholderName", charge.cardholderName),
            ("cardNumber", charge.cardNumber),
            ("expiryDateMonth", charge.expiryMonth),
            ("expiryDateYear", charge.expiryYear),
            ("cvn", charge.cvn),
        ]
    }

    /// The names of the fields the app sends, without any card data attached.
    nonisolated static var submittedDetailFields: [String] {
        detailFields(
            PayWayCharge(
                brand: "",
                cardNumber: "",
                expiryMonth: "",
                expiryYear: "",
                cvn: "",
                cardholderName: "",
                amount: "",
                reference: ""
            )
        ).map { $0.0 }
    }

    /// The details submission. Answers `READY` when the review step is reached.
    private func submitDetails(_ charge: PayWayCharge, token: String) async throws -> PayWayScope {
        let step = "sending the payment details"
        let body = Self.formEncoded(Self.detailFields(charge))
        let request = try restRequest(
            path: "hpp/scopes/\(token)/payment-details",
            method: "POST",
            body: body,
            token: token
        )
        let (data, http) = try await perform(request, step: step)
        let scope = PayWayScope.parse(data)
        guard (200...299).contains(http.statusCode) else {
            throw PayWayDirectError.refused(
                step: step,
                code: http.statusCode,
                errors: scope.errors,
                snippet: Self.snippet(data)
            )
        }
        return scope
    }

    /// The confirmation. The only call in the app that can move money.
    private func submitTransaction(token: String) async throws -> PayWayScope {
        let step = "confirming the payment"
        let request = try restRequest(
            path: "hpp/scopes/\(token)/transactions",
            method: "POST",
            body: Data(),
            token: token,
            refererPath: "/hpp/confirm-payment-details"
        )
        let (data, http) = try await perform(request, step: step)
        let scope = PayWayScope.parse(data)
        guard (200...299).contains(http.statusCode) else {
            throw PayWayDirectError.refused(
                step: step,
                code: http.statusCode,
                errors: scope.errors,
                snippet: Self.snippet(data)
            )
        }
        return scope
    }

    // MARK: - Verdicts

    /// What a settled scope means.
    ///
    /// Only the biller's own words are trusted. Anything this cannot read
    /// confidently becomes `undetermined`, because the one answer a payment
    /// must never invent is "declined" when the money actually moved.
    nonisolated static func verdict(from scope: PayWayScope) -> PayWayPaymentOutcome {
        switch scope.transactionStatus {
        case "APPROVED":
            return .paid(receiptLine: scope.receiptLine)
        case "DECLINED":
            return .declined(reason: scope.responseText ?? "The bank declined the payment.")
        case "SUSPENDED":
            // The biller's own wording for a payment held for review. It is
            // neither taken nor refused yet, which is exactly "unclear".
            return .undetermined
        default:
            break
        }

        // No transaction status, but a completed scope with a summary code:
        // "0" is the biller's approval code.
        if scope.state == "COMPLETE", let code = scope.summaryCode {
            return code == "0"
                ? .paid(receiptLine: scope.receiptLine)
                : .declined(reason: scope.responseText ?? "The bank declined the payment (code \(code)).")
        }

        return .undetermined
    }

    /// What a failure of the confirmation call itself means.
    ///
    /// The service validates a submission before acting on it, so an answer
    /// carrying field-level complaints is one where nothing was transacted.
    /// Every other failure past this point is unclear by definition: the
    /// request may have been received and acted on before the answer was lost.
    nonisolated static func verdictAfterConfirm(
        _ error: Error,
        securityCheck: Bool
    ) -> PayWayPaymentOutcome {
        guard case PayWayDirectError.refused(_, _, let errors, _) = error, !errors.isEmpty else {
            return .undetermined
        }
        let said = errors.joined(separator: "; ")
        if securityCheck, Self.mentionsSecurityCheck(said) {
            return .failed(
                reason: "PayWay enforced its security check at the confirmation step, so nothing was sent: \(said)"
            )
        }
        return .failed(reason: "PayWay refused the confirmation before taking the payment: \(said)")
    }

    nonisolated private static func mentionsSecurityCheck(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return ["recaptcha", "captcha", "verification", "robot", "security check"]
            .contains { lowered.contains($0) }
    }

    // MARK: - Requests

    private static let htmlAccept =
        "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"

    /// A REST call addressed the way the page's own bundle addresses it.
    ///
    /// `Content-Type` describes a body, so it is only set when there is one.
    /// Sending it on a bodiless call is not harmless decoration here — the
    /// service reads it as a claim that content follows and refuses the whole
    /// call with `415 Unsupported Media Type`, saying so in as many words:
    /// *"A GET request is not allowed to have content. A Content-Type header
    /// was sent in the request."* That refusal is what broke the form
    /// definition step, and through it the field comparison that depends on it.
    private func restRequest(
        path: String,
        method: String,
        body: Data?,
        token: String,
        refererPath: String? = nil
    ) throws -> URLRequest {
        guard let url = URL(string: "\(Self.restRoot)/\(path)") else {
            throw PayWayDirectError.unreadable(step: path)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        // The headers the bundle sets on every call it makes. `X-Requested-With`
        // is what the service checks for; without it the answer is
        // `invalidCsrfHeader` and nothing else happens.
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if Self.carriesContent(method: method, body: body) {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        let referer = refererPath ?? "/hpp/enter-payment-details/\(token)"
        request.setValue("\(Self.origin)\(referer)", forHTTPHeaderField: "Referer")
        return request
    }

    /// Whether a call is sending content, and so should describe its type.
    ///
    /// A method that cannot carry a body never describes one, whatever it was
    /// handed. The confirmation posts an empty body deliberately — a POST with
    /// nothing in it is still a submission and the service expects it typed —
    /// so emptiness alone is not the test.
    nonisolated private static func carriesContent(method: String, body: Data?) -> Bool {
        let bodiless: Set<String> = ["GET", "HEAD", "DELETE", "OPTIONS", "TRACE"]
        guard !bodiless.contains(method.uppercased()) else { return false }
        return body != nil
    }

    private func perform(
        _ request: URLRequest,
        step: String
    ) async throws -> (Data, HTTPURLResponse) {
        let session = try await routedSession()
        // Only attached when a diagnostic is recording. A payment has no use
        // for the system's timing breakdown and no reason to pay for it.
        let metrics = isRecordingExchanges ? PayWayCallMetrics() : nil
        let clock = Stopwatch()
        do {
            let (data, response) = try await session.data(for: request, delegate: metrics)
            guard let http = response as? HTTPURLResponse else {
                record(
                    request,
                    data: data,
                    http: nil,
                    facts: metrics?.facts,
                    totalMs: clock.elapsedMs,
                    transportError: "the answer was not an HTTP response"
                )
                throw PayWayDirectError.unreadable(step: step)
            }
            record(
                request,
                data: data,
                http: http,
                facts: metrics?.facts,
                totalMs: clock.elapsedMs,
                transportError: nil
            )
            return (data, http)
        } catch let error as PayWayDirectError {
            throw error
        } catch {
            record(
                request,
                data: nil,
                http: nil,
                facts: metrics?.facts,
                totalMs: clock.elapsedMs,
                transportError: error.localizedDescription
            )
            throw PayWayDirectError.transport(step: step, detail: error.localizedDescription)
        }
    }

    // MARK: - Recording

    /// Writes down one call, whole.
    ///
    /// Card data included. A report whose purpose is showing what was sent to
    /// the biller is worthless if it hides the field that was refused, and
    /// these are the user's own cards on the user's own phone. Only the live
    /// session token is folded away, because an exported token is a session
    /// someone else could resume.
    private func record(
        _ request: URLRequest,
        data: Data?,
        http: HTTPURLResponse?,
        facts: PayWayCallFacts?,
        totalMs: Int,
        transportError: String?
    ) {
        guard isRecordingExchanges else { return }
        let token = actionContextId
        var requestHeaders = sessionHeaders
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            requestHeaders[name] = value
        }
        let measured = facts ?? .none
        let body = request.httpBody.flatMap { raw -> String? in
            raw.isEmpty ? nil : String(decoding: raw, as: UTF8.self)
        }

        exchanges.append(
            PayWayExchange(
                step: currentStepKey,
                routeLabel: routeLabel,
                pass: pass,
                method: request.httpMethod ?? "GET",
                url: PayWayRedaction.foldToken(in: request.url?.absoluteString ?? "", token: token),
                requestHeaders: PayWayRedaction.headers(requestHeaders, token: token),
                requestBody: body.map { PayWayRedaction.foldToken(in: $0, token: token) },
                status: http?.statusCode,
                responseHeaders: PayWayRedaction.headers(Self.headerDictionary(http), token: token),
                responseBody: data.map {
                    PayWayRedaction.foldToken(in: String(decoding: $0, as: UTF8.self), token: token)
                },
                responseBytes: data?.count ?? 0,
                timing: measured.timing(totalMs: totalMs),
                protocolName: measured.protocolName,
                remoteAddress: measured.remoteAddress,
                viaProxy: measured.viaProxy,
                reusedConnection: measured.reusedConnection,
                transportError: transportError
            )
        )
    }

    /// Re-scrubs everything recorded so far with a token that has only just
    /// become known.
    ///
    /// The call that opens the session is recorded before its answer has been
    /// read, and that answer is the thing that contains the token. Without this
    /// the one exchange most worth exporting would be the one carrying a live
    /// session token.
    private func rescrubExchanges(token: String) {
        guard isRecordingExchanges else { return }
        exchanges = exchanges.map { $0.rescrubbed(token: token) }
    }

    /// The calls belonging to one check.
    private func recordedExchanges(for step: PayWayCheckStep) -> [PayWayExchange] {
        exchanges.filter { $0.step == step.rawValue }
    }

    private nonisolated static func headerDictionary(_ http: HTTPURLResponse?) -> [String: String] {
        guard let http else { return [:] }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            guard let name = key as? String else { continue }
            headers[name] = String(describing: value)
        }
        return headers
    }

    /// The one session this attempt uses, carried by whatever route the app is
    /// set to and holding its cookies in memory only.
    ///
    /// Reused across REST steps until `NetworkController.routeGeneration`
    /// changes (fallback / heal / port rebind). Then the session is rebuilt
    /// with the same cookie jar so Confirm never rides a stale proxy port.
    private func routedSession() async throws -> URLSession {
        if let session {
            if bypassingRoute
                || configuredRouteGeneration == NetworkController.shared.routeGeneration {
                return session
            }
            // Route flipped under us — retire the pinned session and rebuild.
            // Cookies stay in `cookieStorage`; in-flight tasks are cancelled
            // the same way `tearDown` does (without clearing the jar).
            self.session = nil
            session.getAllTasks { tasks in
                for task in tasks { task.cancel() }
            }
        }

        // The comparison pass is defined by not authorizing: asking the route
        // for permission and then ignoring it would be worse than not asking.
        if !bypassingRoute {
            do {
                try await NetworkController.shared.authorizeTraffic()
            } catch {
                throw PayWayDirectError.routeRefused(error.localizedDescription)
            }
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = Self.callTimeout
        config.timeoutIntervalForResource = 90
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        config.httpCookieStorage = cookieStorage
        // The same route every other session in the app takes. A payment must
        // never quietly use the phone's own network when the mode says
        // otherwise — which is exactly why the one place that does is named
        // `bypassingRoute` and can never carry a real card.
        config.proxyConfigurations = bypassingRoute
            ? []
            : NetworkController.shared.webKitProxyConfigurations.map { $0 }
        let headers = [
            "User-Agent": identity.userAgent,
            "Accept-Language": "en-AU,en;q=0.9",
        ]
        config.httpAdditionalHeaders = headers
        sessionHeaders = headers

        let session = URLSession(configuration: config)
        self.session = session
        configuredRouteGeneration = NetworkController.shared.routeGeneration
        return session
    }

    // MARK: - Parsing

    /// Pulls the self-submitting handoff form out of the biller's entry page.
    nonisolated static func parseHandoff(
        html: String,
        relativeTo base: URL
    ) -> (url: URL, body: Data)? {
        guard let action = firstMatch(in: html, pattern: "<form[^>]+action=\"([^\"]+)\""),
              let url = URL(string: action, relativeTo: base)?.absoluteURL else {
            return nil
        }

        var fields: [(String, String)] = []
        let pattern = "<input[^>]*name=\"([^\"]+)\"[^>]*value=\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        for match in regex.matches(in: html, range: range) {
            guard match.numberOfRanges == 3,
                  let nameRange = Range(match.range(at: 1), in: html),
                  let valueRange = Range(match.range(at: 2), in: html) else { continue }
            fields.append((String(html[nameRange]), String(html[valueRange])))
        }
        guard !fields.isEmpty else { return nil }
        return (url, formEncoded(fields))
    }

    /// Every field name the biller's entry page carries, whether or not the
    /// handoff itself could be built.
    ///
    /// Separate from `parseHandoff` on purpose: when the handoff cannot be
    /// built at all, the names that *were* on the page are the most useful
    /// thing the report can carry — they are what the biller changed it to.
    nonisolated static func handoffFieldNames(html: String) -> [String] {
        let pattern = "<input[^>]*name=\"([^\"]+)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return []
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        var names: [String] = []
        for match in regex.matches(in: html, range: range) {
            guard match.numberOfRanges == 2,
                  let nameRange = Range(match.range(at: 1), in: html) else { continue }
            let name = String(html[nameRange])
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// The scope token out of `/hpp/enter-payment-details/{token}`.
    nonisolated static func scopeToken(from url: URL) -> String? {
        let parts = url.path.split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(of: "enter-payment-details"),
              index + 1 < parts.count else { return nil }
        let token = parts[index + 1]
        return token.isEmpty ? nil : token
    }

    nonisolated static func formEncoded(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = fields.map { name, value in
            let n = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(n)=\(v)"
        }
        return Data(encoded.joined(separator: "&").utf8)
    }

    private nonisolated static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(
                in: text,
                range: NSRange(text.startIndex..<text.endIndex, in: text)
              ),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// A short, safe excerpt of a body, for a log line.
    private nonisolated static func snippet(_ data: Data) -> String {
        let text = String(decoding: data.prefix(400), as: UTF8.self)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "no body" : text
    }

    /// The exact internal name of a failure, for a report a tool has to read.
    ///
    /// Kept beside the plain wording rather than instead of it: prose is what a
    /// person needs and the case name is what a repair can match on, and
    /// neither substitutes for the other.
    nonisolated static func errorName(_ error: Error) -> String {
        guard let direct = error as? PayWayDirectError else {
            return "unexpected(\(type(of: error)))"
        }
        switch direct {
        case .routeRefused:
            return "routeRefused"
        case .transport(let step, _):
            return "transport(\(step))"
        case .refused(let step, let code, _, _):
            return "refused(\(step), http \(code))"
        case .unreadable(let step):
            return "unreadable(\(step))"
        case .handoffMissing:
            return "handoffMissing"
        case .noScopeToken:
            return "noScopeToken"
        }
    }

    /// Whose mistake a failure was, so a backup route is only used when a
    /// backup is the right answer.
    ///
    /// Read from the service's own answer rather than guessed at. The refusals
    /// that mean *the app addressed this wrongly* are the 4xx family that
    /// describe the request itself — an unsupported media type, a malformed
    /// request, a header the service checks for and did not get. None of those
    /// change if the same call is made again down a different road, so the page
    /// must not be allowed to paper over them.
    nonisolated static func fault(of error: Error) -> PayWayFault {
        guard let direct = error as? PayWayDirectError else { return .external }
        switch direct {
        case .refused(_, let code, let errors, let snippet):
            if Self.appFaultStatusCodes.contains(code) { return .app }
            let said = (errors + [snippet]).joined(separator: " ").lowercased()
            return Self.appFaultPhrases.contains(where: said.contains) ? .app : .external
        case .routeRefused, .transport, .unreadable, .handoffMissing, .noScopeToken:
            // A route that will not carry the call, a call that never
            // completed, an answer that could not be read, a page whose shape
            // moved: every one of these is the world outside the app.
            return .external
        }
    }

    /// Statuses that mean the request itself was wrong.
    ///
    /// 415 is the one that started this: the service answers it when a bodiless
    /// call announces a content type, and no amount of retrying or rerouting
    /// makes a wrong header right.
    private static let appFaultStatusCodes: Set<Int> = [400, 405, 411, 415, 431]

    /// What the service says when the app addressed it wrongly.
    private static let appFaultPhrases: [String] = [
        "not allowed to have content",
        "unsupported media type",
        "invalidcsrfheader",
        "method not allowed",
    ]

    /// Plain wording for a failure, for the run log.
    nonisolated static func describe(_ error: Error) -> String {
        guard let direct = error as? PayWayDirectError else {
            return "the payment route failed: \(error.localizedDescription)"
        }
        switch direct {
        case .routeRefused(let detail):
            return "the connection route would not carry the payment (\(detail))"
        case .transport(let step, let detail):
            return "\(step) did not complete (\(detail))"
        case .refused(let step, let code, let errors, let snippet):
            let said = errors.isEmpty ? snippet : errors.joined(separator: "; ")
            return "PayWay refused \(step) with HTTP \(code): \(said)"
        case .unreadable(let step):
            return "\(step) returned something that could not be read"
        case .handoffMissing:
            return "the biller link did not return its sign-in handoff form"
        case .noScopeToken:
            return "the sign-in handoff did not open a payment session"
        }
    }

    // MARK: - Teardown

    /// Ends the session and drops everything it held.
    ///
    /// The session is ephemeral, so its cookies and cache live only in memory
    /// and go with it. Dropping the reference is what ends it: a payment
    /// session must not outlive the payment, and the next attempt builds a
    /// fresh one.
    ///
    /// Its traffic is cancelled rather than the session invalidated. `perform`
    /// takes this session and then suspends, so tearing down inside that
    /// window would make the step in progress raise an Objective-C exception
    /// that Swift cannot catch, killing the app instead of failing the payment.
    func tearDown() {
        let retired = session
        session = nil
        configuredRouteGeneration = 0
        retired?.getAllTasks { tasks in
            for task in tasks { task.cancel() }
        }
    }

    private func phase(_ text: String) { onPhase?(text) }
    private func note(_ text: String) { onNote?(text) }
}
