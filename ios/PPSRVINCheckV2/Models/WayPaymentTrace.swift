import Foundation

/// One line of an attempt's trace, as it happened.
///
/// Distinct from `WayPaymentStep`, and the difference matters. A step is a
/// milestone with a verdict and a duration — five or six per attempt. A trace
/// line is everything the attempt *said*: every phase it entered, every note
/// the session emitted, every warning. When a payment does something nobody can
/// explain, the steps say where it stopped and the trace says what it was doing
/// at the time.
nonisolated struct WayTraceLine: Identifiable, Sendable, Codable, Equatable {
    nonisolated enum Level: String, Sendable, Codable {
        case note
        case phase
        case warning
        case failure

        /// The mark used in the copyable report, so columns line up.
        var mark: String {
            switch self {
            case .note: "  ·"
            case .phase: "  >"
            case .warning: "  !"
            case .failure: "  x"
            }
        }
    }

    let id: String
    /// Milliseconds since the attempt started. Relative on purpose: an absolute
    /// clock makes two attempts impossible to compare at a glance.
    let atMs: Int
    let level: Level
    let text: String

    init(atMs: Int, level: Level, text: String) {
        self.id = UUID().uuidString
        self.atMs = atMs
        self.level = level
        self.text = text
    }

    /// The line as it appears in a report: `+1234ms  > Confirming payment`.
    var reportLine: String {
        String(format: "+%6dms %@ %@", atMs, level.mark, text)
    }
}

/// What actually went wrong, named rather than described.
///
/// Prose cannot be matched on, counted, or compared between runs. Every ending
/// a payment can have is one of these, so a report can say "three attempts
/// stopped for the same reason" instead of showing three paragraphs and leaving
/// the reader to notice.
nonisolated enum WayFailureKind: String, Sendable, Codable, CaseIterable {
    /// It worked. Kept as a case so every record has a classification.
    case paid
    /// The bank refused the card. The card is fine; the bank said no.
    case bankDeclined
    /// The expiry on the card could not be read, so nothing was built.
    case cardUnreadable
    /// The app addressed the biller wrongly. Ours to fix, and never rescued.
    case appFault
    /// The chosen route would not carry the traffic.
    case routeRefused
    /// The biller could not be reached at all.
    case billerUnreachable
    /// The biller answered, but refused the submission.
    case billerRefused
    /// The biller's page or form has changed shape under the app.
    case formChanged
    /// Confirm was pressed and no verdict came back. Money may have moved.
    case noVerdict
    /// The run was stopped before this card finished.
    case stopped
    /// None of the above could be determined from what was recorded.
    case unknown

    var label: String {
        switch self {
        case .paid: "Paid"
        case .bankDeclined: "The bank declined it"
        case .cardUnreadable: "The card could not be read"
        case .appFault: "A fault in this app"
        case .routeRefused: "The route refused it"
        case .billerUnreachable: "The biller could not be reached"
        case .billerRefused: "The biller refused the submission"
        case .formChanged: "The biller's form has changed"
        case .noVerdict: "No verdict came back"
        case .stopped: "The run was stopped"
        case .unknown: "Not determined"
        }
    }

    /// Who can actually fix this.
    var suspect: PayWaySuspect? {
        switch self {
        case .paid, .bankDeclined: nil
        case .cardUnreadable, .appFault: .app
        case .routeRefused: .route
        case .billerUnreachable: .route
        case .billerRefused: .billerService
        case .formChanged: .billerPage
        case .noVerdict: .billerService
        case .stopped: nil
        case .unknown: nil
        }
    }

    /// What to do about it, in one line.
    var nextAction: String {
        switch self {
        case .paid:
            "Nothing. The receipt is on the record."
        case .bankDeclined:
            "Nothing to fix here — the bank refused this card. It says nothing about the card's PPSR result."
        case .cardUnreadable:
            "Correct the expiry on the card, then try again. Nothing was sent."
        case .appFault:
            "Run Troubleshoot PayWay. The page was deliberately not used to cover for this."
        case .routeRefused:
            "Try the same payment on Direct. If it works there, the route is the fault."
        case .billerUnreachable:
            "Check the biller is up before changing anything. Run Troubleshoot PayWay to see which step fails."
        case .billerRefused:
            "Read the biller's own complaint on the record — it usually names the field it objected to."
        case .formChanged:
            "Run Troubleshoot PayWay: the field-shape check names exactly which field moved."
        case .noVerdict:
            "Quote the reference to the biller before paying this card again. Do not resend on a guess."
        case .stopped:
            "Nothing. Run the card again when you are ready."
        case .unknown:
            "Run Troubleshoot PayWay, which tests each piece of the payment path separately."
        }
    }

    /// True when nothing left the phone, so the card may safely be tried again.
    var isSafeToRetry: Bool {
        switch self {
        case .cardUnreadable, .appFault, .routeRefused, .billerUnreachable,
             .billerRefused, .formChanged, .stopped:
            true
        // A decline is safe in the sense that no money moved, but retrying it
        // is asking the same bank the same question, so it is not offered.
        case .paid, .bankDeclined, .noVerdict, .unknown:
            false
        }
    }
}

/// One payment's classification, worked out once when it ends.
///
/// Decided at the moment of the ending rather than re-derived from prose in
/// each screen that shows it, because the runner is the only thing that knows
/// which route was used, whether the fault was named as the app's, and whether
/// the attempt got past the money boundary.
nonisolated struct WayDiagnosis: Sendable, Codable, Equatable {
    let kind: WayFailureKind
    /// What the biller or the app actually said, kept verbatim.
    let evidence: String
    /// True when the confirmation call was made, so money may exist.
    let crossedMoneyBoundary: Bool

    init(kind: WayFailureKind, evidence: String = "", crossedMoneyBoundary: Bool = false) {
        self.kind = kind
        self.evidence = evidence
        self.crossedMoneyBoundary = crossedMoneyBoundary
    }

    var headline: String { kind.label }

    /// The sentence a report leads the diagnosis with.
    var line: String {
        guard let suspect = kind.suspect else { return kind.label }
        return "\(kind.label) — \(suspect.label)"
    }

    // MARK: - Classifying

    /// Reads an ending into a classification.
    ///
    /// The detail text is matched only as a last resort, and only against
    /// phrases this app itself writes. Anything the biller said is evidence,
    /// never a pattern to match on: their wording is theirs to change.
    static func classify(
        outcome: WayPaymentOutcome,
        detail: String?,
        appFault: Bool,
        reachedConfirm: Bool,
        steps: [WayPaymentStep]
    ) -> WayDiagnosis {
        let said = detail ?? ""
        switch outcome {
        case .paid:
            return WayDiagnosis(kind: .paid, evidence: said, crossedMoneyBoundary: true)

        case .declined:
            return WayDiagnosis(kind: .bankDeclined, evidence: said, crossedMoneyBoundary: true)

        case .undetermined:
            return WayDiagnosis(kind: .noVerdict, evidence: said, crossedMoneyBoundary: true)

        case .failed:
            if appFault {
                return WayDiagnosis(kind: .appFault, evidence: said)
            }
            return WayDiagnosis(
                kind: kindOfUnsentFailure(said: said, steps: steps),
                evidence: said,
                crossedMoneyBoundary: reachedConfirm
            )
        }
    }

    /// Which flavour of "nothing was sent" this was.
    private static func kindOfUnsentFailure(said: String, steps: [WayPaymentStep]) -> WayFailureKind {
        let text = said.lowercased()
        if text.contains("expiry could not be read") { return .cardUnreadable }
        if text.contains("was stopped") || text.contains("stopped deliberately") { return .stopped }
        if text.contains("route") && text.contains("refus") { return .routeRefused }
        if text.contains("missing") || text.contains("would not hold")
            || text.contains("could not be found") || text.contains("never appeared")
            || text.contains("has changed shape") || text.contains("did not read back") {
            return .formChanged
        }
        if text.contains("would not accept the details") || text.contains("review step") {
            return .billerRefused
        }
        if text.contains("did not load") || text.contains("could not be reached")
            || text.contains("timed out") || text.contains("connection") {
            return .billerUnreachable
        }
        // Nothing in the wording settled it, so the steps are asked: the last
        // step that failed names the boundary the attempt died at.
        if let lastFailed = steps.last(where: { !$0.isPass }) {
            let title = lastFailed.title.lowercased()
            if title.contains("opening") { return .billerUnreachable }
            if title.contains("card details") || title.contains("review") { return .billerRefused }
            if title.contains("reading the card") { return .cardUnreadable }
        }
        return .unknown
    }
}
