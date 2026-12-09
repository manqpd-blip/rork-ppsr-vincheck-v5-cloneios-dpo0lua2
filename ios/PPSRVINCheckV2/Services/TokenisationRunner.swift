import Foundation

/// The finished shape of one tokenisation run.
nonisolated struct TokenisationSummary: Sendable, Equatable {
    let stored: Int
    let declined: Int
    let failed: Int
    let undetermined: Int
    let finishedAt: Date
    let stoppedEarly: Bool

    /// The cards that came back stored, for the summary's copy list.
    let storedCards: [StoredCardLine]

    /// Why the run stopped itself, when it did. A setup problem that would
    /// refuse every card reads far better once than once per card.
    var abortReason: String?

    nonisolated struct StoredCardLine: Sendable, Equatable {
        /// The card, whole. The summary sheet draws exactly this.
        let number: String
        let brand: String
        let accountCode: String
    }

    var total: Int { stored + declined + failed + undetermined }
}

/// Processes cards one at a time, strictly in the order given.
///
/// The whole point of this type is the sequencing: nothing here may ever run
/// two cards at once. A card is never *sent* twice — but an answer that has not
/// finished arriving is waited on rather than filed as unknown, which is what
/// `TokenisationSettler` does before anything is recorded. A failure never stops
/// the run; the next card is always taken.
@MainActor
final class TokenisationRunner {
    struct Tally: Sendable, Equatable {
        var stored = 0
        var declined = 0
        var failed = 0
        var undetermined = 0

        var total: Int { stored + declined + failed + undetermined }
    }

    private(set) var tally = Tally()

    /// Set when the service refused the request itself rather than a card.
    ///
    /// Every card in the run would be refused the same way, so the run stops
    /// and says so once instead of marching a whole library past a service
    /// that was never going to accept any of it.
    private(set) var abortReason: String?

    var onLog: ((String, LogEntry.Level) -> Void)?
    /// Called when a card leaves the queue and work begins — wave bookkeeping
    /// moves it from unstarted to in-flight here.
    var onCardStarted: ((TestCard) -> Void)?
    /// Called after a card settles, for saving and progress.
    var onCardFinished: ((TestCard) -> Void)?
    /// Where a record goes. The store by default; tests replace this.
    var recordSink: (TokenisationRecord) -> Void = { TokenisationRecordStore.shared.append($0) }

    /// How long to wait between re-asks about an unfinished answer.
    var settleWaits: [Int] = TokenisationSettler.waitsMilliseconds
    /// Replaced in tests so a run settles instantly instead of in real seconds.
    var settleSleep: @Sendable (Int) async -> Void = { milliseconds in
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }
    /// The pace the run keeps between cards, and the backoff it serves when
    /// the payment service asks for fewer requests. Always on: tokenising is
    /// a courtesy the service throttles, and a run that sprints is a run that
    /// gets every card behind a 429.
    var pacing = TokenisationPacing()

    /// Runs every card, one after another, until done, paused, stopped or
    /// cancelled.
    ///
    /// - Returns: The final tallies. A pause waits in place; a stop or a task
    ///   cancellation ends the run early. Both are clean endings, never
    ///   thrown errors.
    func run(
        cards: [TestCard],
        service: any TokenisationServicing,
        customerCode: String,
        isPaused: () -> Bool,
        isStopped: () -> Bool
    ) async -> Tally {
        tally = Tally()
        abortReason = nil

        // The setup is checked once, before a single card is sent. A bad
        // customer code used to be discovered one card at a time, with every
        // one of them recorded against a card that was never actually tried.
        let preflight = await service.preflight()
        if let reason = preflight.reason {
            abortReason = reason
            onLog?("Nothing was sent — \(reason)", .error)
            return tally
        }

        pacing.beginRun()
        let total = cards.count
        onLog?(
            "Tokenise queue: \(total) card\(total == 1 ? "" : "s"), paced "
                + "\(pacing.baseDelayMs)–\(pacing.maxDelayMs) ms between cards "
                + "(+\(pacing.growthMs) ms each), rate-limit backoff "
                + "\(pacing.rateLimitBackoffMs.map { "\($0 / 1000)s" }.joined(separator: " → "))",
            .info
        )
        for (index, card) in cards.enumerated() {
            while isPaused() && !isStopped() && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
            }
            if isStopped() || Task.isCancelled { break }
            let position = index + 1
            let shown = CardDigits.grouped(card.number)
            // The polite gap between cards, growing a little as the run goes
            // on: the payment service throttles bursts, so a run that walks
            // is a run that finishes.
            if index > 0 {
                let waitMs = pacing.nextInterCardDelayMs()
                onLog?(
                    "Tokenise pace \(position)/\(total): waiting \(waitMs) ms before "
                        + "\(card.brand.rawValue) \(shown) "
                        + "(stored \(tally.stored), declined \(tally.declined), "
                        + "failed \(tally.failed), unclear \(tally.undetermined))",
                    .info
                )
                await settleSleep(waitMs)
            } else {
                onLog?(
                    "Tokenise queue \(position)/\(total): \(card.brand.rawValue) \(shown)",
                    .info
                )
            }
            if isStopped() || Task.isCancelled { break }
            onCardStarted?(card)
            await process(card, service: service, customerCode: customerCode)
            onCardFinished?(card)
            if abortReason != nil {
                onLog?(
                    "Tokenise queue stopped after \(position)/\(total) — \(abortReason ?? "aborted")",
                    .warning
                )
                break
            }
        }
        return tally
    }

    /// One card, start to finish. The only way a card is ever processed.
    private func process(
        _ card: TestCard,
        service: any TokenisationServicing,
        customerCode: String
    ) async {
        // Busy while the bank answers. A tokenise success may promote Working
        // via `applyTokenisation`; a decline stays badge-only. Verify routing
        // and fail confirmation live in DoubleCheckRunner, not here.
        let endBusy = card.beginBusy()
        defer { endBusy() }
        // One reference per attempt: what a status check later asks by, and
        // what makes two attempts on the same card distinguishable.
        let externalID = "ppsr-vincheck-\(UUID().uuidString)"
        let shown = CardDigits.grouped(card.number)
        let log = { [weak self] (message: String, level: LogEntry.Level) in
            self?.onLog?(message, level)
        }

        guard let month = card.expiryMonthValue, let year = card.expiryFullYear else {
            let record = TokenisationRecord.make(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                formattedExpiry: card.formattedExpiry,
                externalID: externalID,
                outcome: .failed,
                errorMessage: "The expiry could not be read, so nothing was sent.",
                cvv: card.cvv
            )
            card.applyTokenisation(record)
            tally.failed += 1
            recordSink(record)
            log("\(card.brand.rawValue) \(shown) — nothing sent (expiry unreadable)", .warning)
            return
        }

        let sent = await service.tokenise(
            cardNumber: card.number,
            expiryMonth: month,
            expiryYear: year,
            cvn: card.cvv,
            externalID: externalID,
            cardholderName: card.billing?.cardholderName ?? ""
        )

        // An answer that has not finished arriving is not a verdict. Waiting for
        // it here is what the user was previously doing by hand, one card at a
        // time, on a screen that should never have needed opening.
        var settleCode: String? = {
            if case .undetermined(_, let code) = sent { return code }
            if case .tokenised(let code, _, _, _) = sent { return code }
            return nil
        }()
        var settled = await TokenisationSettler.settle(
            initial: sent,
            externalID: externalID,
            authorizationCode: settleCode,
            service: service,
            waits: settleWaits,
            sleep: settleSleep
        )

        // A rate limit is the one nothing-sent ending worth waiting on: the
        // service is asking for fewer requests, not saying anything about the
        // card. Never re-POST under the same externalID — money that may have
        // moved is checked, not resent. Status-check first; only mint a new
        // reference when the service has no record.
        var rateLimitAttempts = 0
        while case .notAttempted(let limitedReason) = settled.result,
              PayAdvantageParsing.isRateLimitReason(limitedReason),
              !Task.isCancelled {
            guard let backoff = pacing.backoffDelayMs(afterAttempts: rateLimitAttempts) else {
                let record = TokenisationRecord.make(
                    cardID: card.id,
                    number: card.number,
                    brand: card.brand.rawValue,
                    formattedExpiry: card.formattedExpiry,
                    externalID: externalID,
                    outcome: .failed,
                    errorMessage: limitedReason,
                    cvv: card.cvv
                )
                tally.failed += 1
                abortReason = "The payment service kept rate-limiting the run — "
                    + "\(rateLimitAttempts + 1) waits were served. \(limitedReason) No card was judged on this."
                card.applyTokenisation(record)
                recordSink(record)
                log(
                    "\(card.brand.rawValue) \(shown) — still rate-limited after \(rateLimitAttempts + 1) waits. "
                        + "The run stops here; the card is untouched.",
                    .error
                )
                return
            }
            rateLimitAttempts += 1
            log(
                "\(card.brand.rawValue) \(shown) — the payment service asked for fewer requests; "
                    + "waiting \(backoff) ms then checking status before any new send (\(rateLimitAttempts)/\(pacing.rateLimitBackoffMs.count))",
                .warning
            )
            await settleSleep(backoff)
            if Task.isCancelled { break }
            let status = await service.checkStatus(
                externalID: externalID,
                authorizationCode: settleCode
            )
            switch status {
            case .tokenised, .declined:
                settled = TokenisationSettler.Settled(result: status, reasks: settled.reasks)
            case .undetermined(_, let code):
                settleCode = code ?? settleCode
                settled = await TokenisationSettler.settle(
                    initial: status,
                    externalID: externalID,
                    authorizationCode: settleCode,
                    service: service,
                    waits: settleWaits,
                    sleep: settleSleep
                )
            case .notAttempted(let reason) where PayAdvantageParsing.isRateLimitReason(reason):
                settled = TokenisationSettler.Settled(result: status, reasks: settled.reasks)
            case .notAttempted, .requestRejected:
                // No record / lookup refused — safe to mint a new reference once.
                let freshID = "ppsr-vincheck-\(UUID().uuidString)"
                let retried = await service.tokenise(
                    cardNumber: card.number,
                    expiryMonth: month,
                    expiryYear: year,
                    cvn: card.cvv,
                    externalID: freshID,
                    cardholderName: card.billing?.cardholderName ?? ""
                )
                if case .undetermined(_, let code) = retried { settleCode = code }
                if case .tokenised(let code, _, _, _) = retried { settleCode = code }
                settled = await TokenisationSettler.settle(
                    initial: retried,
                    externalID: freshID,
                    authorizationCode: settleCode,
                    service: service,
                    waits: settleWaits,
                    sleep: settleSleep
                )
            }
        }
        let result = settled.result
        let waited = settled.reasks > 0
            ? " after waiting for the answer (\(settled.reasks) re-ask\(settled.reasks == 1 ? "" : "s"))"
            : ""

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
            tally.stored += 1
            log(
                "\(card.brand.rawValue) \(shown) — tokenised, stored as \(accountCode)\(waited). "
                    + "Moved to Working / Passed.",
                .success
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
            tally.declined += 1
            log(
                "\(card.brand.rawValue) \(shown) — declined (\(reason ?? failCode ?? "no reason given"))\(waited). "
                    + "Kept as a badge only — a decline is not a PPSR result.",
                .error
            )

        case .undetermined(let reason, let code):
            record = TokenisationRecord.make(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                formattedExpiry: card.formattedExpiry,
                externalID: externalID,
                outcome: .undetermined,
                authorizationCode: code ?? settleCode,
                errorMessage: reason,
                cvv: card.cvv
            )
            tally.undetermined += 1
            let asked = settled.reasks > 0
                ? " after \(settled.reasks) re-ask\(settled.reasks == 1 ? "" : "s")"
                : ""
            log(
                "\(card.brand.rawValue) \(shown) — still unclear\(asked), flagged for a status check (\(reason))",
                .warning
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
            tally.failed += 1
            log("\(card.brand.rawValue) \(shown) — nothing was sent (\(reason))", .warning)

        case .requestRejected(let reason, let statusCode):
            // The service refused the request, not the card. The card is left
            // exactly as it was found — never marked dead for somebody else's
            // mistake — and the run stops, because the next card would be
            // refused for the same reason.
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
            tally.failed += 1
            abortReason = reason
            let code = statusCode > 0 ? " (HTTP \(statusCode))" : ""
            log(
                "Run stopped — the payment service refused the request itself\(code): \(reason). "
                    + "No card was judged on this.",
                .error
            )
        }

        card.applyTokenisation(record)
        recordSink(record)
    }
}
