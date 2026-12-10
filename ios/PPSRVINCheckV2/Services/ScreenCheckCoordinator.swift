import Foundation
import UIKit

/// Drives the one-press chain: screenshot in, verdict on the pill.
///
/// This is the only place the whole sequence exists, and it runs with the app
/// invisible. It owns its own background assertion rather than borrowing
/// `BackgroundActivityService`'s grace period, because that one is held by a batch
/// run and a screen check must be able to happen underneath a batch without either
/// cancelling the other's runway.
///
/// It also deliberately does not depend on `AutomationViewModel`. The intent can
/// fire when no UI has ever been constructed, so everything here works from the
/// persisted state directly.
@MainActor
final class ScreenCheckCoordinator {
    static let shared = ScreenCheckCoordinator()

    private let engine = AutomationEngine()
    private var isRunning = false
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    /// Seconds held back so the final pill update still lands after a check ends.
    private static let settleReserve: TimeInterval = 4

    /// How often the stop button is checked for while a check is in flight.
    private static let stopPollInterval: Duration = .milliseconds(400)

    private init() {}

    // MARK: - Entry point

    /// Reads the screenshot, runs one check, and reports the whole way through.
    func run(imageData: Data?, trigger: ScreenCheckActivityAttributes.Trigger) async {
        // A second press while one is in flight would fight over the same pill and
        // could double-charge. The first press wins; the second is ignored.
        guard !isRunning else {
            ScreenCheckLog.info("Screen check already running — ignoring the repeat press")
            return
        }
        isRunning = true
        beginBackgroundAssertion()
        noteExitCountry()

        let startedAt = Date()
        ScreenCheckStopSignal.clear()

        defer {
            endBackgroundAssertion()
            isRunning = false
        }

        let activity = ScreenCheckActivityController.shared

        guard let imageData, !imageData.isEmpty else {
            ScreenCheckLog.warning("Screen check ran with no screenshot attached")
            activity.settle(
                stage: .noCard,
                detail: "No screenshot reached the app. Check the shortcut has Take Screenshot before this action."
            )
            return
        }

        // MARK: Read

        // Read from storage rather than from a view model: this runs with the app
        // invisible and often with no UI ever having been built.
        let policy = PersistenceService.shared.loadSettings()?.screenReaderPolicy ?? .default

        let read = await CardScreenReader.read(imageData: imageData, policy: policy) { tier in
            await MainActor.run { activity.escalate(to: tier) }
        }

        guard let read else {
            activity.settle(
                stage: .noCard,
                detail: policy.allowsCloudTier
                    ? "Nothing here read as a valid card"
                    : "Nothing here read as a valid card. The cloud reader is switched off."
            )
            return
        }

        // A number that only added up after a digit was corrected, with nothing to
        // corroborate it, stops here. Spending a paid search on a guess is the one
        // failure in this whole chain that costs money, so the guess is shown and
        // the decision handed back rather than taken quietly.
        if read.confirmation.blocksSpending {
            ScreenCheckLog.warning("Repaired number could not be confirmed — not spending a search")
            activity.settle(
                stage: .doubtful,
                detail: "Read \(read.card.displayNumber) only by correcting a digit. Check it and run it from the app.",
                cardLabel: read.cardLabel
            )
            return
        }

        if stopRequested(after: startedAt) {
            activity.settle(stage: .stopped, detail: "Stopped before anything was charged")
            return
        }

        let label = read.cardLabel
        activity.cardFound(label: label, tier: read.tier, repaired: read.didRepairDigit)
        ScreenCheckLog.info(
            "Card read at tier \(read.tier.rawValue), repaired: \(read.didRepairDigit), \(read.confirmation.rawValue)"
        )

        // MARK: Save

        let card = storedCard(for: read)

        // MARK: Run

        await check(card: card, label: label, startedAt: startedAt, activity: activity)
    }

    /// Runs the next untested card in the queue, with nothing to read first.
    ///
    /// What the Continue button on a settled pill and the Lock Screen control both
    /// do. Neither has a screenshot to work from — Continue fires after the chain has
    /// already finished, and the Lock Screen control fires while the user is looking
    /// at the Lock Screen rather than at somebody's checkout — so the chain starts
    /// where the reading would have ended and everything after that is identical.
    func runNextInQueue() async {
        guard !isRunning else {
            ScreenCheckLog.info("Screen check already running — ignoring the next-card press")
            return
        }
        isRunning = true
        beginBackgroundAssertion()
        noteExitCountry()

        let startedAt = Date()
        ScreenCheckStopSignal.clear()

        defer {
            endBackgroundAssertion()
            isRunning = false
        }

        let activity = ScreenCheckActivityController.shared
        activity.start(trigger: .nextInQueue)

        guard let card = nextUntestedCard() else {
            // The button is only drawn when the published count says there is one,
            // but a pill can sit on a Lock Screen long after that count was written.
            ScreenCheckLog.info("Nothing untested left to run")
            activity.settle(stage: .noCard, detail: "Nothing untested left in the queue")
            return
        }

        let label = cardLabel(for: card)
        activity.cardFound(label: label, tier: .pending, repaired: false)
        await check(card: card, label: label, startedAt: startedAt, activity: activity)
    }

    /// Runs a fresh check on one named card, whatever its last verdict was.
    ///
    /// What the Retest button on the copied-card pill does. Unlike `runNextInQueue`
    /// it is not choosing a card at all — the user is looking at one and has asked
    /// about that one — so it deliberately ignores every queue rule, including the
    /// exclusion that stops Continue running a card forever. Asking about a card you
    /// can see is not the same as pressing the same button repeatedly.
    ///
    /// A card deleted since the pill went up is reported rather than silently
    /// skipped: a pill can sit on a Lock Screen long after the library moved on, and
    /// a button that appears to do nothing is worse than one that says why.
    func retest(number: String) async {
        guard !isRunning else {
            ScreenCheckLog.info("Screen check already running \u{2014} ignoring the retest press")
            return
        }
        isRunning = true
        beginBackgroundAssertion()
        noteExitCountry()

        let startedAt = Date()
        ScreenCheckStopSignal.clear()

        defer {
            endBackgroundAssertion()
            isRunning = false
        }

        let activity = ScreenCheckActivityController.shared
        activity.start(trigger: .nextInQueue)

        // Matched on digits, like everywhere else that looks a card up: the pill
        // carries a bare number and the library may hold a spaced one.
        guard let card = PersistenceService.shared.loadCards()
            .first(where: { CardDigits.sameNumber($0.number, number) }) else {
            ScreenCheckLog.info("Retest asked for a card that is no longer saved")
            activity.settle(stage: .noCard, detail: "That card is no longer in the library")
            return
        }

        let label = cardLabel(for: card)
        activity.cardFound(label: label, tier: .pending, repaired: false)
        await check(card: card, label: label, startedAt: startedAt, activity: activity)
    }

    /// Everything from a known card to a reported verdict.
    ///
    /// Shared by every entry point rather than written three times: the reading is
    /// the only part that differs between a card off the screen, the next card in the
    /// queue and a retest, and two copies of the timeout gate, the stall policy and
    /// the reporting is how one of them ends up quietly missing the rescue.
    private func check(
        card: TestCard,
        label: String,
        startedAt: Date,
        activity: ScreenCheckActivityController
    ) async {
        let settings = PersistenceService.shared.loadSettings()
        activity.isEnabled = settings?.liveActivityEnabled ?? true

        // The tokenisation mode replaces the whole check: read the settings,
        // store the card with the payment service, and report on the pill.
        // Never while the double-check setting owns the payment service — there
        // the only tokenisation that may happen is a second opinion on a fail.
        let doubleChecksFails = settings?.doubleCheckFailedWithTokenise ?? true
        if settings?.tokeniseModeEnabled == true, !doubleChecksFails {
            await tokenise(card: card, label: label, activity: activity)
            return
        }

        let vin = VINGenerator.generate()
        let email = resolveEmail(settings: settings)
        let timeout = effectiveTimeout(preferred: settings?.testTimeout)

        guard timeout >= AutomationEngine.minimumViableTimeout else {
            // Starting here would guarantee the check is killed mid-submit, which
            // spends a paid search for a result nobody ever sees.
            ScreenCheckLog.warning("Only \(Int(timeout))s of background time — not starting")
            activity.settle(
                stage: .parked,
                detail: "Not enough background time left. Open the app and run this card.",
                cardLabel: label
            )
            return
        }

        // Revalidate immediately before the paid check. With Strict off this
        // reports which route will carry it rather than refusing; only Strict
        // stops a one-press check outright.
        let authorizedStamp: RouteStamp
        do {
            authorizedStamp = try await NetworkController.shared.authorizeTraffic()
        } catch {
            let reason = error.localizedDescription
            ScreenCheckLog.warning("Screen check blocked by Strict: \(reason)")
            activity.settle(
                stage: .failed,
                detail: "Route blocked — nothing was sent. \(reason)",
                cardLabel: label
            )
            return
        }
        if !authorizedStamp.isPreferred {
            ScreenCheckLog.warning("Running on the phone's own network — \(authorizedStamp.mode.displayName) is not available, and the result will be tagged")
        }

        card.status = .testing
        let check = VINCheck(vin: vin, email: email, card: card, sessionIndex: 1)
        check.route = authorizedStamp
        // Nothing behind this card to be put in front of, so a stall here plays out
        // as an ordinary no-answer rather than a trip to the back of a queue that
        // does not exist. The automatic second press still happens.
        check.allowsStallRequeue = false
        activity.advance(to: .filling, detail: "")

        configureEngine(settings: settings)
        let outcome = await runRespectingStop(check: check, timeout: timeout, startedAt: startedAt)
        // A one-press check owns no batch, so its lane dies with it.
        engine.tearDownLanes()

        // MARK: Report

        record(outcome: outcome, card: card, check: check, vin: vin)
        persist(card)
        report(outcome: outcome, check: check, label: label, activity: activity)

        // A one-press check is a single card, so its second opinion happens now
        // rather than being collected for the end of a run there is none of.
        if (outcome == .failInstitution || outcome == .pass), doubleChecksFails {
            await doubleCheck(card: card, label: label, activity: activity)
        }
    }

    // MARK: - The second opinion

    /// Puts a finished PPSR verdict to the payment service, straight away.
    ///
    /// The same rules the in-app pass follows: zero amount, nothing captured, no
    /// fees, and nothing moved on a maybe. Written against storage rather than a
    /// view model, because this can run with no UI in existence at all.
    private func doubleCheck(
        card: TestCard,
        label: String,
        activity: ScreenCheckActivityController
    ) async {
        if let complaint = PayAdvantageStore.customerCodeComplaint(PayAdvantageStore.customerCode) {
            ScreenCheckLog.warning("No second opinion — \(complaint)")
            return
        }

        let wasPass = card.lastTestSuccess == true
        activity.advance(
            to: .submitting,
            detail: wasPass
                ? "Confirming the pass with the payment service"
                : "Double-checking the fail with the payment service"
        )
        ScreenCheckLog.info("Confirming the \(wasPass ? "pass" : "fail") for \(label)")

        let runner = DoubleCheckRunner()
        var confirmedDead = false
        runner.onConfirmedDead = { _ in confirmedDead = true }
        let tally = await runner.run(
            cards: [card],
            subjects: [card.id: wasPass ? .ppsrPass : .ppsrFail],
            service: PayAdvantageService(
                baseURLString: PayAdvantageStore.baseURL,
                credentials: PayAdvantageStore.credentials,
                customerCode: PayAdvantageStore.customerCode
            )
        )
        persist(card)

        if wasPass {
            if tally.revived > 0 {
                ScreenCheckLog.info("\(label) — the bank declined it, so the PPSR pass is back in the queue to be re-tested")
                activity.settle(
                    stage: .failed,
                    detail: "PPSR passed it, but the bank declined the tokenise test — back in the queue to be re-tested",
                    cardLabel: label
                )
            } else if tally.confirmed > 0 {
                ScreenCheckLog.info("\(label) — the bank accepted it too, so the PPSR pass is confirmed")
                activity.settle(
                    stage: .passed,
                    detail: "\(label) worked — confirmed by the bank",
                    cardLabel: label
                )
            }
        } else if tally.revived > 0 {
            ScreenCheckLog.info("\(label) — the bank accepted it, so it is moved to Needs PayWay Verify")
            activity.settle(
                stage: .failed,
                detail: "PPSR failed it, but the bank accepted it — moved to Needs PayWay Verify",
                cardLabel: label
            )
        } else if confirmedDead {
            let snap = DeathCertaintyPolicy.snapshot(for: card)
            card.sealAsCertainDeadIfReady(note: snap.summary)
            persist(card)
            if card.isCertainDead {
                removeCertainDeadIfEnabled(card)
                ScreenCheckLog.info("\(label) — \(snap.summary); sealed certain-dead")
                activity.settle(
                    stage: .failed,
                    detail: "\(label) declined — \(snap.summary)",
                    cardLabel: label
                )
            } else {
                ScreenCheckLog.info(
                    "\(label) — bank refused too, but \(snap.summary) is short of "
                        + "\(DeathCertaintyPolicy.requiredFailVotes)/\(DeathCertaintyPolicy.systemsCount); kept in library"
                )
                activity.settle(
                    stage: .failed,
                    detail: "\(label) declined by PPSR and Tokenise — \(snap.summary); needs more fail votes before removal",
                    cardLabel: label
                )
            }
        }
    }

    /// Moves a certain-dead card to Removed when Remove Verified Fails is on.
    private func removeCertainDeadIfEnabled(_ card: TestCard) {
        guard card.isCertainDead else { return }
        let settings = PersistenceService.shared.loadSettings()
        guard settings?.autoPurgeVerifiedDead ?? true else { return }
        var cards = PersistenceService.shared.loadCards()
        guard let index = cards.firstIndex(where: { CardDigits.sameNumber($0.number, card.number) }) else {
            return
        }
        let removing = cards.remove(at: index)
        var removed = PersistenceService.shared.loadRemovedCards()
        removed.insert(RemovedCard(card: removing, reason: .verifiedFail), at: 0)
        PersistenceService.shared.saveRemovedCards(removed)
        PersistenceService.shared.saveCardsNow(cards)
        publishQueueCount(from: cards)
    }

    // MARK: - Tokenisation

    /// The one-press chain's tokenisation path: store the card with the
    /// payment service and report the outcome on the pill.
    ///
    /// Reads the setup straight from storage, because — like everything else
    /// in this coordinator — it runs with no view model and often with the
    /// app invisible.
    private func tokenise(
        card: TestCard,
        label: String,
        activity: ScreenCheckActivityController
    ) async {
        guard let month = card.expiryMonthValue, let year = card.expiryFullYear else {
            ScreenCheckLog.warning("Tokenise: expiry unreadable — nothing sent")
            activity.settle(
                stage: .failed,
                detail: "The expiry could not be read — nothing was sent",
                cardLabel: label
            )
            return
        }

        // Busy, not judged: a tokenisation is not a PPSR check, so the card is
        // put back exactly as it was found whatever the bank answers.
        let endBusy = card.beginBusy()
        defer { endBusy() }
        activity.advance(to: .submitting, detail: "Tokenising the card")
        ScreenCheckLog.info("Tokenising \(label)")

        let service = PayAdvantageService(
            baseURLString: PayAdvantageStore.baseURL,
            credentials: PayAdvantageStore.credentials,
            customerCode: PayAdvantageStore.customerCode
        )
        let externalID = "ppsr-vincheck-\(UUID().uuidString)"
        let result = await service.tokenise(
            cardNumber: card.number,
            expiryMonth: month,
            expiryYear: year,
            cvn: card.cvv,
            externalID: externalID,
            cardholderName: card.billing?.cardholderName ?? ""
        )

        let record: TokenisationRecord
        switch result {
        case .tokenised(let authorizationCode, let accountCode, let cvnResponse, let status):
            record = TokenisationRecord.make(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                formattedExpiry: card.formattedExpiry,
                externalID: externalID,
                outcome: .tokenised,
                authorizationCode: authorizationCode,
                accountCode: accountCode,
                cvnResponse: cvnResponse,
                status: status,
                cvv: card.cvv
            )
            ScreenCheckLog.info("Tokenised \(label) — stored as \(accountCode). Its result is unchanged.")
            activity.settle(
                stage: .passed,
                detail: "\(label) tokenised — stored as \(accountCode)",
                cardLabel: label
            )

        case .declined(let reason, let failCode, let cvnResponse):
            record = TokenisationRecord.make(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                formattedExpiry: card.formattedExpiry,
                externalID: externalID,
                outcome: .declined,
                cvnResponse: cvnResponse,
                errorMessage: reason ?? failCode ?? "The bank declined the card.",
                cvv: card.cvv
            )
            ScreenCheckLog.info("Tokenise declined for \(label) — kept as a badge, not a result")
            activity.settle(stage: .failed, detail: "\(label) was declined", cardLabel: label)

        case .undetermined(let reason, _):
            record = TokenisationRecord.make(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                formattedExpiry: card.formattedExpiry,
                externalID: externalID,
                outcome: .undetermined,
                errorMessage: reason,
                cvv: card.cvv
            )
            ScreenCheckLog.warning("Tokenise unclear for \(label): \(reason)")
            activity.settle(
                stage: .failed,
                detail: "The tokenisation came back unclear — check the results screen",
                cardLabel: label
            )

        case .notAttempted(let reason):
            record = TokenisationRecord.make(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                formattedExpiry: card.formattedExpiry,
                externalID: externalID,
                outcome: .failed,
                errorMessage: reason,
                cvv: card.cvv
            )
            ScreenCheckLog.warning("Tokenise not attempted for \(label): \(reason)")
            activity.settle(stage: .failed, detail: "Nothing was sent — \(reason)", cardLabel: label)

        case .requestRejected(let reason, let statusCode):
            // The service refused the request, not the card. The card keeps
            // whatever standing it already had rather than being marked dead
            // for a setup mistake it had nothing to do with.
            record = TokenisationRecord.make(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                formattedExpiry: card.formattedExpiry,
                externalID: externalID,
                outcome: .failed,
                errorMessage: reason,
                cvv: card.cvv
            )
            ScreenCheckLog.error(
                "Tokenise request refused for \(label) (HTTP \(statusCode)): \(reason)"
            )
            activity.settle(
                stage: .failed,
                detail: "The payment service refused the request — \(reason)",
                cardLabel: label
            )
        }

        card.applyTokenisation(record)
        TokenisationRecordStore.shared.append(record)
        persist(card)
    }

    // MARK: - Running

    /// Runs the check while watching the pill's stop button.
    ///
    /// The engine already unwinds cleanly on cancellation and keeps a verdict that
    /// lands as it is being cancelled, so stopping never throws away something the
    /// user has already paid for.
    private func runRespectingStop(
        check: VINCheck,
        timeout: TimeInterval,
        startedAt: Date
    ) async -> CheckOutcome {
        await withTaskGroup(of: CheckOutcome?.self) { group in
            group.addTask { @MainActor in
                await self.engine.runCheck(check, timeout: timeout)
            }

            group.addTask {
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.stopPollInterval)
                    if Task.isCancelled { return nil }
                    let stopped = await MainActor.run {
                        ScreenCheckStopSignal.isRequested(after: startedAt)
                    }
                    if stopped { return CheckOutcome.cancelled }
                }
                return nil
            }

            var settled: CheckOutcome?
            while let result = await group.next() {
                guard let result else { continue }
                if settled == nil {
                    settled = result
                    group.cancelAll()
                }
            }
            return settled ?? .cancelled
        }
    }

    private func configureEngine(settings: StoredSettings?) {
        engine.maxConcurrency = 1
        engine.debugMode = settings?.debugMode ?? false
        engine.screenshotCropRect = settings?.screenshotCropRect ?? .zero
        engine.stallPolicy = settings?.stallPolicy ?? .default
        // A one-press check owns its lane and the lane dies right after, so
        // this setting changes nothing here — mirrored anyway so the engine
        // never outlives the preference it was configured with.
        engine.freshSessionPerReport = settings?.freshSessionPerReport
            ?? PersistenceService.resolveFreshSessionDefault()
        // The pill is the only place a one-press check can explain itself, so a
        // second press — or its absence — is said out loud rather than left
        // looking like a hang.
        engine.onStall = { report, _ in
            switch report {
            case .pressedAgain:
                ScreenCheckLog.warning("Page went quiet after submitting — pressing it once more")
                ScreenCheckActivityController.shared.advance(
                    to: .submitting,
                    detail: "No answer yet — pressing submit again"
                )
            case .sentToBack:
                ScreenCheckLog.warning("Page never answered after the second press")
            case .ambiguousNoPress:
                ScreenCheckLog.warning("Submit state ambiguous — no second press was sent, to avoid a duplicate charge")
                ScreenCheckActivityController.shared.advance(
                    to: .submitting,
                    detail: "Submit state ambiguous — no second press"
                )
            }
        }
    }

    // MARK: - Outcome

    private func record(outcome: CheckOutcome, card: TestCard, check: VINCheck, vin: String) {
        let duration = check.duration ?? 0
        let route = check.route
        let timeline = check.timeline
        switch outcome {
        case .pass:
            card.recordResult(success: true, vin: vin, duration: duration, error: nil, route: route, timeline: timeline, outcome: outcome.rawValue)
        case .failInstitution:
            card.recordResult(success: false, vin: vin, duration: duration, error: check.errorMessage, route: route, timeline: timeline, outcome: outcome.rawValue)
        case .stalled, .submitAmbiguous, .resultUnreadable, .timeout, .connectionFailure,
             .forbiddenAccess, .rateLimited, .challengeRequired, .consentRequired,
             .maintenance, .serverError, .redirectBlocked, .changedForm,
             .fieldMissing, .fieldValueRejected, .submitNotSent, .routeUnavailable,
             .cancelled:
            card.recordRequeuedAttempt(
                vin: vin,
                duration: duration,
                reason: check.errorMessage ?? "No verdict reached",
                route: route,
                timeline: timeline,
                outcome: outcome.rawValue
            )
        }
    }

    private func report(
        outcome: CheckOutcome,
        check: VINCheck,
        label: String,
        activity: ScreenCheckActivityController
    ) {
        switch outcome {
        case .pass:
            activity.settle(stage: .passed, detail: "\(label) worked", cardLabel: label)

        case .failInstitution:
            activity.settle(stage: .failed, detail: "\(label) was declined", cardLabel: label)

        case .submitAmbiguous, .stalled:
            activity.settle(
                stage: .failed,
                detail: "Submit state unclear — no second press was sent, and the card is back in the queue",
                cardLabel: label
            )

        case .resultUnreadable:
            activity.settle(
                stage: .failed,
                detail: "No clear answer came back — the card is back in the queue",
                cardLabel: label
            )

        case .connectionFailure:
            activity.settle(
                stage: .failed,
                detail: "Could not reach PPSR — the card is back in the queue",
                cardLabel: label
            )

        case .forbiddenAccess:
            activity.settle(
                stage: .failed,
                detail: "PPSR refused the request — the card is back in the queue",
                cardLabel: label
            )

        case .rateLimited:
            activity.settle(
                stage: .failed,
                detail: "PPSR is rate-limiting — the card is back in the queue",
                cardLabel: label
            )

        case .challengeRequired, .consentRequired:
            activity.settle(
                stage: .failed,
                detail: "A human check is needed — the card is back in the queue",
                cardLabel: label
            )

        case .maintenance, .serverError:
            activity.settle(
                stage: .failed,
                detail: "PPSR is having server trouble — the card is back in the queue",
                cardLabel: label
            )

        case .changedForm, .fieldMissing, .fieldValueRejected:
            activity.settle(
                stage: .failed,
                detail: "The form changed or rejected a value — nothing was charged",
                cardLabel: label
            )

        case .submitNotSent:
            activity.settle(
                stage: .failed,
                detail: "The submit button was never pressed — nothing was charged",
                cardLabel: label
            )

        case .redirectBlocked, .routeUnavailable:
            activity.settle(
                stage: .failed,
                detail: "The route or redirect needs your attention — the card is back in the queue",
                cardLabel: label
            )

        case .timeout:
            activity.settle(
                stage: .parked,
                detail: "Ran out of time in the background. Open the app to retry.",
                cardLabel: label
            )

        case .cancelled:
            activity.settle(stage: .stopped, detail: "Stopped by you", cardLabel: label)
        }
    }

    // MARK: - Storage

    /// The saved card for this read, reusing an existing one where possible.
    ///
    /// Pressing the button twice on the same page must not fill the library with
    /// duplicates, and reusing the record keeps the card's history in one place.
    private func storedCard(for read: ScreenCardRead) -> TestCard {
        var cards = PersistenceService.shared.loadCards()

        // Matched the way the rest of the app matches cards: by digits, not by
        // whatever text happened to be typed. A number read with spaces in it
        // used to become a second entry, splitting one card's history in two.
        if let existing = cards.first(where: { CardDigits.sameNumber($0.number, read.card.number) }) {
            return existing
        }

        let card = TestCard(
            number: read.card.number,
            expiryMonth: read.card.month,
            expiryYear: read.card.year,
            cvv: read.card.cvv
        )
        cards.insert(card, at: 0)
        // Immediate rather than coalesced: this runs from a single press that may
        // be the last thing the process does, and a card saved "in a moment" is a
        // card lost if the moment never comes.
        PersistenceService.shared.saveCardsNow(cards)
        return card
    }

    /// Writes the card's updated result back into the saved library.
    private func persist(_ card: TestCard) {
        var cards = PersistenceService.shared.loadCards()
        if let index = cards.firstIndex(where: { CardDigits.sameNumber($0.number, card.number) }) {
            cards[index] = card
        } else {
            cards.insert(card, at: 0)
        }
        PersistenceService.shared.saveCardsNow(cards)
        publishQueueCount(from: cards)
    }

    /// The next card the one-press chain should run.
    ///
    /// The rule lives on `TestCard` so the count the Lock Screen control publishes and
    /// the card this picks can never disagree — and so the exclusion that matters most
    /// is written down once: a card the rescue has already requeued three times without
    /// ever getting an answer is skipped, because Continue presses the same button
    /// repeatedly by design and would otherwise spend money on it forever.
    private func nextUntestedCard() -> TestCard? {
        TestCard.nextInQueue(from: PersistenceService.shared.loadCards())
    }

    /// Brand + masked PAN for Lock Screen / Live Activity / App Group surfaces.
    private func cardLabel(for card: TestCard) -> String {
        "\(card.brand.rawValue.uppercased()) \(CardDigits.grouped(card.number))"
    }

    /// Keeps the untested count the pill's Continue button reads in step.
    ///
    /// The app's own view model publishes this whenever cards change, but the app is
    /// usually not running when this happens — the whole point of the chain is that it
    /// does not need to be. Without this, running the last untested card would leave a
    /// Continue button on screen offering a card that no longer exists.
    private func publishQueueCount(from cards: [TestCard]) {
        var state = NotchQuickStore.current
        let waiting = cards.filter(\.isWaitingInQueue).count
        guard state.untestedCount != waiting else { return }
        state.untestedCount = waiting
        NotchQuickStore.set(state)
    }

    // MARK: - Inputs

    private func resolveEmail(settings: StoredSettings?) -> String {
        if settings?.useEmailRotation ?? true, let rotated = EmailRotationService.shared.nextEmail() {
            return rotated
        }
        let stored = settings?.email.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return stored.isEmpty ? (EmailRotationService.shared.nextEmail() ?? "") : stored
    }

    /// How long this check may take, given what the system is actually offering.
    ///
    /// The app's configured limit is the ceiling, not the floor: a background
    /// assertion is a request, not a guarantee, and promising ninety seconds we do
    /// not have would just produce a check that dies mid-submit.
    private func effectiveTimeout(preferred: TimeInterval?) -> TimeInterval {
        let configured = preferred ?? AutomationEngine.defaultTimeout
        guard let remaining = BackgroundActivityService.shared.remainingBackgroundTime else {
            // Unknown or effectively unlimited — the app is foregrounded, or the
            // system has not put a meaningful bound on it.
            return configured
        }
        return min(configured, max(0, remaining - Self.settleReserve))
    }

    private func stopRequested(after start: Date) -> Bool {
        ScreenCheckStopSignal.isRequested(after: start)
    }

    // MARK: - Background assertion

    /// Records where this check is going out from, without holding it up.
    ///
    /// This chain starts from the Action Button or a shortcut, so there is no
    /// screen to warn on and nothing to press Continue on — the popup the rest
    /// of the app shows would have nowhere to appear. A non-Australian exit is
    /// written to the log instead, and deliberately never awaited: a check begun
    /// by a physical button must not wait on a location lookup, and a verdict
    /// must never turn on whether that lookup answered.
    private func noteExitCountry() {
        let exitGuard = ExitCountryGuard.shared
        if let reading = exitGuard.freshReading {
            guard !reading.isAustralia else { return }
            ScreenCheckLog.warning(reading.logLine)
            return
        }
        Task {
            let reading = await exitGuard.read()
            guard !reading.isAustralia else { return }
            ScreenCheckLog.warning(reading.logLine)
        }
    }

    private func beginBackgroundAssertion() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "screen-check") {
            Task { @MainActor in
                ScreenCheckCoordinator.shared.handleAssertionExpiry()
            }
        }
    }

    private func endBackgroundAssertion() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    /// The system is reclaiming the app. Stop honestly rather than being killed
    /// mid-check with a confident stage still showing on the Lock Screen.
    private func handleAssertionExpiry() {
        ScreenCheckLog.warning("Background assertion expiring — winding the screen check down")
        ScreenCheckStopSignal.request()
        endBackgroundAssertion()
    }
}
