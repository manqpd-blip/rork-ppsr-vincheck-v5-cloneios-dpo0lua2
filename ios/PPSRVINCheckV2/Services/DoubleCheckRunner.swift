import Foundation

/// Asks the payment service for a second opinion on PPSR and PayWay verdicts.
///
/// The reasoning is simple: a card a bank will accept at zero dollars is not a
/// dead card, whatever a PPSR report or a single PayWay attempt said about it.
/// When the two disagree, the first answer is the one worth doubting — it is
/// the answer that can be spoiled by a route, a session or a page that rendered
/// wrong, where the bank's zero-dollar answer comes straight from the bank.
///
/// Three verdicts are confirmed here:
/// - A PPSR fail the bank contradicts moves to Needs PayWay Verify, where a
///   real $20 payment settles what a zero-dollar request only hinted at.
/// - A PPSR pass the bank declines goes back in the queue so a second PPSR
///   check settles it.
/// - A PayWay decline the bank contradicts also moves to Needs PayWay Verify;
///   a PayWay decline the bank agrees with is confirmed without ever touching
///   the card's status or removing it from any list.
/// - A BoatFacts decline is PPSR's equal, so it runs the same second opinion:
///   the bank contradicting it moves the card to Needs PayWay Verify, and the
///   bank agreeing with it confirms the decline for the death certificate.
///
/// Strictly sequential, exactly like `TokenisationRunner`: one card in flight at
/// a time, and a card is only ever sent once. Every send is zero amount, no
/// capture, no fees.
@MainActor
final class DoubleCheckRunner {
    /// What verdict the second opinion is confirming for a given card.
    enum VerdictSubject: Sendable, Equatable {
        /// PPSR passed the card; bank acceptance confirms, bank decline re-queues.
        case ppsrPass
        /// PPSR failed the card; bank acceptance routes to Needs PayWay Verify,
        /// bank decline confirms dead.
        case ppsrFail
        /// PayWay declined the card; bank acceptance routes to Needs PayWay Verify,
        /// bank decline confirms the decline without touching the card's status or
        /// removing it from any list.
        case payWayDecline
        /// BoatFacts declined the card — the second register's fail, PPSR's
        /// equal. Bank acceptance routes to Needs PayWay Verify exactly like a
        /// doubted PPSR fail; bank decline confirms the death certificate's
        /// final leg.
        case boatFactsDecline
    }
    struct Tally: Sendable, Equatable {
        /// Cards actually sent to the payment service.
        var checked = 0
        /// Verdicts the bank contradicted — a fail on its way to Needs PayWay
        /// Verify, or a pass put back in the queue to be re-tested.
        var revived = 0
        /// Verdicts the bank agreed with — a fail confirmed dead, a pass
        /// confirmed working.
        var confirmed = 0
        /// Cards the second opinion could not settle. Left exactly as found.
        var unclear = 0

        var total: Int { revived + confirmed + unclear }
        var didAnything: Bool { checked > 0 }
    }

    private(set) var tally = Tally()

    /// Set when the setup would refuse every card, so it is said once.
    private(set) var blockedReason: String?

    var onLog: ((String, LogEntry.Level) -> Void)?
    /// Called for a card the bank refused as well, so the caller can remove it.
    var onConfirmedDead: ((TestCard) -> Void)?
    /// Called for a contradicted fail routed to Needs PayWay Verify.
    var onNeedsPayWayVerify: ((TestCard) -> Void)?
    /// Called after each card, for saving and progress.
    var onCardFinished: ((TestCard) -> Void)?
    /// Where a record goes. The store by default; tests replace this.
    var recordSink: (TokenisationRecord) -> Void = { TokenisationRecordStore.shared.append($0) }

    /// How long to wait between re-asks about an unfinished answer.
    var settleWaits: [Int] = TokenisationSettler.waitsMilliseconds
    /// Replaced in tests so a check settles instantly instead of in real seconds.
    var settleSleep: @Sendable (Int) async -> Void = { milliseconds in
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }
    /// The pace the pass keeps between cards, and the backoff it serves when
    /// the payment service asks for fewer requests — the same rhythm the
    /// tokenisation runner keeps, for the same reason.
    var pacing = TokenisationPacing()

    /// Double-checks every card given, in order.
    ///
    /// - Parameter isStopped: Consulted between cards, so stopping a run also
    ///   stops the second opinions queued behind it.
    @discardableResult
    func run(
        cards: [TestCard],
        subjects: [String: VerdictSubject] = [:],
        service: any TokenisationServicing,
        isStopped: () -> Bool = { false }
    ) async -> Tally {
        tally = Tally()
        blockedReason = nil
        guard !cards.isEmpty else { return tally }

        // Said once, not once per card. A missing login would otherwise put an
        // identical complaint against every fail in the run.
        let preflight = await service.preflight()
        if let reason = preflight.reason {
            blockedReason = reason
            onLog?(
                "No results were double-checked — \(reason). Every card is left exactly as it was.",
                .warning
            )
            return tally
        }

        pacing.beginRun()
        for (index, card) in cards.enumerated() {
            if isStopped() || Task.isCancelled { break }
            // The same polite gap between cards the tokenisation runner
            // keeps: a pass of second opinions is still a stream of requests
            // the service throttles.
            if index > 0 {
                await settleSleep(pacing.nextInterCardDelayMs())
            }
            let subject = subjects[card.id] ?? (card.lastTestSuccess == true ? .ppsrPass : .ppsrFail)
            await check(card, subject: subject, service: service)
            onCardFinished?(card)
            if blockedReason != nil { break }
        }
        return tally
    }

    /// One card's second opinion, start to finish.
    private func check(_ card: TestCard, subject: VerdictSubject, service: any TokenisationServicing) async {
        let externalID = "ppsr-doublecheck-\(UUID().uuidString)"
        let shown = CardDigits.grouped(card.number)
        let name = "\(card.brand.rawValue) \(shown)"

        guard let month = card.expiryMonthValue, let year = card.expiryFullYear else {
            tally.unclear += 1
            onLog?("\(name) — not double-checked: the expiry could not be read", .warning)
            return
        }

        tally.checked += 1
        let sent = await service.tokenise(
            cardNumber: card.number,
            expiryMonth: month,
            expiryYear: year,
            cvn: card.cvv,
            externalID: externalID,
            cardholderName: card.billing?.cardholderName ?? ""
        )
        var activeExternalID = externalID
        var settleCode: String? = {
            if case .undetermined(_, let code) = sent { return code }
            if case .tokenised(let code, _, _, _) = sent { return code }
            return nil
        }()
        var settled = await TokenisationSettler.settle(
            initial: sent,
            externalID: activeExternalID,
            authorizationCode: settleCode,
            service: service,
            waits: settleWaits,
            sleep: settleSleep
        )

        // Never re-POST under the same externalID after a 429 — status-check
        // first; only mint a new reference when the service has no record.
        var rateLimitAttempts = 0
        while case .notAttempted(let limitedReason) = settled.result,
              PayAdvantageParsing.isRateLimitReason(limitedReason),
              !Task.isCancelled {
            guard let backoff = pacing.backoffDelayMs(afterAttempts: rateLimitAttempts) else {
                tally.unclear += 1
                blockedReason = "The payment service kept rate-limiting the second opinions — "
                    + "\(rateLimitAttempts + 1) waits were served. \(limitedReason) No card was judged on this."
                onLog?("\(name) — still rate-limited after \(rateLimitAttempts + 1) waits. Double-checking stops; the card is untouched.", .error)
                return
            }
            rateLimitAttempts += 1
            onLog?("\(name) — the payment service asked for fewer requests; waiting \(backoff) ms then checking status (\(rateLimitAttempts)/\(pacing.rateLimitBackoffMs.count))", .warning)
            await settleSleep(backoff)
            if Task.isCancelled { break }
            let status = await service.checkStatus(
                externalID: activeExternalID,
                authorizationCode: settleCode
            )
            switch status {
            case .tokenised, .declined:
                settled = TokenisationSettler.Settled(result: status, reasks: settled.reasks)
            case .undetermined(_, let code):
                settleCode = code ?? settleCode
                settled = await TokenisationSettler.settle(
                    initial: status,
                    externalID: activeExternalID,
                    authorizationCode: settleCode,
                    service: service,
                    waits: settleWaits,
                    sleep: settleSleep
                )
            case .notAttempted(let reason) where PayAdvantageParsing.isRateLimitReason(reason):
                settled = TokenisationSettler.Settled(result: status, reasks: settled.reasks)
            case .notAttempted, .requestRejected:
                activeExternalID = "ppsr-doublecheck-\(UUID().uuidString)"
                let retried = await service.tokenise(
                    cardNumber: card.number,
                    expiryMonth: month,
                    expiryYear: year,
                    cvn: card.cvv,
                    externalID: activeExternalID,
                    cardholderName: card.billing?.cardholderName ?? ""
                )
                if case .undetermined(_, let code) = retried { settleCode = code }
                if case .tokenised(let code, _, _, _) = retried { settleCode = code }
                settled = await TokenisationSettler.settle(
                    initial: retried,
                    externalID: activeExternalID,
                    authorizationCode: settleCode,
                    service: service,
                    waits: settleWaits,
                    sleep: settleSleep
                )
            }
        }

        switch settled.result {
        case .tokenised(let authorizationCode, let accountCode, let cvnResponse, let status):
            let record = TokenisationRecord.make(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                formattedExpiry: card.formattedExpiry,
                externalID: activeExternalID,
                outcome: .tokenised,
                authorizationCode: authorizationCode,
                accountCode: accountCode,
                cvnResponse: cvnResponse,
                status: status,
                cvv: card.cvv
            )
            // Revive paths must not promote to Working — the register fail
            // stands until PayWay Verify settles it. Pass confirmation may
            // promote (card is already Working).
            let promote = subject == .ppsrPass
            card.applyTokenisation(record, promotesWorking: promote)
            recordSink(record)
            switch subject {
            case .ppsrPass:
                tally.confirmed += 1
                onLog?("\(name) — the bank accepted it too. PPSR pass confirmed.", .success)
            case .ppsrFail:
                tally.revived += 1
                card.markNeedsPayWayVerify()
                onNeedsPayWayVerify?(card)
                onLog?("\(name) — the bank accepted it, so the PPSR fail is in doubt. Moved to Needs PayWay Verify — a $20 PayWay payment settles it.", .success)
            case .payWayDecline:
                tally.revived += 1
                card.markNeedsPayWayVerify()
                onNeedsPayWayVerify?(card)
                onLog?("\(name) — the bank accepted the tokenise test after PayWay declined it. Moved to Needs PayWay Verify — a $20 PayWay payment settles it.", .success)
            case .boatFactsDecline:
                tally.revived += 1
                card.markNeedsPayWayVerify()
                onNeedsPayWayVerify?(card)
                onLog?("\(name) — the bank accepted the tokenise test after BoatFacts declined it, so the decline is in doubt. Moved to Needs PayWay Verify — a $20 PayWay payment settles it.", .success)
            }

        case .declined(let reason, let failCode, let cvnResponse):
            let record = TokenisationRecord.make(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                formattedExpiry: card.formattedExpiry,
                externalID: activeExternalID,
                outcome: .declined,
                cvnResponse: cvnResponse,
                errorMessage: reason ?? failCode ?? "The bank declined the card.",
                cvv: card.cvv
            )
            card.applyTokenisation(record)
            recordSink(record)
            let detail = reason ?? failCode ?? "no reason given"
            switch subject {
            case .ppsrPass:
                tally.revived += 1
                card.markForRetestAfterDoubleCheck(
                    RetestMark(
                        accountCode: "",
                        contradicts: "PPSR passed it, but the bank declined the tokenise test"
                    )
                )
                onLog?("\(name) — the bank declined it (\(detail)), so the PPSR pass is in doubt. Back in the queue to be re-tested.", .warning)
            case .ppsrFail:
                tally.confirmed += 1
                onLog?("\(name) — the bank refused it too (\(detail)). Fail confirmed.", .error)
                onConfirmedDead?(card)
            case .payWayDecline:
                // A PayWay result never changes a card's status and never deletes a
                // card — confirming the decline records the agreement and leaves the
                // card where it is.
                tally.confirmed += 1
                onLog?("\(name) — the bank refused the tokenise test too (\(detail)). PayWay decline confirmed; the card's status is unchanged.", .warning)
            case .boatFactsDecline:
                // BoatFacts is PPSR's equal, so its decline is confirmed the
                // same way a PPSR fail is: the bank agreeing makes it final.
                // The card is already dead — `applyBoatFacts` wrote that — and
                // the death certificate settles what happens next.
                tally.confirmed += 1
                onLog?("\(name) — the bank refused the tokenise test too (\(detail)). BoatFacts decline confirmed.", .error)
                onConfirmedDead?(card)
            }

        case .undetermined(let reason, let code):
            let record = TokenisationRecord.make(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                formattedExpiry: card.formattedExpiry,
                externalID: activeExternalID,
                outcome: .undetermined,
                authorizationCode: code ?? settleCode,
                errorMessage: reason,
                cvv: card.cvv
            )
            // Recorded, but the card is not moved. A maybe is not a reason to
            // undo a fail, and it is certainly not a reason to delete a card.
            card.applyTokenisation(record)
            recordSink(record)
            tally.unclear += 1
            onLog?("\(name) — the second opinion could not tell (\(reason)). Left as it was.", .warning)

        case .notAttempted(let reason):
            tally.unclear += 1
            onLog?("\(name) — nothing was sent (\(reason)). Left as it was.", .warning)

        case .requestRejected(let reason, let statusCode):
            // The service refused the request itself. Every card behind this one
            // would be refused the same way, so the pass stops and says so once.
            tally.unclear += 1
            blockedReason = reason
            let code = statusCode > 0 ? " (HTTP \(statusCode))" : ""
            onLog?(
                "Double-checking stopped — the payment service refused the request itself\(code): \(reason). "
                    + "No card was judged on this.",
                .error
            )
        }
    }
}
