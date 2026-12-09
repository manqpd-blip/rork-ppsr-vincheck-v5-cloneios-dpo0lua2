import Foundation
import WebKit
import UIKit

/// What one PayWay attempt ended as.
nonisolated enum PayWayPaymentOutcome: Sendable, Equatable {
    /// The receipt page showed. Money moved.
    case paid(receiptLine: String?)
    /// The bank said no.
    case declined(reason: String?)
    /// No verdict landed inside the budget. Money may have moved.
    case undetermined
    /// Nothing was sent — the page never reached a state where a payment
    /// could be attempted.
    case failed(reason: String)

    /// Whether this ending is worth keeping a picture of. A payment that
    /// simply worked explains itself; everything else is what somebody will
    /// want to look at afterwards.
    var keepsEvidence: Bool {
        if case .paid = self { return false }
        return true
    }

    /// Whether the biller actually returned a verdict, either way. Used to
    /// score the page step in a payment's history: reaching a decline is a
    /// step that worked, even though the payment did not.
    var reachedVerdict: Bool {
        switch self {
        case .paid, .declined: true
        case .undetermined, .failed: false
        }
    }
}

/// One charge to send at the PayWay hosted payment page.
nonisolated struct PayWayCharge: Sendable {
    let brand: String
    /// Digits only — the page's own box is numeric.
    let cardNumber: String
    /// Two digits, as the page's MM box wants: "07".
    let expiryMonth: String
    /// Two digits, as the page's YY box wants: "28".
    let expiryYear: String
    let cvn: String
    let cardholderName: String
    /// As written on the form: "50.00".
    let amount: String
    /// The seven-digit reference the biller requires, unique per attempt so
    /// two attempts on one card can always be told apart.
    let reference: String

    /// The values by box, as the page-side filler is handed them.
    var valuesByField: [String: String] {
        [
            PayWayFormField.reference.rawValue: reference,
            PayWayFormField.amount.rawValue: amount,
            PayWayFormField.cardholderName.rawValue: cardholderName,
            PayWayFormField.cardNumber.rawValue: cardNumber,
            PayWayFormField.expiryMonth.rawValue: expiryMonth,
            PayWayFormField.expiryYear.rawValue: expiryYear,
            PayWayFormField.securityCode.rawValue: cvn,
        ]
    }
}

/// Drives the PayWay hosted payment page — the public biller MakePayment
/// form — through one throwaway incognito WebView.
///
/// The page is driven exactly the way a person drives it, as recorded on the
/// live site: the seven payment-details boxes, the form's own Next button,
/// the review page, and its Confirm Payment button. Money cannot move before
/// Confirm Payment is pressed, so everything that goes wrong up to that press
/// is a clean "failed" — nothing sent. Everything after it is a verdict or an
/// unknown, never a tidy failure, because nothing about a pressed payment
/// button is tidy.
///
/// The page is read, not guessed at. One structured read — which forms, boxes
/// and buttons exist, what the page is complaining about, whether a robot check
/// is drawn — decides where the page is, and the same read is kept beside every
/// picture the attempt leaves behind.
@MainActor
final class PayWayWebSession: NSObject, WKNavigationDelegate {

    /// The biller's MakePayment page every $Way payment is made on — biller
    /// code and merchant number both, exactly as recorded on the live site.
    static let paymentPageURL = URL(
        string: "https://www.payway.com.au/MakePayment?BillerCode=229591&merchant_id=25294158"
    )!

    /// How long a confirmed payment is given to land on a verdict. A receipt
    /// that arrives late is still a receipt, and a bank can take its time, so
    /// this is deliberately generous.
    static let verdictTimeout: TimeInterval = 150

    /// How long the empty form is given to appear before giving up without
    /// sending anything.
    static let formTimeout: TimeInterval = 60

    /// How long the first Next press is given to reach the review page. The
    /// recording pressed Next twice — the first press can land on a form that
    /// is still validating — so a page that has not moved by now, and has no
    /// complaint on it, is pressed once more.
    static let firstNextTimeout: TimeInterval = 10

    /// How long the second Next press is given before the card is filed as
    /// never sent.
    static let secondNextTimeout: TimeInterval = 25

    /// How long a page that has rendered but shows no reference box is given
    /// to change its mind before the attempt is abandoned.
    ///
    /// The same six seconds the car-check side uses, for the same reason: a
    /// page that has drawn something other than the form is not going to
    /// become the form by being watched.
    static let renderedButEmptyGrace: TimeInterval = 6

    /// Told what the page is doing, for the live view's header.
    var onPhase: ((String) -> Void)?

    /// A line for the run log — progress while waiting, and what the page did
    /// when it would not co-operate.
    var onNote: ((String) -> Void)?

    /// Whether this attempt must stop at the review page and ask a person
    /// before confirming.
    ///
    /// Set when the direct route already asked the bank for this money and no
    /// answer came back. That is the one ending where the payment may already
    /// exist, and confirming a second time on the page could pay twice — so
    /// the page is filled in and handed over rather than pressed.
    var mustAskBeforeConfirming = false

    /// Whether the biller has already refused this card over its robot check.
    ///
    /// Set when the direct route was turned away for exactly that reason. The
    /// page is then handed to a person at the review step whether or not the
    /// widget can be seen from here: an invisible check pressed through blind
    /// is the same refusal a second time, with nobody in the room to answer it.
    var expectsSecurityCheck = false

    /// What a person is told about, when one is asked.
    var cardLabel = ""
    var amountLabel = ""
    var reference = ""
    /// The card this attempt belongs to, for the proof photo and the return.
    var cardId = ""
    var cardDisplayNumber = ""
    /// A framed PayWay result, filed as payment proof rather than a PPSR verdict.
    var onProofScreenshot: ((DebugScreenshot) -> Void)?
    /// Called after the two-second proof pause, so the app can return to Working Cards.
    var onHandoffReturned: ((String) -> Void)?

    private var webView: WKWebView?
    private var dataStore: WKWebsiteDataStore?
    /// Route generation noted when traffic was authorized for this WebView.
    private var configuredRouteGeneration: UInt64 = 0

    /// The identity this session presents.
    ///
    /// Drawn from the payment shortlist rather than the full catalogue, and
    /// never left unset: until now this was the one browsing window in the app
    /// that presented nothing at all — no header, no device signals — to the
    /// most heavily fingerprinted page the app ever opens.
    private var identity: BrowserIdentityAssignment

    /// The shield level this WebView was built with.
    private var trackingLevel: TrackingProtectionLevel

    /// True once this session has already retried with the shields lowered, so
    /// it can never loop.
    private var hasDroppedShields = false

    /// Whether the handoff ring should look for the robot check or for Confirm.
    ///
    /// Starts on the check when the check is the reason a person was fetched,
    /// and flips to Confirm the moment the page shows the check answered.
    private var handoffPrefersCheck = false

    /// Where the handoff's review-page picture sits in `frames`.
    ///
    /// A handed-over page is photographed the moment it is handed over, so the
    /// review page is on the record whatever the person does next — and that
    /// one picture is replaced, not added to, when the page shows the check
    /// answered or the person goes ahead. Two pictures per payment, always.
    private var handoffReviewFrameIndex: Int?

    // MARK: - What the last load actually did

    private var mainStatusCode: Int?
    private var redirectCount = 0
    private var loadFailure: String?

    init(attempt: Int = 0) {
        self.identity = BrowserFingerprintShortlist.identity(forAttempt: attempt)
        self.trackingLevel = TrackingProtectionSettings.shared.level
        super.init()
    }

    /// What this session is presenting itself as, for the record.
    var identityLabel: String { identity.label }

    // MARK: - Selectors, verified against the live page

    /// The redesigned biller page is a client-rendered app: the server sends an
    /// empty shell and everything the visitor sees is mounted inside this one
    /// div by the page's JavaScript.
    private static let appRoot = "#app"
    /// The details form and the review form, by the ids the page's own bundle
    /// renders — each in both shapes that bundle produces (the plain one, and
    /// the doubled "Form" its display-form wrapper appends).
    private static let detailsForm = "#qPaymentForm, #qPaymentFormForm"
    private static let confirmForm = "#qConfirmPaymentForm, #qConfirmPaymentFormForm"
    /// The one field whose presence proves the app really rendered the form.
    ///
    /// The field boxes keep their schema names as ids (`id:s.name` in the
    /// page's own bundle), so the reference box inside the mounted app is the
    /// liveness test. The old form id this used to be scoped to is gone from
    /// the page entirely, and a wait on it never returns.
    private static let detailsReady = "#app #paymentReference"
    /// Every way a robot check is drawn — Google's, hCaptcha's and Cloudflare's.
    ///
    /// One list, used both to decide whether a person is needed and to frame
    /// the widget for them. Two lists drifted apart once, and a check the
    /// framing could find was one the decision could not see.
    private static let securityCheckSelector =
        ".g-recaptcha, #g-recaptcha, iframe[src*=\"recaptcha\"], iframe[src*=\"hcaptcha\"], "
        + "iframe[src*=\"challenges.cloudflare\"], iframe[title*=\"recaptcha\" i], "
        + "iframe[title*=\"captcha\" i], [data-sitekey], .h-captcha, .cf-turnstile"

    // MARK: - Captions

    /// What each picture is of, said the same way every time so a record
    /// reads as a story and a report can be searched.
    static let reviewCaption =
        "The review page just before Confirm was pressed — nothing had been sent"
    static let stoppedCaption =
        "Where the page stopped — nothing was sent"
    static let mismatchCaption =
        "The review page that did not read back as the payment typed — nothing was sent"

    static func handoffStartCaption(_ reason: WayHandoffReason) -> String {
        switch reason {
        case .securityCheck:
            "The review page as it was handed to you — robot check waiting, nothing had been sent"
        case .mayAlreadyHavePaid:
            "The review page as it was handed to you, before Confirm — nothing had been sent by the page"
        }
    }

    static func reviewCaptionAfterHandoff(_ reason: WayHandoffReason) -> String {
        switch reason {
        case .securityCheck:
            "The review page after the robot check was answered, before Confirm — nothing had been sent"
        case .mayAlreadyHavePaid:
            "The review page as you chose to send it, before Confirm — nothing had been sent by the page"
        }
    }

    static func resultCaption(for outcome: PayWayPaymentOutcome) -> String {
        switch outcome {
        case .paid: "The receipt PayWay showed — money moved"
        case .declined: "The decline PayWay showed — no money moved"
        case .undetermined: "The page when the wait for a verdict ran out — money may have moved"
        case .failed: "The review page after PayWay refused the confirmation — nothing was sent"
        }
    }

    // MARK: - Entry points

    /// Checks the payment page can be reached and offers its form.
    ///
    /// Run once before a run touches a card, so a page that would refuse
    /// every card reads as one refusal instead of one per card.
    func probePage() async -> String? {
        defer { tearDown() }
        if await openForm() { return nil }
        return "the PayWay payment form did not load\(await pageDiagnosis())"
    }

    /// Builds the browser, loads the page, and waits for the form — once with
    /// the shields as configured, and once more with them lowered.
    ///
    /// The shields block third-party storage and strip referrers, and the
    /// biller's page loads its own scripts from more than one host. That is a
    /// perfectly ordinary reason for a page to render nothing but its logo, so
    /// it is worth one honest retry — said out loud in the log, because a
    /// payment made under weaker shields should never be a silent change.
    private func openForm() async -> Bool {
        if await loadAndWaitForForm() { return true }

        guard !hasDroppedShields, trackingLevel != .standard else { return false }
        hasDroppedShields = true
        let from = trackingLevel.displayName
        trackingLevel = .standard
        note(
            "The PayWay form did not draw under \(from) shields\(await pageDiagnosis()) — retrying once with them down"
        )

        // A shield level is baked into the WebView when it is built, so this
        // has to be a new one rather than a setting change.
        tearDown()
        return await loadAndWaitForForm()
    }

    private func loadAndWaitForForm() async -> Bool {
        // WKWebView pins proxy config at creation — rebuild when the live route
        // generation moved under us (same rule as PPSRWebSession).
        await adoptLiveRouteIfChanged()
        guard let webView = await makeWebView() else { return false }
        phase("Opening PayWay")
        // Authorize again immediately before load so a route flip between
        // `makeWebView` and `load` cannot send CHD down the wrong path.
        do {
            _ = try await NetworkController.shared.authorizeTraffic()
            configuredRouteGeneration = NetworkController.shared.routeGeneration
        } catch {
            note("Route blocked — \(error.localizedDescription)")
            return false
        }
        webView.load(URLRequest(url: Self.paymentPageURL))
        let loaded = await waitForDetailsForm()
        // Told only by sessions that carry a listener — the payment sessions
        // do, the reachability probe does not. The probe's page exists for a
        // second and is torn down; announcing it would pop a watch up at
        // nothing.
        if loaded { onPageLoaded?() }
        return loaded
    }

    /// Tears down and rebuilds when `routeGeneration` has moved since this
    /// WebView was configured — a Mullvad fallback/heal mid-payment must not
    /// keep CHD on the abandoned proxy.
    private func adoptLiveRouteIfChanged() async {
        let live = NetworkController.shared.routeGeneration
        guard configuredRouteGeneration != 0, configuredRouteGeneration != live else { return }
        note("Route changed under PayWay — rebuilding the payment browser")
        tearDown()
        configuredRouteGeneration = 0
    }

    /// Told once the payment form is fully drawn, on the session that is
    /// actually paying.
    ///
    /// The global live watch uses this as its cue: the page exists as a real,
    /// filled-in-later surface from this moment, so this is the moment the
    /// watch may pop up — wherever in the app the user happens to be.
    var onPageLoaded: (() -> Void)?

    /// Loads the payment page, fills it, walks its two steps, and reads the
    /// verdict.
    ///
    /// Every ending tears the session down, so a payment leaves nothing behind.
    func pay(_ charge: PayWayCharge) async -> PayWayPaymentOutcome {
        frames = []
        latestRead = nil
        let outcome = await performPayment(charge)
        // An attempt that never reached the review page has left no picture
        // yet. It gets one of where it stopped — taken here, because every
        // ending tears the WebView down, and by the time this method has
        // returned there is nothing left to photograph.
        if frames.isEmpty {
            await capture(Self.stoppedCaption)
        }
        tearDown()
        return outcome
    }

    /// One photograph of the page, with the moment it was taken.
    struct Frame {
        let image: UIImage
        /// What the picture shows, so it reads as a step rather than a screen.
        let caption: String
        /// What the page said about itself when the shutter fired.
        let pageRead: PayWayPageRead?
    }

    /// Every picture this attempt took, in order.
    ///
    /// Two for a payment that got as far as Confirm: the review page just
    /// before the press — the last moment nothing had been sent — and the
    /// result. One for an attempt that stopped short: wherever it stopped.
    private(set) var frames: [Frame] = []

    /// The page as it was when the payment ended, for the record's evidence.
    var finalFrame: UIImage? { frames.last?.image }

    /// The most recent read of the page, for anything watching the run.
    private(set) var latestRead: PayWayPageRead?

    /// Photographs the page now, if there is one, and reads it at the same
    /// moment. Never fails an attempt: a missing picture is a worse record,
    /// not a worse payment.
    @discardableResult
    private func capture(_ caption: String) async -> Frame? {
        guard webView != nil, let image = await snapshot() else { return nil }
        let read = await readPage()
        let frame = Frame(image: image, caption: caption, pageRead: read)
        frames.append(frame)
        return frame
    }

    private func performPayment(_ charge: PayWayCharge) async -> PayWayPaymentOutcome {
        // 1. The page, with one shields-down retry if it will not draw.
        guard await openForm() else {
            return .failed(reason: "The PayWay payment form did not load\(await pageDiagnosis()).")
        }
        // The boxes are there; give the page's own scripts a beat to wire
        // them before values are pushed in.
        try? await Task.sleep(for: .milliseconds(700))

        // The card boxes live in fieldsets the page shows only once its
        // payment option has settled on Credit Card. The page preselects
        // that option, but the fieldsets are rendered by script after the
        // reference box — so wait for them, and press the option on if they
        // still are not there, rather than racing the page and calling the
        // card fields missing.
        let cardBox = PayWayFormField.cardNumber.exactSelector
        if await waitFor(selector: cardBox, timeout: 5) == false {
            await ensureCreditCardOption()
            _ = await waitFor(selector: cardBox, timeout: 5)
        }

        // 2. The seven boxes. The money boxes must be exactly where the page
        // has always put them; the name and the reference may be found by
        // their label. A box that cannot be found stops the attempt with
        // nothing typed and nothing sent, and says which box.
        phase("Filling the form")
        let placements = await fillFields(for: charge)
        var stops: [String] = []
        for field in PayWayFormField.allCases {
            let how = placements[field]?.how ?? "missing"
            if let failure = PayWayFieldPolicy.failure(for: field, how: how) {
                stops.append(failure)
            } else if let hint = PayWayFieldPolicy.note(for: field, how: how) {
                note(hint)
            }
        }
        guard stops.isEmpty else {
            return .failed(
                reason: "The payment form has changed shape, so nothing was typed and nothing was sent. "
                    + stops.joined(separator: " ")
            )
        }
        // Read back what landed. A page script can quietly reject or reformat
        // a value, and a box that did not take its value must never be pressed
        // through on the assumption it did.
        let held = await readBackFields()
        let rejected = PayWayFormField.allCases.filter { field in
            !PayWayFieldPolicy.holds(field, pageValue: held[field] ?? nil, charge: charge)
        }
        guard rejected.isEmpty else {
            return .failed(
                reason: "The form would not hold the \(rejected.map(\.label).joined(separator: ", ")). Nothing was sent."
            )
        }
        if let read = await readPage() {
            note("The form reads back as: \(read.summaryLine)")
        }

        // 3. Next. Still no money at stake: Next only opens the review page.
        phase("Pressing Next")
        let detailsBaseline = await bodyText() ?? ""
        guard await pressButton(inForm: Self.detailsForm, labelled: "next") else {
            return .failed(reason: "The Next button could not be found, so nothing was sent.")
        }
        var onReview = await waitForReviewPage(timeout: Self.firstNextTimeout)
        if !onReview {
            if let complaint = await formComplaint(baseline: detailsBaseline) {
                return .failed(reason: "PayWay would not accept the details: \(complaint)")
            }
            phase("Pressing Next again")
            _ = await pressButton(inForm: Self.detailsForm, labelled: "next")
            onReview = await waitForReviewPage(timeout: Self.secondNextTimeout)
        }
        guard onReview else {
            if let complaint = await formComplaint(baseline: detailsBaseline) {
                return .failed(reason: "PayWay would not accept the details: \(complaint)")
            }
            return .failed(reason: "The review page never appeared after Next, so nothing was sent.")
        }

        // 4. The review page. Three reasons to stop here and fetch a person,
        // none of them things any amount of retrying can settle: a robot
        // check drawn on the page, a payment that may already exist, or a
        // biller that has already refused this card over its robot check even
        // if none is visible here.
        phase("Checking the review page")
        let review = await readPage()
        let showsRobotCheck = review?.robotCheck?.isVisible ?? false
        if showsRobotCheck || mustAskBeforeConfirming || expectsSecurityCheck {
            if expectsSecurityCheck && !showsRobotCheck && !mustAskBeforeConfirming {
                note("PayWay refused the direct route over its robot check, but none is drawn on the review page — handing over anyway rather than pressing Confirm blind")
            }
            let reason: WayHandoffReason = mustAskBeforeConfirming ? .mayAlreadyHavePaid : .securityCheck
            // CapSolver Turnstile auto-solve first when a robot check is on the
            // page (or expected). Person handoff remains the fallback for
            // unclear-payment cases and when CapSolver is unset / fails.
            if reason == .securityCheck {
                if let auto = await tryCapSolverThenConfirm(charge: charge) {
                    return auto
                }
            }
            return await handoffThenConfirm(reason: reason, charge: charge)
        }

        // Read the review page back before the money boundary: the amount,
        // the card's last four and the reference must be the ones typed,
        // Confirm must be live, and the page must not be complaining. Any
        // difference stops the attempt with nothing sent.
        let check = await checkReviewPage(charge, ignoringRobotComplaints: false)
        for line in check.notes { note(line) }
        // A check that drew late — while the page was being read back — is
        // still a check, and a person is still the only answer to it.
        if latestRead?.robotCheck?.isVisible == true {
            note("A robot check has been drawn on the review page — trying CapSolver, then handoff if needed")
            if let auto = await tryCapSolverThenConfirm(charge: charge) {
                return auto
            }
            return await handoffThenConfirm(reason: .securityCheck, charge: charge)
        }
        if let complaint = check.complaint, Self.mentionsRobotCheck(complaint) {
            note("The review page is asking for its robot check in words (\(complaint)) — trying CapSolver, then handoff if needed")
            if let auto = await tryCapSolverThenConfirm(charge: charge) {
                return auto
            }
            return await handoffThenConfirm(reason: .securityCheck, charge: charge)
        }
        if let stop = check.stopReason {
            await capture(Self.mismatchCaption)
            return .failed(reason: stop)
        }
        note("The review page reads back as the payment typed: \(latestRead?.summaryLine ?? "review page")")

        // The most valuable picture of the lot: the last state of the page in
        // which nothing had been sent.
        await capture(Self.reviewCaption)

        // 5. Confirm Payment. From this press on the money may move, and
        // every ending is a verdict or an unknown.
        phase("Confirming payment")
        try? await Task.sleep(for: .milliseconds(500))
        let reviewBaseline = await bodyText() ?? ""
        guard await pressButton(inForm: Self.confirmForm, labelled: "confirm") else {
            return .failed(reason: "The Confirm Payment button could not be found, so nothing was sent.")
        }

        // 6. The verdict, and its picture.
        phase("Waiting for the bank")
        let outcome = await readVerdict(baseline: reviewBaseline)
        await captureResult(for: outcome)
        return outcome
    }

    /// How long the review page is given to settle before a difference from
    /// what was typed is treated as real. A page that has just changed step
    /// can still be drawing its values, and a button can be disabled for the
    /// half-second its script takes to wire it.
    static let reviewSettleTimeout: TimeInterval = 4

    /// Reads the review page back against the charge.
    ///
    /// Polled, not read once: only a mismatch that survives the settle budget
    /// is a mismatch. A pass is returned the moment it is seen.
    private func checkReviewPage(_ charge: PayWayCharge, ignoringRobotComplaints: Bool) async -> PayWayReviewCheck {
        let deadline = Date().addingTimeInterval(Self.reviewSettleTimeout)
        var last = PayWayReviewCheck(mismatches: ["the review page could not be read"], notes: [], complaint: nil)
        repeat {
            if let signals = await readSignals() {
                let read = PayWayPageRead(signals: signals)
                latestRead = read
                last = PayWayReviewCheck.compare(
                    read: read,
                    text: signals.searchableText,
                    charge: charge,
                    requireConfirmEnabled: true,
                    ignoringRobotComplaints: ignoringRobotComplaints
                )
                if last.passes { return last }
                // A complaint is the page's own word, not something settling
                // will change — and a robot check that has drawn is a reason
                // to fetch a person, not to keep reading.
                if last.complaint != nil || read.robotCheck?.isVisible == true { return last }
            }
            try? await Task.sleep(for: .milliseconds(500))
        } while Date() < deadline && !Task.isCancelled
        return last
    }

    nonisolated private static func mentionsRobotCheck(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return PayWayPageWords.robotCheck.contains { lowered.contains($0) }
    }

    /// CapSolver Turnstile solve + Confirm, or `nil` when the caller should
    /// fall back to person handoff.
    private func tryCapSolverThenConfirm(charge: PayWayCharge) async -> PayWayPaymentOutcome? {
        guard let webView else { return nil }
        phase("Solving robot check via CapSolver")
        switch await TurnstileAutoSolver.solveAndInject(in: webView) {
        case .unavailable(let reason):
            note("CapSolver skipped — \(reason)")
            return nil
        case .failed(let reason):
            note("CapSolver failed — \(reason). Handing the page over.")
            return nil
        case .solved:
            note("CapSolver answered Turnstile — confirming payment without handoff")
        }

        // Same post-answer path as a successful person handoff: re-validate
        // review (allowing robot-check wording), press Confirm, wait for bank.
        // Any post-solve block returns nil so the caller can still hand the page
        // to a person — a partial CapSolver win must not hard-fail the payment.
        let reviewBaseline = await bodyText() ?? ""
        await capture(Self.reviewCaption)
        let check = await checkReviewPage(charge, ignoringRobotComplaints: true)
        for line in check.notes { note(line) }
        if let stop = check.stopReason {
            note("CapSolver answered but the review is still blocked (\(stop)) — handing over")
            await capture(Self.mismatchCaption)
            return nil
        }
        let refusalBaseline = await bodyText() ?? reviewBaseline
        phase("Confirming payment")
        try? await Task.sleep(for: .milliseconds(400))
        guard await pressButton(inForm: Self.confirmForm, labelled: "confirm") else {
            note("Confirm Payment was not available after CapSolver — handing over")
            return nil
        }
        phase("Waiting for the bank")
        let outcome = await readVerdict(baseline: reviewBaseline, refusalBaseline: refusalBaseline)
        await captureResult(for: outcome)
        return outcome
    }

    /// Hands the live page to a person, then watches for the result on that same page.
    private func handoffThenConfirm(reason: WayHandoffReason, charge: PayWayCharge) async -> PayWayPaymentOutcome {
        guard let webView else {
            return .failed(reason: "The payment page was not open, so nothing was sent.")
        }
        // The review page as it reads before anyone touches it. Taken now, not
        // after the person acts: the banner tells them to press Confirm
        // themselves, and a baseline read from the result page would hide the
        // very receipt or decline the verdict is about to look for — leaving
        // a payment that visibly went through filed as "unclear".
        let reviewBaseline = await bodyText() ?? ""
        handoffPrefersCheck = reason == .securityCheck
        // The review page as handed over, before anyone touches it. Whichever
        // way the person goes on — the button, or Confirm itself — the last
        // state in which nothing had been sent is on the record; the picture is
        // refreshed rather than added to when the page shows the check answered.
        handoffReviewFrameIndex = nil
        await refreshHandoffReviewFrame(caption: Self.handoffStartCaption(reason))
        let framed = await frameForHandoff()
        let located = framed.locatedCheck
        phase(
            reason == .securityCheck
                ? "Waiting for you to tap the robot check"
                : "Waiting for you to decide"
        )
        note(
            reason == .securityCheck
                ? (located
                    ? "PayWay is showing a robot check — handing you the page at 80% zoom, filled in, with nothing sent"
                    : "The robot check could not be located — handing you the page framed on Confirm instead")
                : "Handing you the review page: the direct route already asked for this money and no answer came back"
        )

        // The sheet lays the page out at its own size, and the page reflows
        // to it. The ring is measured again from there, once there is a there.
        WayPersonHandoff.shared.relocate = { [weak self] in
            await self?.reframeForHandoff()
        }
        // Watches the page while the person has it: for the check being
        // answered, so the ring can move to Confirm; and for the page leaving
        // the review, which means they pressed Confirm themselves.
        let watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let self else { return }
                guard let read = await self.readPage() else { continue }
                if read.step != .review {
                    WayPersonHandoff.shared.pageMovedOn()
                    return
                }
                if let robot = read.robotCheck, robot.isAnswered, !WayPersonHandoff.shared.isCheckAnswered {
                    await self.noteCheckAnswered(reason: reason)
                }
            }
        }
        let decision = await WayPersonHandoff.shared.ask(
            reason: reason,
            webView: webView,
            cardLabel: cardLabel,
            amountLabel: amountLabel,
            reference: reference,
            locatedCheck: located,
            highlight: framed.highlight
        )
        watcher.cancel()
        WayPersonHandoff.shared.relocate = nil

        switch decision {
        case .cancel:
            if Task.isCancelled {
                return .failed(reason: "The run was stopped while the page was waiting for you. Nothing was sent.")
            }
            return .failed(
                reason: reason == .securityCheck
                    ? "PayWay asked for a robot check and the page was handed over, then cancelled. Nothing was sent."
                    : "The page was handed over because the payment may already exist, and was cancelled. Nothing was sent by the page."
            )
        case .timedOut:
            return .failed(
                reason: reason == .securityCheck
                    ? "PayWay asked for a robot check and nobody answered inside \(Int(WayPersonHandoff.waitBudget / 60)) minutes. Nothing was sent."
                    : "The page waited for a decision and nobody answered. Nothing was sent by the page."
            )
        case .goAhead:
            break
        }

        note(
            reason == .securityCheck
                ? "The robot check was answered by hand — carrying on from the review page"
                : "Told to send it anyway after the direct route left this unclear"
        )

        let stillOnReview = (await readPage()?.step ?? .review) == .review
        // A refusal is only ever read off the review page, so it is measured
        // against the review page as it stood just before Confirm — after the
        // check was answered. Whatever the widget wrote on the page while the
        // person answered it is not a refusal, and must not be read as one.
        var refusalBaseline = reviewBaseline
        if stillOnReview {
            await refreshHandoffReviewFrame(caption: Self.reviewCaptionAfterHandoff(reason))
            // The same read-back as an unattended payment gets. The one
            // allowance is for the check's own wording: on a page handed over
            // for its robot check, a complaint about that check is the thing
            // the person just dealt with, not a reason to stop.
            let check = await checkReviewPage(charge, ignoringRobotComplaints: reason == .securityCheck)
            for line in check.notes { note(line) }
            if let stop = check.stopReason {
                await refreshHandoffReviewFrame(caption: Self.mismatchCaption)
                WayPersonHandoff.shared.finish()
                return .failed(reason: stop)
            }
            refusalBaseline = await bodyText() ?? reviewBaseline
            try? await Task.sleep(for: .milliseconds(400))
            guard await pressButton(inForm: Self.confirmForm, labelled: "confirm") else {
                WayPersonHandoff.shared.finish()
                return .failed(reason: "The Confirm Payment button could not be found, so nothing was sent.")
            }
        }

        phase("Waiting for the bank")
        let outcome = await readVerdict(baseline: reviewBaseline, refusalBaseline: refusalBaseline)
        await captureResult(for: outcome)
        WayPersonHandoff.shared.showProof(highlight: WayPersonHandoff.shared.highlight)
        try? await Task.sleep(for: .seconds(2))
        WayPersonHandoff.shared.finish()
        if !cardId.isEmpty {
            onHandoffReturned?(cardId)
        }
        return outcome
    }

    /// The page shows the robot check answered: photograph the review page,
    /// move the ring to Confirm, and tell the sheet. Confirm itself is never
    /// pressed from here — only the person's go-ahead does that.
    private func noteCheckAnswered(reason: WayHandoffReason) async {
        let handoff = WayPersonHandoff.shared
        guard handoff.request != nil, !handoff.isCheckAnswered, handoff.phase == .yourTurn else { return }
        handoffPrefersCheck = false
        note("The robot check has been answered — nothing has been sent; the ring has moved to Confirm")
        await refreshHandoffReviewFrame(caption: Self.reviewCaptionAfterHandoff(reason))
        await reframeForHandoff()
        handoff.checkAnswered()
    }

    /// Photographs the review page during a handoff, replacing the handoff's
    /// earlier review picture if there is one.
    private func refreshHandoffReviewFrame(caption: String) async {
        guard webView != nil, let image = await snapshot() else { return }
        let read = await readPage()
        let frame = Frame(image: image, caption: caption, pageRead: read)
        if let index = handoffReviewFrameIndex, frames.indices.contains(index) {
            frames[index] = frame
        } else {
            frames.append(frame)
            handoffReviewFrameIndex = frames.count - 1
        }
    }

    /// Zooms to 80% and scrolls the robot check (or Confirm) into the upper page.
    private func frameForHandoff() async -> (locatedCheck: Bool, highlight: WayHandoffHighlight?) {
        guard webView != nil else { return (true, nil) }
        webView?.pageZoom = 0.8
        try? await Task.sleep(for: .milliseconds(280))
        let preferCheck = handoffPrefersCheck
        let kind = preferCheck ? "check" : "confirm"
        if let highlight = await locateAndScroll(kind: kind) {
            WayPersonHandoff.shared.updateHighlight(highlight)
            let foundCheck = highlight.kind == .check
            return (preferCheck ? foundCheck : true, highlight)
        }
        WayPersonHandoff.shared.updateHighlight(nil)
        return (preferCheck ? false : true, nil)
    }

    /// Measures the target again once the page is actually on screen.
    ///
    /// The first framing happens before the sheet exists, at whatever size the
    /// page was being driven at — the full window for a phone identity, a
    /// desktop's screen for a desktop one. The sheet then lays the page out at
    /// its own size and the page reflows, which moves everything; a ring drawn
    /// from the first measurement would sit where the check used to be.
    private func reframeForHandoff() async {
        guard webView != nil, WayPersonHandoff.shared.phase == .yourTurn else { return }
        let preferCheck = handoffPrefersCheck
        guard let highlight = await locateAndScroll(kind: preferCheck ? "check" : "confirm") else { return }
        WayPersonHandoff.shared.updateHighlight(
            highlight,
            locatedCheck: preferCheck ? highlight.kind == .check : true
        )
    }

    /// Frames the receipt or decline line after Confirm, photographs it, and
    /// files the picture in the debug album as payment proof.
    ///
    /// Every payment that pressed Confirm gets this, handoff or not. The photo
    /// is marked as payment proof and can never stand as a PPSR result.
    private func captureResult(for outcome: PayWayPaymentOutcome) async {
        let highlight = await locateAndScroll(kind: "result")
        let inHandoff = WayPersonHandoff.shared.request != nil
        if inHandoff, let highlight {
            WayPersonHandoff.shared.updateHighlight(highlight)
        }
        guard let frame = await capture(Self.resultCaption(for: outcome)) else { return }

        let stored = frame.image.compressedForStorage(quality: 0.85)
        let url = webView?.url?.absoluteString ?? ""
        let title = webView?.title ?? ""
        let region: CGRect
        if let highlight, let bounds = webView?.bounds, bounds.width > 0, bounds.height > 0 {
            region = CGRect(
                x: highlight.x * bounds.width,
                y: highlight.y * bounds.height,
                width: highlight.width * bounds.width,
                height: highlight.height * bounds.height
            )
        } else {
            region = .zero
        }
        let sawWording: Bool
        switch outcome {
        case .paid, .declined: sawWording = true
        case .undetermined, .failed: sawWording = false
        }
        let zoomPercent = Int(((webView?.pageZoom ?? 1) * 100).rounded())
        let provenance = CaptureProvenance(
            pageURL: url,
            pageTitle: title,
            capturedAt: Date(),
            region: region,
            framing: highlight == nil ? .viewport : .paymentResult,
            imageSignature: CaptureProvenance.signature(for: stored),
            sawOutcomeWording: sawWording,
            pageZoomLabel: inHandoff ? "Handoff · \(zoomPercent)%" : "Page · \(zoomPercent)%",
            browserIdentityLabel: identityLabel,
            trackingProtectionLabel: trackingLevel.displayName,
            subject: .payment
        )
        let auto: DebugScreenshot.AutoDetectedResult
        switch outcome {
        case .paid: auto = .pass
        case .declined: auto = .fail
        case .undetermined, .failed: auto = .unknown
        }
        var noteText = "PayWay \(amountLabel) — \(cardLabel)"
        if let summary = frame.pageRead?.summaryLine {
            noteText += " · \(summary)"
        }
        let screenshot = DebugScreenshot(
            stepName: "payway_result",
            cardDisplayNumber: cardDisplayNumber.isEmpty ? cardLabel : cardDisplayNumber,
            cardId: cardId,
            vin: "",
            image: stored,
            note: noteText,
            autoDetectedResult: auto,
            provenance: provenance,
            kind: .payment
        )
        onProofScreenshot?(screenshot)
    }

    /// Measures a target in the live page, scrolls it to the upper third, and
    /// returns a 0...1 viewport rect. Coordinates come from the page itself,
    /// so they stay correct whichever identity rendered it.
    private func locateAndScroll(kind: String) async -> WayHandoffHighlight? {
        let js = """
        (function(){
          var want = \(Self.jsQuoted(kind));
          function boxOf(el) {
            if (!el || !el.getBoundingClientRect) return null;
            var b = el.getBoundingClientRect();
            if (b.width < 8 || b.height < 8) return null;
            return b;
          }
          function findCheck() {
            var sel = \(Self.jsQuoted(Self.securityCheckSelector));
            var nodes = Array.prototype.slice.call(document.querySelectorAll(sel));
            for (var i = 0; i < nodes.length; i++) {
              if (boxOf(nodes[i])) return nodes[i];
            }
            return null;
          }
          function findConfirm() {
            function text(b){ return String(b.innerText || b.textContent || b.value || '').trim().toLowerCase(); }
            var buttons = Array.prototype.slice.call(document.querySelectorAll('button, input[type="submit"]'));
            for (var i = 0; i < buttons.length; i++) {
              if (buttons[i].disabled) continue;
              if (text(buttons[i]).indexOf('confirm') >= 0) return buttons[i];
            }
            return null;
          }
          function findResult() {
            var words = ['receipt number','receipt no','payment successful','declined','unsuccessful','payment failed','thank you for your payment','transaction approved','not approved','payment complete','could not be processed'];
            var all = document.body ? document.body.querySelectorAll('*') : [];
            for (var i = 0; i < all.length; i++) {
              var el = all[i];
              if (el.children && el.children.length > 8) continue;
              var t = String(el.innerText || '').trim().toLowerCase();
              if (t.length < 4 || t.length > 240) continue;
              for (var w = 0; w < words.length; w++) {
                if (t.indexOf(words[w]) >= 0) return el;
              }
            }
            return null;
          }
          var el = null;
          var used = want;
          if (want === 'result') el = findResult();
          else if (want === 'confirm') el = findConfirm();
          else {
            el = findCheck();
            if (el) used = 'check';
            else { el = findConfirm(); used = 'confirm'; }
          }
          if (!el) return JSON.stringify({found:false});
          var innerH = window.innerHeight || 1;
          var innerW = window.innerWidth || 1;
          var box = el.getBoundingClientRect();
          var targetY = window.scrollY + box.top - (innerH * 0.12);
          try { window.scrollTo(0, Math.max(0, targetY)); } catch (e) {}
          box = el.getBoundingClientRect();
          return JSON.stringify({
            found: true,
            kind: used,
            x: box.left / innerW,
            y: box.top / innerH,
            width: box.width / innerW,
            height: box.height / innerH
          });
        })()
        """
        guard let raw = await runJS(js),
              let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["found"] as? Bool == true else {
            return nil
        }
        let kindRaw = object["kind"] as? String ?? kind
        let mapped: WayHandoffHighlight.Kind
        switch kindRaw {
        case "check": mapped = .check
        case "result": mapped = .result
        default: mapped = .confirm
        }
        return WayHandoffHighlight(
            x: object["x"] as? Double ?? 0,
            y: object["y"] as? Double ?? 0,
            width: object["width"] as? Double ?? 0,
            height: object["height"] as? Double ?? 0,
            kind: mapped
        )
    }

    /// A look-only photograph of the page as it is right now.
    ///
    /// Nothing about the payment changes to produce it — the WebView stays
    /// exactly where it is, at exactly the size the form is being filled at.
    /// Taken at the same width as the PPSR verdict photos, so a receipt line
    /// is as legible as a verdict.
    func snapshot() async -> UIImage? {
        guard let webView else { return nil }
        let config = WKSnapshotConfiguration()
        config.rect = webView.bounds
        config.snapshotWidth = NSNumber(value: Double(PPSRWebSession.captureWidth))
        return try? await webView.takeSnapshot(configuration: config)
    }

    /// One line saying what the page shows right now, for the live pane.
    /// Read-only: nothing on the page is touched to produce it.
    func readSummaryLine() async -> String? {
        await readPage()?.summaryLine
    }

    // MARK: - Session

    /// Builds the one incognito WebView, routed the way every other session in
    /// the app is routed: through `NetworkController`, never quietly down the
    /// phone's own network.
    private func makeWebView() async -> WKWebView? {
        if let webView { return webView }
        // Mirror PPSRWebSession: authorize before the WebView exists so the
        // first load cannot race a route that has not been claimed yet.
        do {
            _ = try await NetworkController.shared.authorizeTraffic()
            configuredRouteGeneration = NetworkController.shared.routeGeneration
        } catch {
            note("Route blocked — \(error.localizedDescription)")
            return nil
        }
        let config = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = NetworkController.shared.webKitProxyConfigurations
        config.websiteDataStore = store
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        // Everything every other session in the app gets, and this one did not:
        // the device signals that have to agree with the header, the content
        // rules, and the HTTPS and referrer policy.
        await BrowserSessionConfigurator.configure(
            config,
            protection: trackingLevel,
            identity: identity
        )

        // The page's own script errors, captured as they happen. A page that
        // renders nothing but a logo has almost always thrown, and without
        // this there is no way to see it from inside the app.
        config.userContentController.addUserScript(
            WKUserScript(
                source: Self.scriptErrorRecorder,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )

        let size = BrowserSessionConfigurator.laneSize(
            for: identity,
            window: DeviceLayout.windowSize
        )
        let webView = WKWebView(
            frame: CGRect(origin: .zero, size: size),
            configuration: config
        )
        webView.customUserAgent = identity.userAgent
        webView.navigationDelegate = self
        self.webView = webView
        self.dataStore = store
        return webView
    }

    /// Records the first thing the page's own scripts complained about.
    private static let scriptErrorRecorder = """
    (function () {
      try {
        if (window.__wayFirstError !== undefined) return;
        window.__wayFirstError = '';
        window.addEventListener('error', function (e) {
          if (window.__wayFirstError) return;
          var where = (e && e.filename) ? (' @ ' + String(e.filename).split('/').pop()) : '';
          window.__wayFirstError = String((e && e.message) || 'script error') + where;
        }, true);
        window.addEventListener('unhandledrejection', function (e) {
          if (window.__wayFirstError) return;
          window.__wayFirstError = 'unhandled promise rejection: ' + String((e && e.reason) || '');
        });
      } catch (e) {}
    })();
    """

    // MARK: - What the page actually did

    nonisolated func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        let code = (navigationResponse.response as? HTTPURLResponse)?.statusCode
        let isMain = navigationResponse.isForMainFrame
        Task { @MainActor in
            if isMain, let code { self.mainStatusCode = code }
        }
        decisionHandler(.allow)
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!
    ) {
        Task { @MainActor in self.redirectCount += 1 }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        let detail = error.localizedDescription
        Task { @MainActor in self.loadFailure = detail }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        let detail = error.localizedDescription
        Task { @MainActor in self.loadFailure = detail }
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor in
            self.loadFailure = "the page's own process stopped (it ran out of memory or crashed)"
        }
    }

    /// Ends the session and erases everything it stored.
    func tearDown() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView = nil
        mainStatusCode = nil
        redirectCount = 0
        loadFailure = nil
        configuredRouteGeneration = 0
        guard let store = dataStore else { return }
        dataStore = nil
        IncognitoShredder.shared.shredDetached(store, label: "way")
    }

    private func phase(_ text: String) {
        onPhase?(text)
    }

    private func note(_ text: String) {
        onNote?(text)
    }

    /// What was actually on the page when a wait gave up, so a refusal says
    /// where the page stopped instead of leaving a white screen unexplained.
    ///
    /// Reports the transport side too — the response code, the redirects, a
    /// failed load, and the first error the page's own scripts threw. A blank
    /// page used to be indistinguishable from a blocked one; now it names its
    /// own cause.
    private func pageDiagnosis() async -> String {
        var parts: [String] = []

        if let loadFailure {
            parts.append("the load failed: \(loadFailure)")
        }
        if let mainStatusCode, mainStatusCode != 200 {
            parts.append("HTTP \(mainStatusCode)")
        }
        if redirectCount > 0 {
            parts.append("\(redirectCount) redirect(s)")
        }

        guard let signals = await readSignals() else {
            parts.append("the page could not be read")
            return " — " + parts.joined(separator: "; ")
        }

        if signals.hasHandoffForm {
            parts.append("still on the sign-in handoff page (\(Self.clipped(signals.url)))")
        } else if signals.appChildren == 0 {
            parts.append("the page never rendered its app (title \"\(Self.clipped(signals.title))\")")
        } else {
            parts.append("the app rendered but the form never appeared (title \"\(Self.clipped(signals.title))\")")
        }

        if !signals.scriptError.isEmpty {
            parts.append("the page's own script failed: \(Self.clipped(signals.scriptError))")
        }
        if !signals.url.isEmpty {
            parts.append("at \(Self.clipped(signals.url))")
        }

        return " — " + parts.joined(separator: "; ")
    }

    // MARK: - Reading the page

    /// Everything the page says about itself, in one read.
    ///
    /// Read-only, always: nothing here focuses, scrolls or clicks. The live
    /// pane calls it once a second while a payment is going, and a read that
    /// moved the page would move the boxes under the form being filled.
    private static let readPageJS = """
    (function(){
      var appRoot = \(PayWayWebSession.jsQuoted(PayWayWebSession.appRoot));
      var detailsSel = \(PayWayWebSession.jsQuoted(PayWayWebSession.detailsForm));
      var confirmSel = \(PayWayWebSession.jsQuoted(PayWayWebSession.confirmForm));
      var readySel = \(PayWayWebSession.jsQuoted(PayWayWebSession.detailsReady));
      var robotSel = \(PayWayWebSession.jsQuoted(PayWayWebSession.securityCheckSelector));
      function visible(el, min) {
        if (!el || !el.getBoundingClientRect) return false;
        var b = el.getBoundingClientRect();
        if (b.width < min || b.height < min) return false;
        try {
          var cs = window.getComputedStyle(el);
          if (cs && (cs.visibility === 'hidden' || cs.display === 'none')) return false;
        } catch (e) {}
        return true;
      }
      function text(el) { return String(el.innerText || el.textContent || el.value || '').trim(); }
      function labelFor(el) {
        var t = '';
        try {
          if (el.id) { var l = document.querySelector('label[for="' + el.id + '"]'); if (l) t = text(l); }
          if (!t && el.closest) { var p = el.closest('label'); if (p) t = text(p); }
          if (!t) t = el.getAttribute('aria-label') || el.getAttribute('placeholder') || '';
          if (!t) { var by = el.getAttribute('aria-labelledby'); if (by) { var lb = document.getElementById(by); if (lb) t = text(lb); } }
        } catch (e) {}
        return String(t).trim().slice(0, 60);
      }
      var fields = [];
      var inputs = document.querySelectorAll('input, select, textarea');
      for (var i = 0; i < inputs.length && fields.length < 40; i++) {
        var el = inputs[i];
        var type = String(el.getAttribute('type') || (el.tagName === 'SELECT' ? 'select' : (el.tagName === 'TEXTAREA' ? 'textarea' : 'text'))).toLowerCase();
        if (type === 'hidden' || type === 'submit' || type === 'button' || type === 'image') continue;
        var value = '';
        try {
          if (el.tagName === 'SELECT') { var o = el.options[el.selectedIndex]; value = o ? String(o.value || o.textContent || '') : ''; }
          else if (type === 'checkbox' || type === 'radio') { value = el.checked ? 'on' : ''; }
          else { value = String(el.value || ''); }
        } catch (e) {}
        fields.push({
          id: el.id || '',
          name: el.getAttribute('name') || '',
          autocomplete: el.getAttribute('autocomplete') || '',
          type: type,
          label: labelFor(el),
          value: value.slice(0, 80),
          visible: visible(el, 2),
          disabled: !!el.disabled
        });
      }
      var buttons = [];
      var found = document.querySelectorAll('button, input[type="submit"], [role="button"]');
      for (var j = 0; j < found.length && buttons.length < 20; j++) {
        var b = found[j];
        var lab = text(b) || b.getAttribute('aria-label') || '';
        if (!lab) continue;
        buttons.push({ label: lab.slice(0, 60), enabled: !b.disabled && b.getAttribute('aria-disabled') !== 'true', visible: visible(b, 2) });
      }
      var alerts = [];
      var seen = {};
      function collect(sel, strong) {
        var nodes = document.querySelectorAll(sel);
        for (var k = 0; k < nodes.length && alerts.length < 12; k++) {
          var a = nodes[k];
          if (!visible(a, 2)) continue;
          var t = String(a.innerText || a.textContent || a.validationMessage || '').trim();
          if (!t || seen[t]) continue;
          seen[t] = true;
          alerts.push({ text: t.slice(0, 240), strong: strong });
        }
      }
      collect('[role="alert"], .error, .errors, .alert-danger, .invalid-feedback, .field-error, .validation-error, .has-error, .text-danger', true);
      collect('.help-block, .alert-warning, .notice, .warning', false);
      var robot = null;
      var rnodes = document.querySelectorAll(robotSel);
      if (rnodes.length) {
        var drawn = false, kind = 'unknown';
        for (var r = 0; r < rnodes.length; r++) {
          var n = rnodes[r];
          var hint = String((n.getAttribute('src') || '') + ' ' + (n.getAttribute('class') || '') + ' ' + (n.id || '')).toLowerCase();
          if (hint.indexOf('hcaptcha') >= 0 || hint.indexOf('h-captcha') >= 0) kind = 'hCaptcha';
          else if (hint.indexOf('cloudflare') >= 0 || hint.indexOf('turnstile') >= 0) kind = 'Turnstile';
          else if (hint.indexOf('recaptcha') >= 0 || n.hasAttribute('data-sitekey')) kind = 'reCAPTCHA';
          if (visible(n, 8)) drawn = true;
        }
        var answered = false;
        var answers = document.querySelectorAll('[name="g-recaptcha-response"], [name="h-captcha-response"], [name="cf-turnstile-response"]');
        for (var q = 0; q < answers.length; q++) { if (String(answers[q].value || '').length > 0) { answered = true; break; } }
        robot = { visible: drawn, kind: kind, answered: answered };
      }
      var frames = [];
      var iframes = document.querySelectorAll('iframe');
      for (var f = 0; f < iframes.length && frames.length < 12; f++) {
        var src = String(iframes[f].getAttribute('src') || '');
        var host = '';
        try { host = src ? (new URL(src, location.href)).host : (iframes[f].getAttribute('title') || 'inline'); } catch (e) { host = 'unreadable'; }
        if (host && frames.indexOf(host) < 0) frames.push(host);
      }
      var app = document.querySelector(appRoot);
      return JSON.stringify({
        url: location.href || '',
        title: document.title || '',
        appChildren: app ? (app.childElementCount || 0) : 0,
        handoff: !!document.querySelector('form[name="paywayHandoffForm"]'),
        detailsForm: !!document.querySelector(detailsSel),
        confirmForm: !!document.querySelector(confirmSel),
        referenceBox: !!document.querySelector(readySel),
        fields: fields,
        buttons: buttons,
        alerts: alerts,
        robot: robot,
        frames: frames,
        text: String((document.body ? document.body.innerText : '') || '').slice(0, 20000),
        scriptError: String(window.__wayFirstError || '')
      });
    })()
    """

    /// What the page reports about itself right now, or nil when there is no
    /// page or it could not be read.
    private func readSignals() async -> PayWayPageSignals? {
        guard let raw = await runJS(Self.readPageJS), let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return PayWayPageSignals(json: object)
    }

    /// The compact read of the page right now.
    private func readPage() async -> PayWayPageRead? {
        guard let signals = await readSignals() else { return nil }
        let read = PayWayPageRead(signals: signals)
        latestRead = read
        return read
    }

    // MARK: - Page driving

    /// Waits for the details form, giving up early on a page that has drawn
    /// something other than the form and then stopped changing.
    ///
    /// Three things end this wait: the reference box appearing, the budget
    /// running out, or the page settling into a rendered state that has no
    /// reference box in it. The last is the one that matters — it used to cost
    /// a silent minute per card.
    private func waitForDetailsForm() async -> Bool {
        let deadline = Date().addingTimeInterval(Self.formTimeout)
        var emptySince: Date?
        var lastFingerprint = ""
        var lastProgressNote = Date()

        while Date() < deadline && !Task.isCancelled {
            guard let signals = await readSignals() else {
                try? await Task.sleep(for: .milliseconds(400))
                continue
            }
            if signals.hasReferenceBox { return true }

            // A handoff page that did not forward itself is a page that will
            // wait forever. Push it through rather than time out on it.
            if signals.hasHandoffForm {
                note("The PayWay sign-in handoff did not forward itself — submitting it")
                await submitHandoff()
                try? await Task.sleep(for: .milliseconds(600))
                continue
            }

            // Rendered, has text, but no form. Give it the grace period to
            // change its mind, and restart the clock whenever it does.
            let text = signals.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasRendered = signals.appChildren > 0 || !text.isEmpty
            if hasRendered {
                let fingerprint = "\(signals.appChildren)|\(text.prefix(300))"
                if fingerprint != lastFingerprint {
                    lastFingerprint = fingerprint
                    emptySince = Date()
                } else if let since = emptySince,
                          Date().timeIntervalSince(since) >= Self.renderedButEmptyGrace {
                    note(
                        "The PayWay page rendered with no payment form and did not change for "
                        + "\(Int(Self.renderedButEmptyGrace))s — giving up instead of waiting out the minute"
                    )
                    return false
                }
            } else {
                emptySince = nil
                lastFingerprint = ""
            }

            if Date().timeIntervalSince(lastProgressNote) >= 5 {
                lastProgressNote = Date()
                let what = hasRendered
                    ? "showing \"\(Self.clipped(signals.title))\""
                    : "still blank"
                note("Still waiting for the PayWay form — \(what)")
            }

            try? await Task.sleep(for: .milliseconds(400))
        }
        return false
    }

    /// Submits the biller's self-submitting handoff form by hand.
    private func submitHandoff() async {
        _ = await runJS("""
        (function(){
          var form = document.querySelector('form[name="paywayHandoffForm"]') || document.forms[0];
          if (!form) return 'none';
          try { form.submit(); return 'sent'; } catch (e) { return 'refused'; }
        })()
        """)
    }

    private func waitFor(selector: String, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline && !Task.isCancelled {
            if await runJS("!!document.querySelector(\(Self.jsQuoted(selector)))") == "true" {
                return true
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        return false
    }

    /// True once the page reads as the review step — by its structure, its
    /// own form first.
    private func waitForReviewPage(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline && !Task.isCancelled {
            if let read = await readPage(), read.step == .review { return true }
            try? await Task.sleep(for: .milliseconds(400))
        }
        return false
    }

    /// Presses the page's payment option onto Credit Card.
    ///
    /// The card fieldsets render only for that option; the page starts with
    /// it selected, so this is a correction for a page that arrived without
    /// it, not a change of what is being paid with.
    private func ensureCreditCardOption() async {
        let js = """
        (function(){
          var radio = document.querySelector('input[type="radio"][name="paymentOption"][value="CREDIT_CARD"]');
          if (!radio || radio.checked) return 'ok';
          try { radio.click(); } catch (e) { return 'refused'; }
          try { radio.dispatchEvent(new Event('change', {bubbles:true})); } catch (e) {}
          return 'ok';
        })()
        """
        _ = await runJS(js)
    }

    // MARK: - Filling

    /// Finds each of the seven boxes by its rule, and reads a box back.
    ///
    /// The exact place first, always. A strict box that is not there is
    /// reported missing and nothing else is tried for it; a box that may move
    /// is looked for by each of its fallbacks in turn. Values never appear in
    /// this script — they arrive as arguments.
    private static let locatorJS = """
    function findByStrategy(s) {
      try {
        if (s.type === 'name') { var els = document.getElementsByName(s.value); return els.length ? els[0] : null; }
        if (s.type === 'placeholder') { return document.querySelector('input[placeholder*="' + s.value + '" i], textarea[placeholder*="' + s.value + '" i]'); }
        if (s.type === 'autocomplete') { return document.querySelector('input[autocomplete="' + s.value + '"]'); }
        if (s.type === 'css') { return document.querySelector(s.value); }
        if (s.type === 'label') {
          var want = String(s.value).toLowerCase();
          var labels = document.querySelectorAll('label');
          for (var j = 0; j < labels.length; j++) {
            var txt = String(labels[j].textContent || '').trim().toLowerCase();
            if (txt.indexOf(want) < 0) continue;
            var forId = labels[j].getAttribute('for');
            var el = forId ? document.getElementById(forId) : labels[j].querySelector('input, textarea, select');
            if (el) return el;
          }
        }
      } catch (e) {}
      return null;
    }
    function locate(spec) {
      var el = null;
      try { el = document.querySelector(spec.exact); } catch (e) {}
      if (el) return { el: el, how: 'exact' };
      if (spec.strict) return { el: null, how: 'missing' };
      var fallbacks = spec.fallbacks || [];
      for (var i = 0; i < fallbacks.length; i++) {
        var found = findByStrategy(fallbacks[i]);
        if (found && !found.disabled) return { el: found, how: 'fallback:' + fallbacks[i].type };
      }
      return { el: null, how: 'missing' };
    }
    function readBack(el) {
      if (!el) return null;
      if (el.tagName === 'SELECT') { var o = el.options[el.selectedIndex]; return o ? String(o.value || o.textContent || '') : ''; }
      return String(el.value || '');
    }
    """

    /// Where the page-side locator found one box, and what it held afterwards.
    private struct FieldPlacement {
        /// `exact`, `fallback:<how>`, or `missing`.
        let how: String
        let value: String?
    }

    /// Fills the seven boxes the live page has — no email; the biller's
    /// payment option is pressed on before this runs.
    ///
    /// Every box is located before any is typed into: a form with one box out
    /// of place gets nothing typed into the other six. Values travel as named
    /// arguments, never as interpolated script, so an unusual name or value
    /// cannot break out of the command. They go in through the element's own
    /// native setter and are followed by the input and change events, so a
    /// page script watching the boxes sees a person typing. Should a box turn
    /// out to be a list, the exact value is chosen when it exists, then the
    /// two-digit, bare and four-digit shapes.
    private func fillFields(for charge: PayWayCharge) async -> [PayWayFormField: FieldPlacement] {
        guard let webView else { return [:] }
        let body = """
        \(Self.locatorJS)
        function fire(el, type) { try { el.dispatchEvent(new Event(type, {bubbles: true})); } catch (e) {} }
        function setValue(el, val) {
          var proto = el.tagName === 'SELECT' ? HTMLSelectElement.prototype
                    : el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype
                    : HTMLInputElement.prototype;
          var desc = Object.getOwnPropertyDescriptor(proto, 'value');
          try { el.focus(); } catch (e) {}
          if (desc && desc.set) { desc.set.call(el, val); } else { el.value = val; }
          fire(el, 'input'); fire(el, 'change'); fire(el, 'keyup');
          try { el.blur(); } catch (e) {}
        }
        function setField(el, val) {
          if (el.tagName === 'SELECT') {
            var opts = Array.prototype.map.call(el.options || [], function (o) { return String(o.value); });
            var s = String(val), n = parseInt(val, 10);
            var shapes = [s, ('0' + n).slice(-2), String(n), String(2000 + n)];
            var pick = shapes.filter(function (v) { return opts.indexOf(v) >= 0; })[0];
            setValue(el, pick !== undefined ? pick : s);
            return;
          }
          setValue(el, String(val));
        }
        var placed = {};
        var anyMissing = false;
        for (var i = 0; i < specs.length; i++) {
          var place = locate(specs[i]);
          placed[specs[i].key] = place;
          if (!place.el) anyMissing = true;
        }
        var out = {};
        for (var k = 0; k < specs.length; k++) {
          var key = specs[k].key;
          var where = placed[key];
          if (!where.el || anyMissing) { out[key] = { how: where.how, value: null }; continue; }
          var val = values[key];
          if (val === undefined || val === null) { out[key] = { how: where.how, value: readBack(where.el) }; continue; }
          setField(where.el, val);
          out[key] = { how: where.how, value: readBack(where.el) };
        }
        return out;
        """
        let specs = PayWayFormField.allCases.map(\.locatorSpec)
        do {
            let result = try await webView.callAsyncJavaScript(
                body,
                arguments: ["specs": specs, "values": charge.valuesByField],
                in: nil,
                contentWorld: .defaultClient
            )
            return Self.placements(from: result)
        } catch {
            note("The payment form could not be filled: \(error.localizedDescription)")
            return [:]
        }
    }

    /// Reads every box back, by the same rules it was found by.
    private func readBackFields() async -> [PayWayFormField: String?] {
        guard let webView else { return [:] }
        let body = """
        \(Self.locatorJS)
        var out = {};
        for (var i = 0; i < specs.length; i++) {
          var place = locate(specs[i]);
          out[specs[i].key] = { how: place.how, value: place.el ? readBack(place.el) : null };
        }
        return out;
        """
        let specs = PayWayFormField.allCases.map(\.locatorSpec)
        do {
            let result = try await webView.callAsyncJavaScript(
                body,
                arguments: ["specs": specs],
                in: nil,
                contentWorld: .defaultClient
            )
            return Self.placements(from: result).mapValues(\.value)
        } catch {
            return [:]
        }
    }

    private static func placements(from result: Any?) -> [PayWayFormField: FieldPlacement] {
        guard let dict = result as? [String: Any] else { return [:] }
        var placements: [PayWayFormField: FieldPlacement] = [:]
        for field in PayWayFormField.allCases {
            let entry = dict[field.rawValue] as? [String: Any]
            placements[field] = FieldPlacement(
                how: entry?["how"] as? String ?? "missing",
                value: entry?["value"] as? String
            )
        }
        return placements
    }

    /// Presses the button whose label carries a word — Next on the details
    /// form, Confirm Payment on the review form.
    ///
    /// Each button is looked for inside its form's containers first (both id
    /// shapes the page renders), falling back to the form's own submit button,
    /// and only then to the whole document — a label match anywhere beats a
    /// guess, and a container match beats both. Disabled buttons are skipped,
    /// so a page still processing the first press is never double-pressed.
    ///
    /// Whatever box still has focus is blurred first. The recording shows Next
    /// pressed twice; a first press that mostly serves to close the keyboard
    /// and validate the last box is the likeliest reason.
    private func pressButton(inForm form: String, labelled word: String) async -> Bool {
        let js = """
        (function(){
          var word = \(Self.jsQuoted(word.lowercased()));
          function text(b){ return String(b.innerText || b.textContent || b.value || '').trim().toLowerCase(); }
          function pick(buttons){
            return buttons.filter(function(b){ return text(b).indexOf(word) >= 0; })[0]
                  || buttons.filter(function(b){ return (b.getAttribute('type') || 'submit').toLowerCase() === 'submit'; })[0]
                  || null;
          }
          try { if (document.activeElement) document.activeElement.blur(); } catch (e) {}
          var containers = Array.prototype.slice.call(document.querySelectorAll(\(Self.jsQuoted(form))));
          var scopes = containers.length ? containers : [document];
          scopes.push(document);
          for (var i = 0; i < scopes.length; i++) {
            var buttons = Array.prototype.slice.call(scopes[i].querySelectorAll('button, input[type="submit"]'))
                                  .filter(function(b){ return !b.disabled; });
            var button = pick(buttons);
            if(!button) continue;
            try { button.scrollIntoView({block: 'center'}); } catch (e) {}
            try { button.click(); } catch (e) { continue; }
            return 'pressed';
          }
          return containers.length ? 'no-button' : 'no-form';
        })()
        """
        return await runJS(js) == "pressed"
    }

    /// What the details form is complaining about, if anything.
    ///
    /// The page's own error elements first; failing those, any line that has
    /// appeared since the form was filled and reads like a complaint. Nil when
    /// the page is simply quiet.
    private func formComplaint(baseline: String) async -> String? {
        let js = """
        (function(){
          var sel = '[role="alert"], .error, .errors, .alert-danger, .invalid-feedback, .help-block, .field-error, .validation-error, .has-error, .text-danger, [aria-invalid="true"]';
          var parts = [];
          Array.prototype.forEach.call(document.querySelectorAll(sel), function(el){
            var t = String(el.innerText || el.textContent || el.validationMessage || '').trim();
            if (t && parts.indexOf(t) < 0) parts.push(t);
          });
          return parts.join(' | ');
        })()
        """
        if let explicit = await runJS(js), !explicit.isEmpty {
            return Self.clipped(PayWayPageText.maskingLongDigitRuns(explicit))
        }
        guard let text = await bodyText() else { return nil }
        let before = PayWayPageText.lineSet(baseline)
        for line in PayWayPageText.lines(text) where !before.contains(line) {
            let lowered = line.lowercased()
            if PayWayPageWords.complaint.contains(where: { lowered.contains($0) }) {
                return Self.clipped(PayWayPageText.maskingLongDigitRuns(line))
            }
        }
        return nil
    }

    /// Polls the page for a verdict after Confirm Payment was pressed.
    ///
    /// Where the page is comes from its structure — the review form still
    /// there, or gone. What the bank said comes from its words, and only words
    /// that were not already on the review page count: a page can carry
    /// "declined" in its small print, and the review page prints "Payment
    /// Reference" as a heading, which is exactly how a payment used to be
    /// called paid before it was confirmed. Decline words are checked before
    /// success words, because "your payment was unsuccessful" contains a
    /// success word inside it. A receipt number found on a receipt page
    /// becomes the receipt line.
    ///
    /// A complaint that appears while the review form is still showing means
    /// the confirmation itself was refused — the security check, most likely
    /// — and the payment never started. That is a clean failure, not an
    /// unknown: the page would have left for a receipt or a decline if the
    /// transaction had gone anywhere.
    /// - Parameters:
    ///   - baseline: the review page before Confirm, for the verdict words.
    ///   - refusalBaseline: the review page as it stood the moment Confirm was
    ///     pressed, for the refusal words. Defaults to `baseline`; the handoff
    ///     passes a later reading so a robot check's own wording is not read
    ///     as the biller turning the payment away.
    private func readVerdict(baseline: String, refusalBaseline: String? = nil) async -> PayWayPaymentOutcome {
        let before = PayWayPageText.lineSet(baseline)
        let refusalBefore = refusalBaseline.map(PayWayPageText.lineSet) ?? before
        let deadline = Date().addingTimeInterval(Self.verdictTimeout)
        while Date() < deadline && !Task.isCancelled {
            if let signals = await readSignals() {
                let read = PayWayPageRead(signals: signals)
                latestRead = read
                let lines = PayWayPageText.lines(signals.text)
                let fresh = lines.filter { !before.contains($0) }
                if let line = PayWayPageText.firstLine(matching: PayWayPageWords.decline, in: fresh) {
                    return .declined(reason: Self.clipped(PayWayPageText.maskingLongDigitRuns(line)))
                }
                let onReview = read.step == .review
                if onReview {
                    let freshSinceConfirm = lines.filter { !refusalBefore.contains($0) && !before.contains($0) }
                    if let line = PayWayPageText.firstLine(matching: PayWayPageWords.confirmRefusal, in: freshSinceConfirm) {
                        return .failed(
                            reason: "PayWay refused the confirmation before any money moved: "
                                + Self.clipped(PayWayPageText.maskingLongDigitRuns(line))
                        )
                    }
                } else {
                    let receiptNumberLine = read.facts.receiptNumber.map { "Receipt number \($0)" }
                    if let line = PayWayPageText.firstLine(matching: PayWayPageWords.success, in: fresh) {
                        return .paid(receiptLine: receiptNumberLine ?? Self.clipped(line))
                    }
                    let whereabouts = (signals.title + " " + signals.url).lowercased()
                    if whereabouts.contains("receipt") {
                        return .paid(receiptLine: receiptNumberLine ?? (signals.title.isEmpty ? nil : signals.title))
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return .undetermined
    }

    private func bodyText() async -> String? {
        await runJS("(document.body ? document.body.innerText : '') || ''")
    }

    private func runJS(_ js: String) async -> String? {
        guard let webView else { return nil }
        let raw = try? await webView.evaluateJavaScript(js)
        if let string = raw as? String { return string }
        if let number = raw as? NSNumber { return number.boolValue ? "true" : "false" }
        if let bool = raw as? Bool { return bool ? "true" : "false" }
        return nil
    }

    // MARK: - Text

    /// A page can write a long line, and the log has to stay readable.
    nonisolated private static func clipped(_ line: String) -> String {
        PayWayPageText.clipped(line)
    }

    nonisolated private static func jsQuoted(_ value: String) -> String {
        var escaped = value
        escaped = escaped.replacingOccurrences(of: "\\", with: "\\\\")
        escaped = escaped.replacingOccurrences(of: "\"", with: "\\\"")
        escaped = escaped.replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }
}
