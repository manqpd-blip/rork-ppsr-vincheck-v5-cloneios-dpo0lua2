import Foundation

/// Who is at fault when a check fails.
///
/// Named in plain words because the whole point of splitting the payment path
/// this finely is to hand the failure to whoever can fix it. "The payment
/// didn't work" belongs to nobody; "the biller's service refused the session"
/// belongs to the biller, and "the route would not carry it" belongs here.
nonisolated enum PayWaySuspect: String, Sendable, Codable, CaseIterable {
    case route
    case billerPage
    case billerService
    case app

    var label: String {
        switch self {
        case .route: "the network route"
        case .billerPage: "the biller's page"
        case .billerService: "the biller's service"
        case .app: "this app"
        }
    }

    /// What to do about it, in one line.
    var nextAction: String {
        switch self {
        case .route:
            "Try the same run on Direct. If it passes there, the route is the fault and the mode or its proxy needs attention."
        case .billerPage:
            "The biller changed their page. The part of the app that reads it has to be re-read against the live page."
        case .billerService:
            "The biller's own service answered badly. Check whether it is down for everyone before changing anything here."
        case .app:
            "The fault is inside the app, at the place named beside the step."
        }
    }
}

/// The pieces of the payment path, tested one at a time.
///
/// Split this finely on purpose. "The payment didn't work" is not a diagnosis;
/// "the page loads, the handoff is there, but the session will not open" is.
/// Each case is a boundary where the cause changes hands — the biller's page,
/// the biller's service, the network, or this app.
///
/// Declaration order is the order the list is shown in, which is not always the
/// order the checks are produced in: the timing figures come out of the page
/// load's own metrics, so that call is made once and answers two checks.
nonisolated enum PayWayCheckStep: String, CaseIterable, Sendable, Codable, Identifiable {
    case routeState
    case nameResolves
    case answerTiming
    case pageLoads
    case handoffFound
    case scopeOpens
    case formSchema
    case fieldShape
    case detailsAccepted
    case confirmSchema
    case confirmFields
    case completionProven

    var id: String { rawValue }

    var title: String {
        switch self {
        case .routeState: "The route it will use"
        case .nameResolves: "The biller's name resolves"
        case .answerTiming: "The biller answers quickly enough"
        case .pageLoads: "The payment address loads"
        case .handoffFound: "The page carries its handoff"
        case .scopeOpens: "A payment session opens"
        case .formSchema: "The form describes itself"
        case .fieldShape: "The form's fields match what the app sends"
        case .detailsAccepted: "The card details step answers"
        case .confirmSchema: "The confirmation step is reachable"
        case .confirmFields: "The confirmation lists what it expects"
        case .completionProven: "A payment has actually completed"
        }
    }

    var proves: String {
        switch self {
        case .routeState:
            "Which route the payment is about to take, and whether it is the one that was chosen. A run that quietly went out on the phone's own network proves nothing about the route it was meant to test."
        case .nameResolves:
            "The biller's address turns into a real destination, and which resolver said so. A failure here is name resolution alone — nothing has been connected to yet."
        case .answerTiming:
            "How long the biller took to connect and to say its first word. Separates a service that is slow from one that is broken, which look identical from the outside."
        case .pageLoads:
            "The biller's address is reachable on the route the app is set to. A failure here is network or biller downtime, not the app."
        case .handoffFound:
            "The page still contains the hidden sign-in form the app forwards. A failure here means the biller redesigned the page."
        case .scopeOpens:
            "Forwarding that form lands on a real payment session with a token. This is the step that proves the app is being treated as a browser."
        case .formSchema:
            "The service will describe the payment form to this session — proof the session is live and the required header is accepted."
        case .fieldShape:
            "Every field the app puts a value in is a field the biller still asks for. This is the check that catches a renamed field, which breaks payments while every other step keeps passing."
        case .detailsAccepted:
            "The card details endpoint answers a submission. A test card is used, and the confirmation is never called."
        case .confirmSchema:
            "The confirmation step can be read and says what it expects. This is the last thing before money would move."
        case .confirmFields:
            "Exactly which fields the confirmation asks for, by name, including whether it now demands a security check the app cannot answer."
        case .completionProven:
            "That a payment on this device has actually reached a definite answer from the bank — paid or declined, either proves the whole path. Every check above it stops before the money boundary on purpose, so without this one nothing has demonstrated that a payment can finish at all."
        }
    }

    /// Who to suspect first when this step fails.
    var suspect: PayWaySuspect {
        switch self {
        case .routeState: .route
        case .nameResolves: .route
        case .answerTiming: .billerService
        case .pageLoads: .route
        case .handoffFound: .billerPage
        case .scopeOpens: .billerService
        case .formSchema: .billerService
        case .fieldShape: .billerService
        case .detailsAccepted: .billerService
        case .confirmSchema: .billerService
        case .confirmFields: .billerService
        case .completionProven: .billerService
        }
    }

    /// The part of the app that owns this step, so a repair starts in one place
    /// instead of a search.
    var owner: String {
        switch self {
        case .routeState: "NetworkController.publishTransport / enterFallback"
        case .nameResolves: "DoHWireResolver.resolve, LoopbackSocksProxy name resolution"
        case .answerTiming: "PayWayDirectSession.perform (URLSession task metrics)"
        case .pageLoads: "PayWayDirectSession.entryURL, PayWayWebSession.paymentPageURL"
        case .handoffFound: "PayWayDirectSession.parseHandoff(html:relativeTo:)"
        case .scopeOpens: "PayWayDirectSession.openScope / scopeToken(from:)"
        case .formSchema: "PayWayDirectSession.fetchSchema(token:form:)"
        case .fieldShape: "PayWayDirectSession.submittedDetailFields / submitDetails"
        case .detailsAccepted: "PayWayDirectSession.submitDetails(_:token:)"
        case .confirmSchema: "PayWayDirectSession.fetchSchema(token:\"confirm-payment-details\")"
        case .confirmFields: "PayWayDirectSession.schemaFieldNames(in:)"
        case .completionProven: "WayCompletionProof.read(from:) / PayWayDirectSession.submitTransaction(token:)"
        }
    }

    /// True when this step is answered from the record rather than by calling
    /// the biller.
    ///
    /// It matters in three places: the off-route comparison must not re-run it
    /// (there is no network question to ask), a stopped run has not "failed to
    /// reach" it, and the two-pass merge must not treat one pass's reading as
    /// disagreeing with the other's.
    var isAnsweredFromHistory: Bool { self == .completionProven }
}

/// What the same check said when it was re-run off the chosen route.
///
/// The one comparison that separates "my route is broken" from "the biller is
/// broken", which otherwise takes a manual experiment and a guess.
nonisolated struct PayWayBypassResult: Sendable, Codable, Equatable {
    nonisolated enum Verdict: String, Sendable, Codable {
        /// Passed on the phone's own network — so the route is the fault.
        case passedOffRoute
        /// Failed there too — so the route is not the fault.
        case failedOffRoute
        /// Never asked, and why.
        case notRun
    }

    let verdict: Verdict
    let detail: String
    let milliseconds: Int

    /// The plain sentence the report uses.
    var line: String {
        switch verdict {
        case .passedOffRoute:
            "On the phone's own network this step passed (\(milliseconds)ms), so the route is the fault, not the biller."
        case .failedOffRoute:
            "On the phone's own network this step failed too (\(detail)), so the route is not the fault."
        case .notRun:
            detail
        }
    }
}

/// How this check compares with the last time it was run.
nonisolated struct PayWayCheckChange: Sendable, Codable, Equatable {
    let previousState: PayWayCheck.State
    let previousRunAt: Date
    /// The last run in which this check passed, if it ever did.
    let lastPassedAt: Date?

    /// True when a check that used to pass has stopped passing. Usually the
    /// whole diagnosis.
    var isRegression: Bool { previousState == .passed }

    var line: String {
        let when = previousRunAt.formatted(DateFormatting.exportDateTime)
        if isRegression {
            let lastGood = lastPassedAt?.formatted(DateFormatting.exportDateTime) ?? when
            return "This was passing as recently as \(lastGood)."
        }
        return "Last run (\(when)) this was \(previousState.exportMark)."
    }
}

/// One finished check.
nonisolated struct PayWayCheck: Identifiable, Sendable, Codable, Equatable {
    nonisolated enum State: String, Sendable, Codable {
        case passed
        case failed
        /// Not run, because something earlier made it meaningless.
        case skipped
        /// The two passes disagreed. Neither a clean pass nor a clean failure,
        /// and a different repair from either.
        case unreliable
        /// Nothing has demonstrated this, and nothing has contradicted it
        /// either.
        ///
        /// Its own state because the alternatives both lie. Calling it passed
        /// is what produced "all 11 checks passed" for a payment path that had
        /// never completed a payment; calling it failed would claim a fault
        /// that has not been shown. It is a gap in the evidence, and the report
        /// says so in those words.
        case unproven

        var isPass: Bool { self == .passed }
        var isFailure: Bool { self == .failed }
        var isSkip: Bool { self == .skipped }
        var isUnreliable: Bool { self == .unreliable }
        var isUnproven: Bool { self == .unproven }

        /// The four-letter mark used in the export, so columns line up.
        var exportMark: String {
            switch self {
            case .passed: "PASS"
            case .failed: "FAIL"
            case .skipped: "SKIP"
            case .unreliable: "FLAK"
            case .unproven: "????"
            }
        }
    }

    let id: String
    let step: PayWayCheckStep
    let state: State
    /// What the service actually said, in plain words.
    let detail: String?
    let milliseconds: Int
    /// The exact internal name of the failure — `refused`, `transport`,
    /// `handoffMissing` — rather than the friendly paraphrase. A repair tool
    /// can match on this; it cannot match on prose.
    let errorName: String?
    /// Extra findings worth exporting that are not the verdict: resolved
    /// addresses, field lists, timing breakdowns.
    let notes: [String]
    /// Every call this check made, whole.
    let exchanges: [PayWayExchange]
    /// Which pass produced this result.
    let pass: Int
    /// The same check re-run off the chosen route, when it failed.
    let bypass: PayWayBypassResult?
    /// How this compares with the previous run.
    let change: PayWayCheckChange?

    init(
        step: PayWayCheckStep,
        state: State,
        detail: String?,
        milliseconds: Int,
        errorName: String? = nil,
        notes: [String] = [],
        exchanges: [PayWayExchange] = [],
        pass: Int = 1,
        bypass: PayWayBypassResult? = nil,
        change: PayWayCheckChange? = nil
    ) {
        self.id = step.rawValue
        self.step = step
        self.state = state
        self.detail = detail
        self.milliseconds = milliseconds
        self.errorName = errorName
        self.notes = notes
        self.exchanges = exchanges
        self.pass = pass
        self.bypass = bypass
        self.change = change
    }

    var title: String { step.title }
    var proves: String { step.proves }

    /// Who to suspect, or nil when nothing went wrong.
    ///
    /// An unproven check names nobody. Nothing has gone wrong — nothing has
    /// been shown either way — and pointing at a suspect for a gap in the
    /// evidence would send a repair looking for a fault that may not exist.
    var suspect: PayWaySuspect? {
        switch state {
        case .passed, .skipped, .unproven: nil
        case .failed, .unreliable: step.suspect
        }
    }

    // MARK: - Copies

    func with(bypass: PayWayBypassResult?) -> PayWayCheck {
        copy(state: state, detail: detail, bypass: bypass, change: change)
    }

    func with(change: PayWayCheckChange?) -> PayWayCheck {
        copy(state: state, detail: detail, bypass: bypass, change: change)
    }

    /// A copy marked unreliable, carrying what each pass said.
    func markedUnreliable(detail: String, extraExchanges: [PayWayExchange]) -> PayWayCheck {
        PayWayCheck(
            step: step,
            state: .unreliable,
            detail: detail,
            milliseconds: milliseconds,
            errorName: errorName,
            notes: notes,
            exchanges: exchanges + extraExchanges,
            pass: pass,
            bypass: bypass,
            change: change
        )
    }

    /// A copy holding both passes' calls, for a result the passes agreed on.
    func withExtraExchanges(_ extra: [PayWayExchange]) -> PayWayCheck {
        PayWayCheck(
            step: step,
            state: state,
            detail: detail,
            milliseconds: milliseconds,
            errorName: errorName,
            notes: notes,
            exchanges: exchanges + extra,
            pass: pass,
            bypass: bypass,
            change: change
        )
    }

    /// A copy with every call dropped, for the runs kept only for comparison.
    func withoutEvidence() -> PayWayCheck {
        PayWayCheck(
            step: step,
            state: state,
            detail: detail,
            milliseconds: milliseconds,
            errorName: errorName,
            notes: [],
            exchanges: [],
            pass: pass,
            bypass: bypass,
            change: nil
        )
    }

    private func copy(
        state: State,
        detail: String?,
        bypass: PayWayBypassResult?,
        change: PayWayCheckChange?
    ) -> PayWayCheck {
        PayWayCheck(
            step: step,
            state: state,
            detail: detail,
            milliseconds: milliseconds,
            errorName: errorName,
            notes: notes,
            exchanges: exchanges,
            pass: pass,
            bypass: bypass,
            change: change
        )
    }
}
