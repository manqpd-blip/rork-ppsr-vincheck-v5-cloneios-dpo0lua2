import Testing
import Foundation
@testable import PPSRVINCheckV2

/// A payment service that answers tokenise and status checks from scripts.
///
/// Records both call orders, because the two properties that matter most here
/// cannot be seen in the result alone: that a card is sent exactly once, and
/// that re-asking happens by lookup rather than by sending it again.
private actor ScriptedPayService: TokenisationServicing {
    private var sendAnswers: [PayAdvantageTokeniseResult]
    private var statusAnswers: [PayAdvantageTokeniseResult]
    private let preflightAnswer: PayAdvantagePreflight

    private(set) var sends: [String] = []
    private(set) var lookups: [String] = []

    init(
        sends: [PayAdvantageTokeniseResult],
        statuses: [PayAdvantageTokeniseResult] = [],
        preflight: PayAdvantagePreflight = .ready
    ) {
        self.sendAnswers = sends
        self.statusAnswers = statuses
        self.preflightAnswer = preflight
    }

    func preflight() async -> PayAdvantagePreflight { preflightAnswer }

    func tokenise(
        cardNumber: String,
        expiryMonth: Int,
        expiryYear: Int,
        cvn: String,
        externalID: String,
        cardholderName: String?
    ) async -> PayAdvantageTokeniseResult {
        sends.append(externalID)
        guard !sendAnswers.isEmpty else {
            return .undetermined(reason: "no send answer scripted", authorizationCode: nil)
        }
        return sendAnswers.count == 1 ? sendAnswers[0] : sendAnswers.removeFirst()
    }

    func checkStatus(externalID: String, authorizationCode: String?) async -> PayAdvantageTokeniseResult {
        lookups.append(externalID)
        guard !statusAnswers.isEmpty else {
            return .undetermined(reason: "still nothing", authorizationCode: nil)
        }
        return statusAnswers.count == 1 ? statusAnswers[0] : statusAnswers.removeFirst()
    }
}

private func makeCard(
    _ number: String = "4200000000000000",
    month: String = "09",
    year: String = "31",
    cvv: String = "123"
) -> TestCard {
    TestCard(number: number, expiryMonth: month, expiryYear: year, cvv: cvv)
}

private let stored = PayAdvantageTokeniseResult.tokenised(
    authorizationCode: "ZBRU6A",
    accountCode: "YBRU6A",
    cvnResponse: "matched",
    status: "Approved"
)

private let refused = PayAdvantageTokeniseResult.declined(
    reason: "Do not honour",
    failCode: "05",
    cvnResponse: "nomatch"
)

/// No real waiting: every test here would otherwise sit for half a minute.
private let noWait: @Sendable (Int) async -> Void = { _ in }

// MARK: - Waiting for the answer

/// The bug these cover: a slow authorisation comes back unfinished, the app
/// filed that non-answer as the verdict, and the card read as unknown until
/// somebody opened it and pressed refresh. Waiting is what that person was doing.
struct TokenisationSettlerTests {
    @Test func aFinalAnswerIsNeverReasked() async {
        let service = ScriptedPayService(sends: [stored], statuses: [refused])

        let settled = await TokenisationSettler.settle(
            initial: stored,
            externalID: "ref-1",
            service: service,
            sleep: noWait
        )

        #expect(settled.reasks == 0)
        #expect(await service.lookups.isEmpty, "a finished attempt is never asked about again")
        if case .tokenised = settled.result {} else {
            Issue.record("A stored card should stay stored")
        }
    }

    @Test func anUnclearAnswerIsWaitedOutUntilItSettles() async {
        let service = ScriptedPayService(
            sends: [],
            statuses: [.undetermined(reason: "still processing", authorizationCode: nil), stored]
        )

        let settled = await TokenisationSettler.settle(
            initial: .undetermined(reason: "gateway timed out", authorizationCode: nil),
            externalID: "ref-1",
            service: service,
            sleep: noWait
        )

        #expect(settled.reasks == 2)
        #expect(settled.didSettle)
        #expect(await service.sends.isEmpty, "re-asking must never re-send the card")
        if case .tokenised(_, let accountCode, _, _) = settled.result {
            #expect(accountCode == "YBRU6A")
        } else {
            Issue.record("The second lookup settled it as stored")
        }
    }

    @Test func aRefusalFoundByWaitingIsATrueDecline() async {
        let service = ScriptedPayService(sends: [], statuses: [refused])

        let settled = await TokenisationSettler.settle(
            initial: .undetermined(reason: "no answer yet", authorizationCode: nil),
            externalID: "ref-1",
            service: service,
            sleep: noWait
        )

        #expect(settled.didSettle)
        if case .declined = settled.result {} else {
            Issue.record("A refusal found by waiting is still a refusal")
        }
    }

    /// The waits are bounded. An answer that never arrives is still unclear, and
    /// the manual refresh remains the last resort rather than an infinite loop.
    @Test func anAnswerThatNeverArrivesStaysUnclear() async {
        let service = ScriptedPayService(sends: [], statuses: [.undetermined(reason: "still nothing", authorizationCode: nil)])

        let settled = await TokenisationSettler.settle(
            initial: .undetermined(reason: "connection lost", authorizationCode: nil),
            externalID: "ref-1",
            service: service,
            waits: [1, 1, 1],
            sleep: noWait
        )

        #expect(settled.reasks == 3)
        #expect(!settled.didSettle)
        if case .undetermined(let reason, _) = settled.result {
            #expect(reason == "still nothing", "the newest wording describes it better")
        } else {
            Issue.record("It should still be unclear")
        }
    }

    /// A lookup that cannot be made says nothing about the send, so the original
    /// answer stands rather than being overwritten by a problem with the question.
    @Test func aLookupThatCouldNotBeMadeDoesNotOverwriteTheSend() async {
        let service = ScriptedPayService(
            sends: [],
            statuses: [.notAttempted(reason: "the payment service login is missing")]
        )

        let settled = await TokenisationSettler.settle(
            initial: .undetermined(reason: "gateway timed out", authorizationCode: nil),
            externalID: "ref-1",
            service: service,
            sleep: noWait
        )

        if case .undetermined(let reason, _) = settled.result {
            #expect(reason == "gateway timed out")
        } else {
            Issue.record("The send's own answer should stand")
        }
    }

    /// End to end through the runner: the card reads correctly on the first pass,
    /// which is the entire point.
    @Test @MainActor func aRunSettlesItsOwnUnclearAnswers() async {
        let service = ScriptedPayService(
            sends: [.undetermined(reason: "gateway timed out", authorizationCode: nil)],
            statuses: [stored]
        )
        let card = makeCard()
        var records: [TokenisationRecord] = []
        let runner = TokenisationRunner()
        runner.recordSink = { records.append($0) }
        runner.settleSleep = noWait

        let tally = await runner.run(
            cards: [card],
            service: service,
            customerCode: "ABC123",
            isPaused: { false },
            isStopped: { false }
        )

        #expect(await service.sends.count == 1, "the card is sent exactly once")
        #expect(tally.stored == 1)
        #expect(tally.undetermined == 0)
        #expect(card.status == .untested, "a tokenise run must not decide a card's result")
        #expect(card.isStoredWithPaymentService)
        #expect(records.first?.outcome == .tokenised)
    }
}

// MARK: - The second opinion

/// A card the bank will accept is not a dead card, whatever a report said. These
/// cover what the app does about that disagreement — and, just as importantly,
/// what it refuses to do on anything less than a real answer.
@MainActor
struct DoubleCheckRunnerTests {
    private func failedCard(_ number: String = "4200000000000000") -> TestCard {
        let card = makeCard(number)
        card.recordResult(success: false, vin: "VIN", duration: 1, error: "Financial institution found")
        return card
    }

    @Test func aBankThatAcceptsTheCardSendsItToVerify() async {
        let card = failedCard()
        #expect(card.status == .dead)

        let runner = DoubleCheckRunner()
        runner.settleSleep = noWait
        runner.recordSink = { _ in }
        let tally = await runner.run(cards: [card], service: ScriptedPayService(sends: [stored]))

        #expect(tally.revived == 1)
        #expect(tally.confirmed == 0)
        // Only a PPSR check decides a card: the fail stands until a payment
        // settles it. The card is flagged for the Verify list, not requeued.
        #expect(card.status == .dead)
        #expect(!card.needsRetest)
        #expect(card.needsPayWayVerify)
        #expect(card.retestMark == nil)
        #expect(card.failureCount == 1, "the fail itself stays in the history")
    }

    /// The other direction: a pass the bank declines is not trusted blindly —
    /// the card goes back in the queue for a second PPSR check.
    @Test func aBankThatDeclinesAContradictedPassPutsItBackInTheQueue() async {
        let card = makeCard("4200000000000000")
        card.recordResult(success: true, vin: "VIN", duration: 1, error: nil)
        #expect(card.status == .working)

        let runner = DoubleCheckRunner()
        runner.settleSleep = noWait
        runner.recordSink = { _ in }
        let tally = await runner.run(cards: [card], service: ScriptedPayService(sends: [refused]))

        #expect(tally.revived == 1)
        #expect(tally.confirmed == 0)
        #expect(card.status == .untested)
        #expect(card.needsRetest)
        #expect(!card.needsPayWayVerify)
    }

    /// And a pass the bank accepts too is confirmed, not touched.
    @Test func aBankThatAcceptsAWorkingCardConfirmsThePass() async {
        let card = makeCard("4200000000000000")
        card.recordResult(success: true, vin: "VIN", duration: 1, error: nil)

        let runner = DoubleCheckRunner()
        runner.settleSleep = noWait
        runner.recordSink = { _ in }
        let tally = await runner.run(cards: [card], service: ScriptedPayService(sends: [stored]))

        #expect(tally.confirmed == 1)
        #expect(tally.revived == 0)
        #expect(card.status == .working)
        #expect(!card.needsPayWayVerify)
        #expect(!card.needsRetest)
    }

    /// A declined PayWay payment on a working card that the bank accepts on
    /// the zero-dollar tokenise test goes to Needs PayWay Verify without
    /// losing its Working status.
    @Test func aDeclinedPayWayThatTokenisesGoesToVerifyEvenOnAWorkingCard() async {
        let card = makeCard("4200000000000000")
        card.recordResult(success: true, vin: "VIN", duration: 1, error: nil)
        #expect(card.status == .working)

        let runner = DoubleCheckRunner()
        runner.settleSleep = noWait
        runner.recordSink = { _ in }
        let tally = await runner.run(
            cards: [card],
            subjects: [card.id: .payWayDecline],
            service: ScriptedPayService(sends: [stored])
        )

        #expect(tally.revived == 1)
        #expect(tally.confirmed == 0)
        #expect(card.needsPayWayVerify)
        #expect(card.status == .working, "a PayWay result never removes a card from Working")
    }

    /// A declined PayWay payment that the bank also declines on the tokenise
    /// test is confirmed without changing the card's status or deleting it.
    @Test func aDeclinedPayWayThatTheBankRefusesTooNeverChangesStatusOrRemoves() async {
        let card = makeCard("4200000000000000")
        card.recordResult(success: true, vin: "VIN", duration: 1, error: nil)
        var confirmedDead: [String] = []

        let runner = DoubleCheckRunner()
        runner.settleSleep = noWait
        runner.recordSink = { _ in }
        runner.onConfirmedDead = { confirmedDead.append($0.id) }
        let tally = await runner.run(
            cards: [card],
            subjects: [card.id: .payWayDecline],
            service: ScriptedPayService(sends: [refused])
        )

        #expect(tally.confirmed == 1)
        #expect(tally.revived == 0)
        #expect(confirmedDead.isEmpty, "a PayWay decline confirmation never deletes a card")
        #expect(card.status == .working, "status is untouched")
        #expect(!card.needsRetest)
    }

    @Test func aBankThatRefusesItTooConfirmsTheFail() async {
        let card = failedCard()
        var confirmed: [String] = []

        let runner = DoubleCheckRunner()
        runner.settleSleep = noWait
        runner.recordSink = { _ in }
        runner.onConfirmedDead = { confirmed.append($0.id) }
        let tally = await runner.run(cards: [card], service: ScriptedPayService(sends: [refused]))

        #expect(tally.confirmed == 1)
        #expect(tally.revived == 0)
        #expect(confirmed == [card.id], "the caller is told to remove it")
        #expect(card.status == .dead)
        #expect(!card.needsRetest)
    }

    /// Nothing is moved on a maybe. This is the rule that keeps a flaky gateway
    /// from quietly emptying the dead pile back into the queue.
    @Test func anUnclearSecondOpinionMovesNothing() async {
        let card = failedCard()
        var confirmed: [String] = []

        let runner = DoubleCheckRunner()
        runner.settleSleep = noWait
        runner.recordSink = { _ in }
        runner.onConfirmedDead = { confirmed.append($0.id) }
        let tally = await runner.run(
            cards: [card],
            service: ScriptedPayService(sends: [.undetermined(reason: "no answer", authorizationCode: nil)])
        )

        #expect(tally.unclear == 1)
        #expect(tally.revived == 0)
        #expect(tally.confirmed == 0)
        #expect(confirmed.isEmpty)
        #expect(card.status == .dead)
        #expect(!card.needsRetest)
    }

    /// An unclear send that settles into an acceptance still rescues the card:
    /// the waiting and the second opinion have to work together, not separately.
    @Test func aSlowAnswerIsStillWaitedOutHere() async {
        let card = failedCard()
        let service = ScriptedPayService(
            sends: [.undetermined(reason: "gateway timed out", authorizationCode: nil)],
            statuses: [stored]
        )

        let runner = DoubleCheckRunner()
        runner.settleSleep = noWait
        runner.recordSink = { _ in }
        let tally = await runner.run(cards: [card], service: service)

        #expect(await service.sends.count == 1, "the card is sent exactly once")
        #expect(tally.revived == 1)
        #expect(card.needsPayWayVerify)
    }

    /// A missing login would otherwise put an identical complaint against every
    /// fail in the run, and touch cards it never actually asked about.
    @Test func aBlockedSetupTouchesNothingAndSaysSoOnce() async {
        let cards = [failedCard("4200000000000001"), failedCard("4200000000000002")]
        var logs: [String] = []

        let runner = DoubleCheckRunner()
        runner.settleSleep = noWait
        runner.recordSink = { _ in }
        runner.onLog = { message, _ in logs.append(message) }
        let service = ScriptedPayService(
            sends: [stored],
            preflight: .blocked(reason: "The payment service login is missing.")
        )
        let tally = await runner.run(cards: cards, service: service)

        #expect(tally.checked == 0)
        #expect(await service.sends.isEmpty)
        #expect(logs.count == 1, "said once, not once per card")
        #expect(cards.allSatisfy { $0.status == .dead })
    }

    @Test func everyCardIsCheckedEvenAfterOneComesBackUnclear() async {
        let cards = [
            failedCard("4200000000000001"),
            failedCard("4200000000000002"),
            failedCard("4200000000000003"),
        ]
        let service = ScriptedPayService(
            sends: [.undetermined(reason: "no answer", authorizationCode: nil), refused, stored],
            statuses: [.undetermined(reason: "still nothing", authorizationCode: nil)]
        )

        let runner = DoubleCheckRunner()
        runner.settleSleep = noWait
        runner.recordSink = { _ in }
        let tally = await runner.run(cards: cards, service: service)

        #expect(tally.checked == 3)
        #expect(tally.unclear == 1)
        #expect(tally.confirmed == 1)
        #expect(tally.revived == 1)
        #expect(cards[2].needsPayWayVerify)
    }

    /// The badge answers "why is this card waiting?", so it has to disappear the
    /// moment the card is actually re-tested — either way the report goes.
    @Test func aRealVerdictClearsTheMark() {
        let card = failedCard()
        card.markForRetestAfterDoubleCheck(RetestMark(accountCode: "YBRU6A"))
        #expect(card.needsRetest)

        card.recordResult(success: true, vin: "VIN", duration: 1, error: nil)
        #expect(!card.needsRetest)
        #expect(card.retestMark == nil)
        #expect(card.status == .working)
    }

    @Test func markingItFailedByHandAlsoClearsTheMark() {
        let card = failedCard()
        card.markForRetestAfterDoubleCheck(RetestMark(accountCode: "YBRU6A"))

        card.applyCorrection(success: false)
        #expect(card.retestMark == nil)
        #expect(card.status == .dead)
    }
}
