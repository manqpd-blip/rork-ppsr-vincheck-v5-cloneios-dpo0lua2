import Foundation
import UIKit

/// Processes cards one at a time through the PayWay biller page, strictly in
/// the order given.
///
/// The same discipline the tokenisation runner keeps, for the same reasons:
/// nothing here may ever run two cards at once, a card is never *sent* twice,
/// and a payment whose answer has not finished arriving is left as unclear —
/// never guessed into a verdict, because the one wrong answer a payment can
/// produce is "declined" when the money actually moved.
@MainActor
final class PayWayRunner {
    struct Tally: Sendable, Equatable {
        var paid = 0
        var declined = 0
        var failed = 0
        var undetermined = 0

        var total: Int { paid + declined + failed + undetermined }
    }

    private(set) var tally = Tally()

    /// Set when the page refused everything before a single card was tried.
    ///
    /// Every card in the run would be refused the same way, so the run stops
    /// and says so once instead of marching a whole library past a page that
    /// was never going to load.
    private(set) var abortReason: String?

    var onLog: ((String, LogEntry.Level) -> Void)?
    /// Called after a card settles, for saving and progress.
    var onCardFinished: ((TestCard) -> Void)?
    /// Told what the page is doing right now, for the live view.
    var onPhase: ((String) -> Void)?
    /// A framed PayWay result photo, for the debug album.
    var onProofScreenshot: ((DebugScreenshot) -> Void)?
    /// After the proof pause, so the app can return to Working Cards.
    ///
    /// Fired once the card has settled and is back in the list, not the moment
    /// the proof pause ends. Inside the attempt the card is still busy, so it
    /// is not in Working Cards at all, and a scroll to it there finds nothing.
    var onHandoffReturned: ((String) -> Void)?
    /// Told once a payment has the PayWay page fully drawn in front of it.
    ///
    /// Only the payment sessions fire this — never the reachability probe,
    /// whose page is torn down at once. The view model raises the global live
    /// watch from it, so the page pops up wherever in the app the user is.
    var onPageReady: (() -> Void)?

    /// The card a handoff wants shown once its attempt has settled.
    private var pendingReturnCardID: String?
    /// Where a record goes. The store by default; tests replace this.
    var recordSink: (WayPaymentRecord) -> Void = { WayPaymentRecordStore.shared.append($0) }
    /// Which way a payment is being made right now.
    ///
    /// The live view needs this: the direct route has no page, so a blank
    /// watch pane there is correct rather than broken, and it must say so
    /// instead of implying the next page has not rendered yet.
    nonisolated enum Route: Sendable, Equatable {
        /// Talking to the biller's own service. Nothing to photograph.
        case direct
        /// Driving the biller's page in a browser.
        case page
    }

    /// The route in use, or nil when nothing is running.
    private(set) var route: Route?

    /// Builds the one page session a payment falls back to. Injectable so a
    /// test never touches the real page.
    var makeSession: (Int) -> PayWayWebSession = { PayWayWebSession(attempt: $0) }

    /// Builds the direct session a payment normally runs through. Injectable
    /// for the same reason.
    var makeDirectSession: (Int) -> PayWayDirectSession = { PayWayDirectSession(attempt: $0) }

    /// Counts attempts across the run, so each one presents a different
    /// identity from the payment shortlist.
    private var attemptCount = 0

    /// True when this run exists to prove a payment can complete.
    ///
    /// Changes nothing about how the payment is made — that is the entire
    /// point, since a proving payment that took a special path would prove
    /// only that the special path works. It marks the record, so a deliberate
    /// $50 is never mistaken for an unexplained charge.
    var isProvingRun = false

    /// The session paying right now, for the live view to photograph. Nil
    /// between cards and whenever nothing is running.
    private(set) var currentSession: PayWayWebSession?

    /// A look-only picture of the page being paid on, or nil between cards.
    func snapshot() async -> UIImage? {
        await currentSession?.snapshot()
    }

    /// One line saying what the page shows right now, or nil between cards
    /// and on the direct route. Read-only: nothing on the page is touched.
    func pageSummaryLine() async -> String? {
        await currentSession?.readSummaryLine()
    }

    /// Runs every card, one after another, until done, paused, stopped or
    /// cancelled.
    ///
    /// - Returns: The final tallies. A pause waits in place; a stop or a task
    ///   cancellation ends the run early. Both are clean endings, never
    ///   thrown errors.
    func run(
        cards: [TestCard],
        amount: WayAmount,
        isPaused: () -> Bool,
        isStopped: () -> Bool
    ) async -> Tally {
        tally = Tally()
        abortReason = nil

        // Checked once, before a single cent is at stake. A page that will not
        // load used to be discovered one card at a time, every card of it
        // filed as a failure it did not earn.
        onPhase?("Checking PayWay")
        route = .direct
        let direct = makeDirectSession(0)
        direct.onNote = { [weak self] note in self?.onLog?(note, .info) }
        let directProblem = await direct.probe()
        if directProblem == nil {
            onLog?("PayWay is using the direct route — the biller's own service, no page to render.", .info)
        } else {
            // The direct route is the normal way in, but it is not the only
            // one. A failure here is only fatal if the page cannot be reached
            // either, so the page is asked before the whole run is abandoned.
            onLog?("The direct PayWay route is unavailable (\(directProblem ?? "")) — checking the page instead", .warning)
            route = .page
            let probe = makeSession(0)
            probe.onNote = { [weak self] note in self?.onLog?(note, .info) }
            currentSession = probe
            let probeResult = await probe.probePage()
            currentSession = nil
            if let reason = probeResult {
                abortReason = reason
                route = nil
                onPhase?("")
                onLog?("Nothing was sent — neither route reached PayWay. The page said: \(reason).", .error)
                return tally
            }
        }

        for card in cards {
            while isPaused() && !isStopped() && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
            }
            if isStopped() || Task.isCancelled { break }
            await process(card, amount: amount)
            onCardFinished?(card)
            // The busy spinner is off and the badge is on by now, so the card is
            // back where the return wants to scroll to.
            if let returnTo = pendingReturnCardID {
                pendingReturnCardID = nil
                onHandoffReturned?(returnTo)
            }
            if abortReason != nil { break }
        }
        route = nil
        onPhase?("")
        return tally
    }

    /// One card, start to finish. The only way a card is ever paid.
    private func process(_ card: TestCard, amount: WayAmount) async {
        // Busy, not judged. A payment is not a PPSR check, so the card shows a
        // spinner and is put back exactly as it was found — whatever the bank
        // says. What the bank said lands on the card as a badge instead.
        let endBusy = card.beginBusy()
        defer { endBusy() }

        let shown = CardDigits.grouped(card.number)
        // One seven-digit reference per attempt: the shape the biller
        // requires, and what makes two attempts on the same card
        // distinguishable, to the biller and in the records.
        let reference = Self.makeReference()
        let name = Self.cardholderName(for: card)
        let attemptClock = Stopwatch()
        // Everything the attempt says, timed from its own start. Every note and
        // phase goes in here as well as to the run log, so a payment can be
        // read back on its own later without hunting through a whole run's log
        // for the twenty lines that belonged to it.
        var trace: [WayTraceLine] = []
        func traceLine(_ level: WayTraceLine.Level, _ text: String) {
            trace.append(WayTraceLine(atMs: attemptClock.elapsedMs, level: level, text: text))
        }
        let log = { [weak self] (message: String, level: LogEntry.Level) in
            self?.onLog?(message, level)
        }
        /// Said in the run log and written into this payment's own trace.
        func say(_ message: String, _ level: LogEntry.Level) {
            log(message, level)
            traceLine(level == .error ? .failure : level == .warning ? .warning : .note, message)
        }

        // Gathered as the attempt runs and read at the end, so the record can
        // say which way the payment actually went and what each step cost.
        var steps: [WayPaymentStep] = []
        var usedRoute: WayPaymentRoute = .direct
        var fallbackReason: String?
        var pageFrames: [PayWayWebSession.Frame] = []
        var wasAppFault = false
        var reachedConfirm = false

        let commit = { [weak self] (outcome: WayPaymentOutcome, detail: String?) in
            guard let self else { return }
            let diagnosis = WayDiagnosis.classify(
                outcome: outcome,
                detail: detail,
                appFault: wasAppFault,
                reachedConfirm: reachedConfirm,
                steps: steps
            )
            traceLine(outcome == .paid ? .note : .failure, "Classified as: \(diagnosis.line)")
            let evidence = Self.saveEvidence(
                pageFrames: pageFrames,
                content: WayReceiptContent(
                    number: card.displayNumber,
                    brand: card.brand.rawValue,
                    amount: amount.amountValue,
                    reference: reference,
                    cardholderName: name,
                    outcome: outcome,
                    detail: detail,
                    route: usedRoute,
                    steps: steps,
                    diagnosis: diagnosis,
                    finishedAt: Date()
                )
            )
            let record = WayPaymentRecord(
                cardID: card.id,
                number: card.displayNumber,
                brand: card.brand.rawValue,
                amount: amount.amountValue,
                reference: reference,
                cardholderName: name,
                outcome: outcome,
                detail: detail,
                route: usedRoute,
                fallbackReason: fallbackReason,
                steps: steps,
                milliseconds: attemptClock.elapsedMs,
                evidenceNames: evidence.map(\.name),
                evidenceNotes: evidence,
                diagnosis: diagnosis,
                trace: trace,
                isProvingPayment: self.isProvingRun
            )
            // The badge, and only the badge. Nothing here touches the card's
            // result — that is the whole point of this mode existing.
            card.applyPayment(record)
            self.recordSink(record)
        }

        traceLine(.phase, "Starting \(card.brand.rawValue) \(shown) at \(amount.label), reference \(reference)")

        guard let month = card.expiryMonthValue, let year = card.expiryFullYear else {
            tally.failed += 1
            steps.append(
                WayPaymentStep(
                    title: "Reading the card",
                    isPass: false,
                    detail: "The expiry could not be read, so the attempt never started.",
                    milliseconds: 0
                )
            )
            commit(.failed, "The expiry could not be read, so nothing was sent.")
            say("\(card.brand.rawValue) \(shown) — nothing sent (expiry unreadable)", .warning)
            return
        }

        // The page's boxes are MM and YY, both two digits, both plain text.
        let charge = PayWayCharge(
            brand: card.brand.rawValue,
            cardNumber: card.number.filter(\.isNumber),
            expiryMonth: String(format: "%02d", month),
            expiryYear: String(format: "%02d", year % 100),
            cvn: card.cvv.filter(\.isNumber),
            cardholderName: name,
            amount: amount.amountValue,
            reference: reference
        )

        // The direct route first. It has no page to draw, so nothing about a
        // redesign, a slow script or a blocked resource can stall it.
        attemptCount += 1
        route = .direct
        let direct = makeDirectSession(attemptCount)
        direct.onPhase = { [weak self] phase in
            self?.onPhase?(phase)
            guard !phase.isEmpty else { return }
            traceLine(.phase, phase)
        }
        direct.onNote = { [weak self] note in
            self?.onLog?(note, .info)
            traceLine(.note, note)
        }
        let directOutcome = await direct.pay(charge)
        steps = direct.steps

        /// Drives the biller's page, and records it as a step.
        ///
        /// The only place a page attempt is made, so every rule about when one
        /// is allowed lives in the one switch below rather than being spread
        /// across whichever endings happened to permit it.
        ///
        /// - Parameters:
        ///   - askBeforeConfirming: stop at the review page and fetch a person
        ///     instead of pressing Confirm. Used for the single ending where
        ///     the money may already exist.
        ///   - expectsSecurityCheck: the biller has already refused this card
        ///     over its robot check, so the review page is handed to a person
        ///     even if the widget cannot be seen from here.
        func payOnPage(
            standDown: String,
            askBeforeConfirming: Bool,
            expectsSecurityCheck: Bool = false
        ) async -> PayWayPaymentOutcome {
            usedRoute = .page
            fallbackReason = standDown
            steps.append(
                WayPaymentStep(
                    title: askBeforeConfirming ? "Direct route left it unclear" : "Direct route stood down",
                    isPass: false,
                    detail: askBeforeConfirming
                        ? "\(standDown) The page was opened and filled in, but it stops at the review page and asks before confirming — this is the one ending where the money may already exist."
                        : "\(standDown) Nothing had been sent, so the page was tried instead.",
                    milliseconds: 0
                )
            )
            route = .page
            let session = makeSession(attemptCount)
            session.onPhase = { [weak self] phase in
                self?.onPhase?(phase)
                guard !phase.isEmpty else { return }
                traceLine(.phase, phase)
            }
            session.onNote = { [weak self] note in
                self?.onLog?(note, .info)
                traceLine(.note, note)
            }
            session.mustAskBeforeConfirming = askBeforeConfirming
            session.expectsSecurityCheck = expectsSecurityCheck
            // What a person is shown if the page has to be handed over.
            session.cardLabel = "\(card.brand.rawValue) \(shown)"
            session.amountLabel = amount.label
            session.reference = reference
            session.cardId = card.id
            session.cardDisplayNumber = card.displayNumber
            session.onProofScreenshot = { [weak self] shot in self?.onProofScreenshot?(shot) }
            session.onHandoffReturned = { [weak self] id in self?.pendingReturnCardID = id }
            session.onPageLoaded = { [weak self] in self?.onPageReady?() }
            currentSession = session
            let pageClock = Stopwatch()
            let result = await session.pay(charge)
            pageFrames = session.frames
            steps.append(
                WayPaymentStep(
                    title: "Paying on the payment page",
                    isPass: result.reachedVerdict,
                    detail: Self.pageStepDetail(for: result),
                    milliseconds: pageClock.elapsedMs
                )
            )
            currentSession = nil
            return result
        }

        var outcome: PayWayPaymentOutcome
        switch directOutcome {
        case .reachedVerdict(let verdict):
            outcome = verdict
            // Only where the direct route's own answer means money may exist.
            // A refusal carrying the service's field complaints is one where
            // the submission was rejected rather than acted on, so claiming
            // the money boundary was crossed there would raise an alarm about
            // a payment that provably never started.
            switch verdict {
            case .paid, .declined, .undetermined:
                reachedConfirm = true
            case .failed:
                break
            }

            switch verdict {
            case .paid, .declined:
                // A definite answer from the bank. Nothing is tried after
                // this: a second attempt on a settled payment is a second
                // payment.
                break

            case .failed(let reason):
                // The confirmation call was refused before any money moved,
                // so a second attempt is safe. Which one depends on why.
                if direct.refusedOverSecurityCheck {
                    // A robot check cannot be answered by another silent
                    // attempt — only by a person, and only on a page. The
                    // page is the one surface in this app where one can
                    // actually be tapped, so it is opened for that purpose
                    // and will hand itself over when the widget appears.
                    say(
                        "\(card.brand.rawValue) \(shown) — PayWay enforced its robot check, which needs a person. Opening the page so it can be answered.",
                        .warning
                    )
                } else {
                    say(
                        "\(card.brand.rawValue) \(shown) — the direct route was refused before sending (\(reason)) — trying the page",
                        .warning
                    )
                }
                outcome = await payOnPage(
                    standDown: reason,
                    askBeforeConfirming: false,
                    expectsSecurityCheck: direct.refusedOverSecurityCheck
                )

            case .undetermined:
                // The one ending where money may already exist. The page still
                // gets its turn — giving up here leaves nothing but an
                // unanswerable record — but it stops at the review page and
                // asks, because confirming again could pay twice.
                say(
                    "\(card.brand.rawValue) \(shown) — the direct route got no answer. Opening the page, which will ask before it confirms (reference \(reference)).",
                    .warning
                )
                let pageOutcome = await payOnPage(
                    standDown: "The direct route asked the bank for this money and no answer came back.",
                    askBeforeConfirming: true
                )
                // Only a receipt may overturn "unclear". A decline on the page
                // settles the page's own attempt and says nothing about the
                // first one, whose money may still have moved — so anything
                // short of a receipt leaves this unclear.
                if case .paid = pageOutcome {
                    outcome = pageOutcome
                } else {
                    outcome = .undetermined
                    steps.append(
                        WayPaymentStep(
                            title: "Still unclear after the page",
                            isPass: false,
                            detail: "The page ended as: \(Self.pageStepDetail(for: pageOutcome)) That settles the page's own attempt, not the direct one — its money may still have moved, so this stays unclear.",
                            milliseconds: 0
                        )
                    )
                }
            }

        case .neverReachedConfirm(let reason, let fault):
            // An app fault is not something a second route can fix. The page
            // would very likely put the payment through, and that is exactly
            // the danger: the defect would be invisible in every tally while
            // every card took the slow way round for a reason nobody could
            // see. So it is refused as a failure, named as ours, and left for
            // the troubleshooter to point at.
            guard !fault.isApp else {
                wasAppFault = true
                tally.failed += 1
                steps.append(
                    WayPaymentStep(
                        title: "Stopped by a fault in this app",
                        isPass: false,
                        detail: "\(reason) Nothing was sent, and the page was deliberately not tried: this is the app addressing PayWay wrongly, not PayWay refusing the card, and a second route would only hide it. Run Troubleshoot PayWay.",
                        milliseconds: 0
                    )
                )
                commit(.failed, "\(reason) Nothing was sent — this is a fault in the app, not the card.")
                say("\(card.brand.rawValue) \(shown) — nothing sent. The app addressed PayWay wrongly (\(reason)) — the page was not used to cover for it.", .error)
                route = .direct
                onPhase?("")
                return
            }

            // Nothing was sent, so this card may safely be tried the other
            // way. Said out loud, because two routes attempting one card is
            // exactly the sort of thing that must never happen quietly.
            say("\(card.brand.rawValue) \(shown) — the direct route stopped before sending (\(reason)) — trying the page", .warning)
            outcome = await payOnPage(standDown: reason, askBeforeConfirming: false)
        }
        route = .direct
        onPhase?("")

        reachedConfirm = reachedConfirm || outcome.reachedVerdict || outcome == .undetermined

        switch outcome {
        case .paid(let receiptLine):
            tally.paid += 1
            commit(.paid, receiptLine)
            let receipt = receiptLine.map { " — \($0)" } ?? ""
            say(
                "\(card.brand.rawValue) \(shown) — paid \(amount.label) (ref \(reference))\(receipt). "
                    + "Its result is unchanged — only a PPSR check decides that.",
                .success
            )

        case .declined(let reason):
            tally.declined += 1
            commit(.declined, reason ?? "The bank declined the payment.")
            say(
                "\(card.brand.rawValue) \(shown) — declined at \(amount.label) "
                    + "(\(reason ?? "no reason given")). Kept as a badge — a decline is not a PPSR result.",
                .error
            )

        case .undetermined:
            // Confirm was pressed and no verdict came back. Money may have
            // moved, so the record says what the run could not: do not resend
            // on a guess.
            tally.undetermined += 1
            commit(
                .undetermined,
                "No verdict landed on the page. The payment may have gone through — ask the biller about reference \(reference) before resending."
            )
            say(
                "\(card.brand.rawValue) \(shown) — still unclear at \(amount.label), left untouched (reference \(reference))",
                .warning
            )

        case .failed(let reason):
            tally.failed += 1
            commit(.failed, reason)
            say("\(card.brand.rawValue) \(shown) — nothing was sent (\(reason))", .warning)
        }
    }

    /// Saves every picture a payment leaves behind, each with its caption and
    /// the page read taken with it.
    ///
    /// A page payment keeps the review page just before Confirm and the
    /// result — or, when it stopped short, the one picture of where it
    /// stopped. A direct payment has no page at all, so a receipt is drawn
    /// from what actually happened — a blank frame would be worse than none,
    /// and "there was nothing to photograph" is a fact worth showing rather
    /// than hiding.
    ///
    /// Every ending keeps proof, paid ones included. A payment that worked
    /// used to be the one payment with no picture, which is precisely backwards:
    /// it is the one that moved money, and therefore the one somebody may have
    /// to prove.
    private static func saveEvidence(
        pageFrames: [PayWayWebSession.Frame],
        content: WayReceiptContent
    ) -> [WayEvidenceNote] {
        var notes: [WayEvidenceNote] = []
        for frame in pageFrames {
            guard let name = WayEvidenceStore.shared.save(frame.image) else { continue }
            notes.append(WayEvidenceNote(name: name, caption: frame.caption, pageRead: frame.pageRead))
        }
        // The drawn receipt goes last so it is what a list row shows: on the
        // direct route it is the only proof there is, and on the page route it
        // is the tidy summary of the pictures before it.
        if let drawn = WayReceiptCard.render(content), let saved = WayEvidenceStore.shared.save(drawn) {
            notes.append(
                WayEvidenceNote(
                    name: saved,
                    caption: content.route == .page
                        ? "A receipt the app drew from what happened, summarising the pictures before it"
                        : "A receipt the app drew from what happened — there was no page on this route"
                )
            )
        }
        return notes
    }

    private static func pageStepDetail(for outcome: PayWayPaymentOutcome) -> String {
        switch outcome {
        case .paid(let receiptLine):
            return receiptLine ?? "The page showed its receipt."
        case .declined(let reason):
            return reason ?? "The bank declined the payment on the page."
        case .undetermined:
            return "Confirm was pressed and no verdict came back."
        case .failed(let reason):
            return reason
        }
    }

    /// Seven digits, never starting with a zero — a numeric box can drop a
    /// leading zero and hand the biller six.
    nonisolated static func makeReference() -> String {
        var digits = String(Int.random(in: 1...9))
        for _ in 0..<6 {
            digits.append(String(Int.random(in: 0...9)))
        }
        return digits
    }

    /// The name the form is given: the card's own when it has one, otherwise
    /// one made up for it — the same one every time for the same card.
    nonisolated static func cardholderName(for card: TestCard) -> String {
        let onFile = (card.billing?.cardholderName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !onFile.isEmpty { return onFile }
        return CardholderNameMaker.name(seed: card.id)
    }
}
