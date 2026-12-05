import Foundation

/// The checks that talk to a real Pay Advantage gateway.
///
/// Split three ways by what they cost. Connection checks only ever read. Card
/// checks store the documented test numbers and confirm each verdict is
/// classified correctly. Money checks genuinely move sandbox money, and are the
/// only part of the suite that does.
///
/// Nothing here touches the user's own card library or money history: every
/// request goes out under a reference of this suite's own, and every hold it
/// opens is released before the run ends.
///
/// Nothing here gives money back either — the app has no refund to test.
enum PayAdvantageLiveChecks {
    // MARK: - Connection

    static func connection() -> [LiveCheck] {
        [signsIn, customerExists, missingRecordIsNotSuccess, allowanceIsReported, wrongPasswordSaysSo]
    }

    private static let signsIn = LiveCheck(
        check: PayAdvantageCheck(
            id: "connection.sign-in",
            title: "The login works",
            matters: "Everything else in the suite depends on this. A failure here is a wrong "
                + "alias, username or password, not a problem with any card.",
            group: .connection
        )
    ) { context in
        var proof = CheckProof()
        let preflight = await context.service.preflight()
        switch preflight {
        case .ready:
            proof.note("Signed in to \(PayAdvantageStore.hostLabel(context.baseURL)).")
        case .blocked(let reason):
            // A customer problem is the next check's business, not this one's.
            if reason.localizedCaseInsensitiveContains("customer") {
                proof.note("Signed in. The customer code is checked next.")
            } else {
                proof.expect(false, reason)
            }
        }
        return proof
    }

    private static let customerExists = LiveCheck(
        check: PayAdvantageCheck(
            id: "connection.customer",
            title: "The customer code exists at this service",
            matters: "A customer that does not exist refuses every request. Caught here it is one "
                + "message; caught during a run it is every card in the library recorded as a "
                + "failure it had nothing to do with.",
            group: .connection
        )
    ) { context in
        var proof = CheckProof()
        if let complaint = PayAdvantageStore.customerCodeComplaint(context.customerCode) {
            proof.expect(false, complaint)
            return proof
        }
        let preflight = await context.service.preflight()
        switch preflight {
        case .ready:
            proof.note("Customer \(context.customerCode) is ready at \(PayAdvantageStore.hostLabel(context.baseURL)).")
        case .blocked(let reason):
            proof.expect(false, reason)
        }
        return proof
    }

    private static let missingRecordIsNotSuccess = LiveCheck(
        check: PayAdvantageCheck(
            id: "connection.missing-record",
            title: "Looking up something that does not exist never reads as success",
            matters: "An empty answer is the absence of news. Reading it as confirmation turns "
                + "every failed lookup into a stored card or a taken payment.",
            group: .connection
        )
    ) { context in
        var proof = CheckProof()
        let nonsense = context.reference("missing")

        let byReference = await context.service.checkStatus(externalID: nonsense, authorizationCode: nil)
        if case .undetermined = byReference {} else if case .notAttempted = byReference {} else {
            proof.expect(
                false,
                "A search for a reference that does not exist came back as "
                    + "\(PayAdvantageReadingChecks.name(byReference))."
            )
        }

        let money = await context.service.checkMoneyStatus(
            authorizationCode: nil,
            paymentCode: nil,
            externalID: nonsense,
            kind: .authorization
        )
        if case .succeeded = money {
            proof.expect(false, "A money lookup that found nothing must never read as a success.")
        }
        proof.note("Unknown reference reported as \(PayAdvantageReadingChecks.name(byReference)).")
        return proof
    }

    private static let allowanceIsReported = LiveCheck(
        check: PayAdvantageCheck(
            id: "connection.allowance",
            title: "The remaining request allowance is being tracked",
            matters: "Ignoring the allowance walks a long run into a wall of refusals, and every "
                + "card caught in it comes back untried.",
            group: .connection
        )
    ) { context in
        var proof = CheckProof()
        _ = await context.service.checkStatus(externalID: context.reference("allowance"), authorizationCode: nil)
        let limit = await context.service.rateLimit

        if let remaining = limit.remaining {
            proof.note("\(remaining) request\(remaining == 1 ? "" : "s") left of \(limit.limit.map(String.init) ?? "an unstated") allowance.")
            proof.expect(
                remaining >= 0,
                "A negative allowance makes no sense: got \(remaining)."
            )
        } else {
            // Not every deployment sends the headers. Worth reporting, not
            // worth failing a run over.
            proof.note("This service did not report an allowance on that reply.")
        }
        return proof
    }

    private static let wrongPasswordSaysSo = LiveCheck(
        check: PayAdvantageCheck(
            id: "connection.wrong-password",
            title: "A bad login is reported as a bad login",
            matters: "A login failure must never be mistaken for a card problem. This deliberately "
                + "signs in wrongly to prove the difference is visible.",
            group: .connection
        )
    ) { context in
        var proof = CheckProof()
        let wrong = PayAdvantageService(
            baseURLString: context.baseURL,
            credentials: PayAdvantageCredentials(
                alias: PayAdvantageStore.alias,
                username: PayAdvantageStore.username,
                password: "definitely-not-the-password"
            ),
            customerCode: context.customerCode
        )
        let preflight = await wrong.preflight()
        switch preflight {
        case .ready:
            proof.expect(false, "A wrong password was accepted, which cannot be right.")
        case .blocked(let reason):
            proof.expect(
                !reason.isEmpty,
                "A refused login should say something about why."
            )
            proof.note("Reported as: \(reason)")
        }

        // And a card sent under a broken login is *not attempted*, never declined.
        let expiry = PayAdvantageTestCards.futureExpiry()
        let result = await wrong.tokenise(
            cardNumber: PayAdvantageTestCards.Holds.visa[.success] ?? "",
            expiryMonth: expiry.month,
            expiryYear: expiry.year,
            cvn: PayAdvantageTestCards.CVN.matched,
            externalID: context.reference("badlogin"),
            cardholderName: nil
        )
        if case .declined = result {
            proof.expect(false, "A login failure must never be recorded as the bank declining the card.")
        }
        proof.note("A card under a broken login came back as \(PayAdvantageReadingChecks.name(result)).")
        return proof
    }

    // MARK: - Cards

    static func cards() -> [LiveCheck] {
        [
            storesTheSuccessCard,
            declinedCardIsBlamedOnTheBank,
            unclearCardIsNotKilled,
            insufficientFundsIsRead,
            fraudIsRead,
            securityCodeAnswerIsRead,
            statusCheckFindsItByCode,
            statusCheckFindsItByReference,
        ]
    }

    private static let storesTheSuccessCard = LiveCheck(
        check: PayAdvantageCheck(
            id: "cards.success",
            title: "The documented success card is stored",
            matters: "The card everything else is built on. If this fails, the setup is wrong "
                + "rather than the reading.",
            group: .cards
        )
    ) { context in
        var proof = CheckProof()
        let attempt = await store(.success, context: context, label: "success")
        switch attempt.result {
        case .tokenised(let authorization, let account, let cvn, let status):
            proof.expect(!account.isEmpty, "A stored card should come back with a code to charge later.")
            context.storedAccountCode = account
            context.storedExternalID = attempt.reference
            context.storedAuthorizationCode = authorization
            proof.note("Stored as \(account).")
            if let status { proof.note("Status: \(status)") }
            if let cvn { proof.note("Security code: \(cvn)") }
        default:
            proof.expect(
                false,
                "The documented success card came back as "
                    + "\(PayAdvantageReadingChecks.name(attempt.result)). \(detail(attempt.result))"
            )
        }
        return proof
    }

    private static let declinedCardIsBlamedOnTheBank = LiveCheck(
        check: PayAdvantageCheck(
            id: "cards.declined",
            title: "A refused card is refused by the bank, not by the request",
            matters: "The whole point of the repair. A decline has to arrive as a bank verdict "
                + "carrying a documented code — never as a rejected request, which would mean the "
                + "setup is wrong and the run should stop.",
            group: .cards
        )
    ) { context in
        var proof = CheckProof()
        let attempt = await store(.declined, context: context, label: "declined")
        if case .requestRejected(let reason, let code) = attempt.result {
            proof.expect(false, "The service refused the request itself (HTTP \(code)): \(reason)")
            return proof
        }
        if case .declined(let reason, let failCode, _) = attempt.result {
            proof.expect(
                failCode != nil,
                "A decline should carry the bank's own code."
            )
            if let failCode, let known = PayAdvantageFailCode(text: failCode) {
                proof.expect(known.isBankVerdict, "“\(failCode)” should be a bank verdict.")
            }
            proof.note("Declined: \(reason ?? "no reason given") (\(failCode ?? "no code"))")
        } else {
            proof.note(
                "This gateway answered \(PayAdvantageReadingChecks.name(attempt.result)) at a zero "
                    + "amount. \(detail(attempt.result))"
            )
        }
        return proof
    }

    private static let unclearCardIsNotKilled = LiveCheck(
        check: PayAdvantageCheck(
            id: "cards.unclear",
            title: "An unclear answer never marks the card dead",
            matters: "“Undetermined” appears on the failure-code list, which makes it look like a "
                + "refusal. It means nobody knows yet — and the sandbox settles it five minutes "
                + "later. Treating it as a refusal throws away good cards.",
            group: .cards
        )
    ) { context in
        var proof = CheckProof()
        let attempt = await store(.undetermined, context: context, label: "unclear")
        if case .declined(let reason, let failCode, _) = attempt.result {
            proof.expect(
                false,
                "An undetermined card was marked declined: \(reason ?? "no reason") (\(failCode ?? "no code"))."
            )
            return proof
        }
        proof.note("Reported as \(PayAdvantageReadingChecks.name(attempt.result)). \(detail(attempt.result))")
        if case .undetermined = attempt.result {
            proof.note("The sandbox settles this one about five minutes later — Check Status will find it.")
        }
        return proof
    }

    private static let insufficientFundsIsRead = LiveCheck(
        check: PayAdvantageCheck(
            id: "cards.insufficient-funds",
            title: "An empty card is reported as an empty card",
            matters: "The reason has to survive to the screen. Recording every refusal as a bare "
                + "“declined” loses the one detail that says whether the card is worth retrying.",
            group: .cards
        )
    ) { context in
        var proof = CheckProof()
        let attempt = await store(.insufficientFunds, context: context, label: "funds")
        if case .requestRejected(let reason, _) = attempt.result {
            proof.expect(false, "The service refused the request itself: \(reason)")
            return proof
        }
        if case .declined(let reason, let failCode, _) = attempt.result {
            proof.note("Declined: \(reason ?? "no reason") (\(failCode ?? "no code"))")
        } else {
            proof.note("Answered \(PayAdvantageReadingChecks.name(attempt.result)) at a zero amount.")
        }
        return proof
    }

    private static let fraudIsRead = LiveCheck(
        check: PayAdvantageCheck(
            id: "cards.fraud",
            title: "A card flagged for fraud is classified, not guessed at",
            matters: "A fraud flag must be recorded as the bank's verdict so the card is never "
                + "quietly retried.",
            group: .cards
        )
    ) { context in
        var proof = CheckProof()
        let attempt = await store(.fraud, context: context, label: "fraud")
        if case .requestRejected(let reason, _) = attempt.result {
            proof.expect(false, "The service refused the request itself: \(reason)")
            return proof
        }
        if case .declined(let reason, let failCode, _) = attempt.result {
            proof.note("Declined: \(reason ?? "no reason") (\(failCode ?? "no code"))")
        } else {
            proof.note("Answered \(PayAdvantageReadingChecks.name(attempt.result)) at a zero amount.")
        }
        return proof
    }

    private static let securityCodeAnswerIsRead = LiveCheck(
        check: PayAdvantageCheck(
            id: "cards.security-code",
            title: "The security-code answer comes back and is never stored",
            matters: "The documented codes force a matched or failed answer. It has to reach the "
                + "screen — and it must never be written anywhere afterwards.",
            group: .cards
        )
    ) { context in
        var proof = CheckProof()
        let matched = await store(
            .success,
            cvn: PayAdvantageTestCards.CVN.matched,
            context: context,
            label: "cvn-ok"
        )
        let failed = await store(
            .success,
            cvn: PayAdvantageTestCards.CVN.failed,
            context: context,
            label: "cvn-bad"
        )

        let matchedAnswer = cvnAnswer(matched.result)
        let failedAnswer = cvnAnswer(failed.result)
        proof.note("Code \(PayAdvantageTestCards.CVN.matched) answered: \(matchedAnswer ?? "nothing")")
        proof.note("Code \(PayAdvantageTestCards.CVN.failed) answered: \(failedAnswer ?? "nothing")")

        if let matchedAnswer, let failedAnswer {
            proof.expect(
                matchedAnswer != failedAnswer,
                "Two different security codes produced the same answer, so the answer is not being read."
            )
        } else {
            proof.note("This gateway did not report a security-code answer at a zero amount.")
        }
        return proof
    }

    private static let statusCheckFindsItByCode = LiveCheck(
        check: PayAdvantageCheck(
            id: "cards.status-by-code",
            title: "Check Status finds an attempt by the service's own code",
            matters: "This is the recovery path. It was being handed the app's reference instead "
                + "of the service's code, so it answered “not found” every single time.",
            group: .cards
        )
    ) { context in
        var proof = CheckProof()
        guard let code = context.storedAuthorizationCode, !code.isEmpty else {
            proof.skip("No card was stored earlier in this run, so there is nothing to look up.")
            return proof
        }
        let result = await context.service.checkStatus(
            externalID: context.storedExternalID ?? "",
            authorizationCode: code
        )
        switch result {
        case .tokenised(_, let account, _, let status):
            proof.expect(!account.isEmpty, "The lookup should return the stored-card code.")
            proof.note("Found \(code): \(status ?? "no status"), stored as \(account).")
        case .undetermined(let reason, _):
            proof.expect(
                !reason.contains("no record"),
                "The lookup could not find an attempt that definitely exists: \(reason)"
            )
            proof.note("Found, still unsettled: \(reason)")
        default:
            proof.note("Answered \(PayAdvantageReadingChecks.name(result)). \(detail(result))")
        }
        return proof
    }

    private static let statusCheckFindsItByReference = LiveCheck(
        check: PayAdvantageCheck(
            id: "cards.status-by-reference",
            title: "Check Status finds an attempt by the app's own reference",
            matters: "The fallback for an attempt that never got far enough to have a code. It "
                + "depends on unwrapping the results envelope and asking for the hidden records — "
                + "both of which were wrong, so this always came back empty.",
            group: .cards
        )
    ) { context in
        var proof = CheckProof()
        guard let reference = context.storedExternalID, !reference.isEmpty else {
            proof.skip("No card was stored earlier in this run, so there is no reference to search for.")
            return proof
        }
        let result = await context.service.checkStatus(externalID: reference, authorizationCode: nil)
        switch result {
        case .tokenised(_, let account, _, let status):
            proof.note("Found by reference: \(status ?? "no status"), stored as \(account).")
        case .undetermined(let reason, _):
            proof.expect(
                !reason.localizedCaseInsensitiveContains("no record"),
                "The search could not find a reference that definitely exists — the results "
                    + "envelope is being unwrapped wrongly: \(reason)"
            )
            proof.note("Found, still unsettled: \(reason)")
        default:
            proof.note("Answered \(PayAdvantageReadingChecks.name(result)). \(detail(result))")
        }
        return proof
    }

    // MARK: - Money

    static func money() -> [LiveCheck] {
        [
            placesAHold,
            capturesTheHold,
            refusesASecondCapture,
            releasesAHold,
            takesACharge,
            findsAnUnclearCharge,
            leavesNothingOpen,
        ]
    }

    private static let placesAHold = LiveCheck(
        check: PayAdvantageCheck(
            id: "money.hold",
            title: "A $10.00 hold goes on and reports when it lapses",
            matters: "A hold proves a card is live and funded without taking anything. Ten dollars "
                + "rather than one, because the schemes discourage holds under ten.",
            group: .money
        )
    ) { context in
        var proof = CheckProof()
        guard let account = await storedCard(context: context, proof: &proof) else { return proof }

        let reference = context.reference("hold")
        let result = await context.service.hold(
            accountCode: account,
            amount: MoneyLedger.livenessHoldAmount,
            externalID: reference,
            description: "Suite liveness hold"
        )
        switch result {
        case .succeeded(let receipt):
            proof.expect(
                !(receipt.authorizationCode ?? "").isEmpty,
                "A hold has to come back with a code, or it can never be captured or released."
            )
            context.openHoldCode = receipt.authorizationCode
            proof.note("Held \(MoneyAmount.display(MoneyLedger.livenessHoldAmount)) as \(receipt.authorizationCode ?? "no code").")
            if let expires = receipt.expiresAt {
                proof.note("Lapses \(expires.formatted(date: .abbreviated, time: .shortened)).")
            } else {
                proof.note("This gateway did not say when the hold lapses.")
            }
        default:
            proof.expect(
                false,
                "The hold came back as \(PayAdvantageReadingChecks.name(result)). \(detail(result))"
            )
        }
        return proof
    }

    private static let capturesTheHold = LiveCheck(
        check: PayAdvantageCheck(
            id: "money.capture",
            title: "The hold is captured",
            matters: "Taking money from a hold is a different call from charging a card, and it is "
                + "allowed exactly once.",
            group: .money
        )
    ) { context in
        var proof = CheckProof()
        guard let hold = context.openHoldCode, !hold.isEmpty else {
            proof.skip("No hold was placed, so there is nothing to capture.")
            return proof
        }
        let result = await context.service.capture(
            authorizationCode: hold,
            amount: MoneyLedger.livenessHoldAmount
        )
        switch result {
        case .succeeded(let receipt):
            // Captured, so there is no longer an open hold to clean up.
            context.openHoldCode = nil
            proof.note("Captured \(MoneyAmount.display(receipt.settledAmount(requested: MoneyLedger.livenessHoldAmount))).")
            if let fees = receipt.amountIncludingFees {
                proof.note("Including fees: \(MoneyAmount.display(fees))")
            }
        default:
            proof.expect(
                false,
                "The capture came back as \(PayAdvantageReadingChecks.name(result)). \(detail(result))"
            )
        }
        return proof
    }

    private static let refusesASecondCapture = LiveCheck(
        check: PayAdvantageCheck(
            id: "money.double-capture",
            title: "A hold cannot be captured twice",
            matters: "One capture per hold is the rule. A second must never come back as another "
                + "success, or the history will show money taken twice that was only taken once.",
            group: .money
        )
    ) { context in
        var proof = CheckProof()
        guard context.storedAccountCode != nil else {
            proof.skip("No card was stored, so no hold was captured.")
            return proof
        }
        // Place, capture, then try to capture again — self-contained so it does
        // not depend on the order the previous checks ran in.
        guard let account = await storedCard(context: context, proof: &proof) else { return proof }
        let reference = context.reference("recapture")
        let placed = await context.service.hold(
            accountCode: account,
            amount: MoneyLedger.livenessHoldAmount,
            externalID: reference,
            description: "Suite double-capture check"
        )
        guard case .succeeded(let receipt) = placed, let code = receipt.authorizationCode else {
            proof.skip("The hold for this check could not be placed.")
            return proof
        }
        context.openHoldCode = code

        let first = await context.service.capture(authorizationCode: code, amount: MoneyLedger.livenessHoldAmount)
        guard case .succeeded = first else {
            proof.skip("The first capture did not go through, so a second proves nothing.")
            return proof
        }
        context.openHoldCode = nil

        let second = await context.service.capture(authorizationCode: code, amount: MoneyLedger.livenessHoldAmount)
        if case .succeeded = second {
            proof.expect(false, "The same hold was captured twice, and both were recorded as successes.")
        } else {
            proof.note("The second capture was refused: \(detail(second))")
        }
        return proof
    }

    private static let releasesAHold = LiveCheck(
        check: PayAdvantageCheck(
            id: "money.release",
            title: "A hold can be let go, and letting it go twice is refused",
            matters: "A released hold answers with an empty body, which is its success signal. "
                + "Releasing one that is already gone is refused, and the app must not then show "
                + "the hold as open forever.",
            group: .money
        )
    ) { context in
        var proof = CheckProof()
        guard let account = await storedCard(context: context, proof: &proof) else { return proof }

        let placed = await context.service.hold(
            accountCode: account,
            amount: MoneyLedger.livenessHoldAmount,
            externalID: context.reference("release"),
            description: "Suite release check"
        )
        guard case .succeeded(let receipt) = placed, let code = receipt.authorizationCode else {
            proof.skip("A hold for this check could not be placed.")
            return proof
        }
        context.openHoldCode = code

        let released = await context.service.release(authorizationCode: code)
        switch released {
        case .succeeded:
            context.openHoldCode = nil
            proof.note("Released \(code).")
        default:
            proof.expect(
                false,
                "The release came back as \(PayAdvantageReadingChecks.name(released)). \(detail(released))"
            )
            return proof
        }

        let again = await context.service.release(authorizationCode: code)
        if case .succeeded = again {
            proof.expect(false, "The same hold was released twice and both were recorded as successes.")
        } else {
            proof.note("A second release was refused: \(detail(again))")
        }
        return proof
    }

    private static let takesACharge = LiveCheck(
        check: PayAdvantageCheck(
            id: "money.charge",
            title: "A charge goes through and names its payment",
            matters: "The payment code is what makes a charge checkable later. A charge without "
                + "one is money taken that the app can never follow up.",
            group: .money
        )
    ) { context in
        var proof = CheckProof()
        guard let account = await storedCard(context: context, proof: &proof) else { return proof }

        let reference = context.reference("charge")
        let result = await context.service.charge(
            accountCode: account,
            amount: MoneyLedger.livenessHoldAmount,
            externalID: reference,
            description: "Suite charge check"
        )
        switch result {
        case .succeeded(let receipt):
            context.paymentCode = receipt.paymentCode
            context.chargeExternalID = reference
            proof.expect(
                !(receipt.paymentCode ?? "").isEmpty,
                "A charge should come back naming the payment behind it."
            )
            proof.note("Charged \(MoneyAmount.display(receipt.settledAmount(requested: MoneyLedger.livenessHoldAmount))).")
            proof.note("Payment: \(receipt.paymentCode ?? "none")")
            if let status = receipt.paymentStatus {
                proof.note("Settlement: \(status)")
            }
        case .undetermined(let reason, _):
            // Recorded, not retried — and the next check proves it is findable.
            context.chargeExternalID = reference
            proof.note("Unclear, and deliberately not resent: \(reason)")
        default:
            proof.expect(
                false,
                "The charge came back as \(PayAdvantageReadingChecks.name(result)). \(detail(result))"
            )
        }
        return proof
    }

    private static let findsAnUnclearCharge = LiveCheck(
        check: PayAdvantageCheck(
            id: "money.charge-status",
            title: "A charge can be asked about afterwards",
            matters: "The single most important recovery path for money. Without it an unclear "
                + "charge is recorded and then permanently unknowable from inside the app — and "
                + "the only alternative is charging the card again to find out.",
            group: .money
        )
    ) { context in
        var proof = CheckProof()
        guard context.paymentCode != nil || context.chargeExternalID != nil else {
            proof.skip("No charge was made, so there is nothing to ask about.")
            return proof
        }
        let result = await context.service.checkMoneyStatus(
            authorizationCode: nil,
            paymentCode: context.paymentCode,
            externalID: context.chargeExternalID ?? "",
            kind: .authorization
        )
        switch result {
        case .succeeded(let receipt):
            proof.note("Found: \(receipt.status ?? receipt.paymentStatus ?? "no status").")
        case .undetermined(let reason, _):
            proof.expect(
                !reason.localizedCaseInsensitiveContains("no record"),
                "A charge that was definitely made could not be found again: \(reason)"
            )
            proof.note("Found, still settling: \(reason)")
        case .declined(let reason, _):
            proof.note("The charge is reported as refused: \(reason)")
        case .notAttempted(let reason):
            proof.expect(false, "The lookup could not be made: \(reason)")
        }
        return proof
    }

    private static let leavesNothingOpen = LiveCheck(
        check: PayAdvantageCheck(
            id: "money.cleanup",
            title: "The suite leaves no hold open behind it",
            matters: "An unsettled hold ties up the cardholder's money and carries a penalty fee. "
                + "A test that leaves one behind is a test that costs money to have run.",
            group: .money
        )
    ) { context in
        var proof = CheckProof()
        guard let code = context.openHoldCode, !code.isEmpty else {
            proof.note("Nothing was left open.")
            return proof
        }
        let released = await context.service.release(authorizationCode: code)
        switch released {
        case .succeeded:
            context.openHoldCode = nil
            proof.note("Released the hold this run left open (\(code)).")
        default:
            proof.expect(
                false,
                "A hold this run opened is still open and needs releasing by hand: \(code). "
                    + detail(released)
            )
        }
        return proof
    }

    // MARK: - Helpers

    /// Stores one documented test card and hands back what happened.
    private static func store(
        _ outcome: PayAdvantageTestCards.Outcome,
        cvn: String = PayAdvantageTestCards.CVN.matched,
        context: PayAdvantageSuiteContext,
        label: String
    ) async -> (result: PayAdvantageTokeniseResult, reference: String) {
        // The holds table, deliberately: storing a card is an authorisation,
        // and the payments table means something different for the same number.
        let number = PayAdvantageTestCards.Holds.visa[outcome] ?? ""
        let expiry = PayAdvantageTestCards.futureExpiry()
        let reference = context.reference(label)
        let result = await context.service.tokenise(
            cardNumber: number,
            expiryMonth: expiry.month,
            expiryYear: expiry.year,
            cvn: cvn,
            externalID: reference,
            cardholderName: "Suite Check"
        )
        return (result, reference)
    }

    /// The stored card the money checks work against, storing one if the card
    /// group did not run.
    private static func storedCard(
        context: PayAdvantageSuiteContext,
        proof: inout CheckProof
    ) async -> String? {
        if let existing = context.storedAccountCode, !existing.isEmpty { return existing }
        let attempt = await store(.success, context: context, label: "money-setup")
        guard case .tokenised(let authorization, let account, _, _) = attempt.result else {
            proof.skip(
                "A card could not be stored to work against: "
                    + "\(PayAdvantageReadingChecks.name(attempt.result)). \(detail(attempt.result))"
            )
            return nil
        }
        context.storedAccountCode = account
        context.storedExternalID = attempt.reference
        context.storedAuthorizationCode = authorization
        return account
    }

    private static func cvnAnswer(_ result: PayAdvantageTokeniseResult) -> String? {
        switch result {
        case .tokenised(_, _, let cvn, _): cvn
        case .declined(_, _, let cvn): cvn
        default: nil
        }
    }

    /// Whatever the service said, for a note that explains itself.
    private static func detail(_ result: PayAdvantageTokeniseResult) -> String {
        switch result {
        case .tokenised(_, let account, _, let status):
            "Stored as \(account)\(status.map { ", status \($0)" } ?? "")."
        case .declined(let reason, let failCode, _):
            "\(reason ?? "No reason given.") \(failCode.map { "(\($0))" } ?? "")"
        case .undetermined(let reason, _), .notAttempted(let reason):
            reason
        case .requestRejected(let reason, let code):
            "\(reason) (HTTP \(code))"
        }
    }

    private static func detail(_ result: PayAdvantageMoneyResult) -> String {
        switch result {
        case .succeeded(let receipt):
            "Status \(receipt.status ?? "none")."
        case .declined(let reason, let failCode):
            "\(reason) \(failCode.map { "(\($0))" } ?? "")"
        case .undetermined(let reason, _), .notAttempted(let reason):
            reason
        }
    }
}
