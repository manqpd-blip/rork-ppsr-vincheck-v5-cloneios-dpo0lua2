import Foundation
import Observation
import WebKit

/// Why a payment stopped and asked for a person.
nonisolated enum WayHandoffReason: String, Sendable, Equatable {
    /// The biller is demanding a robot check only a person can answer.
    case securityCheck
    /// The fast route already asked for the money and no answer came back, so
    /// a second attempt could pay twice. The person decides.
    case mayAlreadyHavePaid

    var title: String {
        switch self {
        case .securityCheck: "Your turn — tap the check"
        case .mayAlreadyHavePaid: "This may already have been paid"
        }
    }

    /// What the banner above the page says when the check was found.
    var explanation: String { explanation(for: "PayWay") }

    /// The same words, naming the gateway that is actually asking. Every
    /// gateway that shares this modal — PayWay, BoatFacts — shows its own
    /// name, so a person is never told PayWay while looking at another site.
    func explanation(for gateway: String) -> String {
        switch self {
        case .securityCheck:
            "\(gateway) is asking for a robot check, which only a person can answer. The form below is filled in — nothing has been sent. Tap the check, then press Continue."
        case .mayAlreadyHavePaid:
            "The fast route already asked the bank for this money and no answer came back, so this payment may already exist. The page below is filled in and waiting — nothing has been sent by it. Only continue if you have checked with the biller, or you may pay twice."
        }
    }

    /// The word on the button that goes ahead.
    var continueTitle: String {
        switch self {
        case .securityCheck: "I've tapped the check"
        case .mayAlreadyHavePaid: "Send It Anyway"
        }
    }

    /// True when going ahead risks a second charge, so the button warns.
    var isRisky: Bool { self == .mayAlreadyHavePaid }
}

/// What the person decided.
nonisolated enum WayHandoffDecision: Sendable, Equatable {
    /// Go ahead from exactly where the page is.
    case goAhead
    /// Stop. Nothing is sent.
    case cancel
    /// Nobody answered inside the budget.
    ///
    /// Its own case rather than folding into `cancel`: a payment nobody
    /// answered for must be recorded as one that timed out waiting for a
    /// person, not as one somebody chose to abandon.
    case timedOut
}

/// Where on the live page to draw the ring, in 0...1 of the visible page.
nonisolated struct WayHandoffHighlight: Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var kind: Kind

    nonisolated enum Kind: String, Equatable, Sendable {
        case check
        case confirm
        case result
    }

    var normalizedRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

/// What the handoff sheet is doing right now.
nonisolated enum WayHandoffPhase: Equatable, Sendable {
    /// Waiting for the person to tap the check (or Confirm).
    case yourTurn
    /// Confirm has been pressed; watching the page for a result.
    case watchingResult
    /// The result is framed and photographed. Heading back shortly.
    case showingProof
}

/// Hands a live, filled-in payment page to the person when the app cannot
/// honestly go on without one.
///
/// A coordinator rather than a plain sheet because the page being shown is the
/// *same* WebView the payment is being made in, mid-attempt. Rebuilding it for
/// display would lose the session, the scope token and everything typed into
/// the form — the payment would have to start again, which is exactly what
/// must not happen once a robot check is the only thing standing in the way.
@MainActor
@Observable
final class WayPersonHandoff {
    static let shared = WayPersonHandoff()

    /// One page waiting on a person.
    struct Request: Identifiable {
        let id: UUID
        let reason: WayHandoffReason
        /// The live page, mid-payment. Never a copy.
        let webView: WKWebView
        /// The card being paid with, as a person reads it.
        let cardLabel: String
        let amountLabel: String
        let reference: String
        /// When the wait runs out.
        let deadline: Date
        /// Which gateway is asking — "PayWay" or "BoatFacts". Every piece of
        /// wording the sheet shows names it, so the person always knows which
        /// site they are tapping a check on.
        let gateway: String

        init(
            id: UUID = UUID(),
            reason: WayHandoffReason,
            webView: WKWebView,
            cardLabel: String,
            amountLabel: String,
            reference: String,
            deadline: Date,
            gateway: String = "PayWay"
        ) {
            self.id = id
            self.reason = reason
            self.webView = webView
            self.cardLabel = cardLabel
            self.amountLabel = amountLabel
            self.reference = reference
            self.deadline = deadline
            self.gateway = gateway
        }
    }

    /// How long a page is held open for a person before it gives up.
    ///
    /// Generous, because the alternative to waiting is a payment nobody can
    /// account for. It is not unbounded: a page held open forever would keep
    /// the run, the WebView and the biller's session alive indefinitely.
    static let waitBudget: TimeInterval = 300

    /// The page on screen right now, or nil when nothing is waiting.
    private(set) var request: Request?

    /// Live overlay state. Kept off `Request` so updating the ring does not
    /// rebuild the sheet's identity and dismiss it.
    private(set) var phase: WayHandoffPhase = .yourTurn
    private(set) var highlight: WayHandoffHighlight?
    /// False when the robot check could not be measured, so the banner must
    /// say so rather than pretend.
    private(set) var locatedCheck: Bool = true

    /// True once the page shows the robot check answered.
    ///
    /// Noticed from the page itself — the widget writes its answer into the
    /// form — so the ring can move to Confirm and the banner can say what is
    /// left to do. Nothing is pressed on the strength of it: Confirm is still
    /// the person's to press, or theirs to hand back with the button.
    private(set) var isCheckAnswered: Bool = false

    /// Measures the ring again from the live page.
    ///
    /// Set by the session for the length of one handoff. The sheet calls it
    /// once the page has been laid out at the sheet's size, because the first
    /// measurement was taken at whatever size the page was being driven at,
    /// and the page reflows the moment it is put on screen.
    @ObservationIgnored var relocate: (() async -> Void)?

    private var continuation: CheckedContinuation<WayHandoffDecision, Never>?
    private var timeoutTask: Task<Void, Never>?

    /// Shows the page and waits for the person.
    ///
    /// - Returns: what they decided, or `.timedOut` if nobody did.
    func ask(
        reason: WayHandoffReason,
        webView: WKWebView,
        cardLabel: String,
        amountLabel: String,
        reference: String,
        locatedCheck: Bool,
        highlight: WayHandoffHighlight?,
        gateway: String = "PayWay"
    ) async -> WayHandoffDecision {
        // Only one page can be waiting at a time — a run pays one card at a
        // time by design — so an existing wait is resolved rather than
        // stranded behind a second one.
        if continuation != nil { settle(.cancel) }

        let deadline = Date().addingTimeInterval(Self.waitBudget)
        phase = .yourTurn
        self.locatedCheck = locatedCheck
        self.highlight = highlight
        isCheckAnswered = false
        request = Request(
            reason: reason,
            webView: webView,
            cardLabel: cardLabel,
            amountLabel: amountLabel,
            reference: reference,
            deadline: deadline,
            gateway: gateway
        )

        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.waitBudget))
            guard !Task.isCancelled else { return }
            self?.settle(.timedOut)
        }

        // Holding Stop cancels the run's task. A plain continuation would sit
        // here through that until the person acted or five minutes passed,
        // with the run saying "stopping" and nothing stopping.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .cancel)
                    return
                }
                self.continuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.settle(.cancel) }
        }
    }

    /// The ring's new place, measured from the live page.
    func updateHighlight(_ highlight: WayHandoffHighlight?) {
        self.highlight = highlight
    }

    /// The ring's new place, and whether it is on the check itself.
    ///
    /// A re-measure can find a check the first pass could not — one that
    /// rendered late, or only once the page had its real size — so the banner
    /// is allowed to change its mind from "look for it" to "tap it".
    func updateHighlight(_ highlight: WayHandoffHighlight?, locatedCheck: Bool) {
        self.highlight = highlight
        self.locatedCheck = locatedCheck
    }

    /// The page shows the robot check answered. The banner changes to say so
    /// and the ring has already been moved to Confirm by the session.
    func checkAnswered() {
        guard request != nil, phase == .yourTurn else { return }
        isCheckAnswered = true
        // The check is found and dealt with, whatever the first measurement
        // said about being able to see it.
        locatedCheck = true
    }

    /// The person chose to go on. The sheet stays up so the result can be
    /// framed on the same page.
    func goAhead() {
        timeoutTask?.cancel()
        timeoutTask = nil
        phase = .watchingResult
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: .goAhead)
    }

    /// The page left the review on its own — the person pressed Confirm.
    func pageMovedOn() {
        guard continuation != nil else { return }
        goAhead()
    }

    /// The result is on screen.
    func showProof(highlight: WayHandoffHighlight?) {
        phase = .showingProof
        if let highlight {
            self.highlight = highlight
        }
    }

    /// Closes the sheet after the proof pause.
    func finish() {
        timeoutTask?.cancel()
        timeoutTask = nil
        relocate = nil
        request = nil
        highlight = nil
        locatedCheck = true
        isCheckAnswered = false
        phase = .yourTurn
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: .cancel)
        }
    }

    /// The person chose to stop, or the sheet was dismissed.
    func cancel() { settle(.cancel) }

    private func settle(_ decision: WayHandoffDecision) {
        timeoutTask?.cancel()
        timeoutTask = nil
        relocate = nil
        request = nil
        highlight = nil
        locatedCheck = true
        isCheckAnswered = false
        phase = .yourTurn
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: decision)
    }
}
