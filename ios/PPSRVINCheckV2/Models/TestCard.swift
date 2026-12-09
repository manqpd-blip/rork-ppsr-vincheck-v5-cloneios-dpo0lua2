import Foundation

nonisolated enum CardBrand: String, Sendable, Codable {
    case visa = "Visa"
    case mastercard = "Mastercard"
    case amex = "Amex"
    case jcb = "JCB"
    case discover = "Discover"
    case dinersClub = "Diners"
    case unionPay = "UnionPay"
    case unknown = "Card"

    var iconName: String {
        switch self {
        case .visa: "v.circle.fill"
        case .mastercard: "m.circle.fill"
        case .amex: "a.circle.fill"
        case .jcb: "j.circle.fill"
        case .discover: "d.square.fill"
        case .dinersClub: "d.circle.fill"
        case .unionPay: "u.circle.fill"
        case .unknown: "creditcard.fill"
        }
    }

    static func detect(_ number: String) -> CardBrand {
        CardNumberRules.detectBrand(number)
    }
}

/// A card's result. Only paid registers — PPSR and BoatFacts — may set these.
///
/// There used to be a `.tokenised` case here, and both the payment runner and
/// the tokenise runner wrote `.working` and `.dead` directly. That made a
/// bank's answer to a zero-dollar request rank equally with a paid register
/// report, and then kept the card out of every future import on the strength of
/// it. A payment and a tokenisation are now badges — see `CardOutcomeBadge` —
/// and this type answers exactly one question: what did a paid register say.
/// PayWay Verify settle is the one payment exception: a pass may restore Working.
nonisolated enum CardStatus: String, Sendable, Codable {
    case untested = "Untested"
    case testing = "Testing"
    case working = "Working"
    case dead = "Dead"
}

/// Disagreement between a card's latest conclusive PPSR result and its latest
/// conclusive BoatFacts result.
///
/// Unclear and nothing-sent attempts are ignored on both sides so a network
/// hiccup never looks like a register contradiction.
nonisolated enum RegisterConflict: String, Sendable, Equatable {
    case ppsrPassedBoatFactsDeclined
    case boatFactsPaidPPSRFailed

    var shortLabel: String {
        switch self {
        case .ppsrPassedBoatFactsDeclined:
            "Conflict · PPSR Pass / BoatFacts Fail"
        case .boatFactsPaidPPSRFailed:
            "Conflict · BoatFacts Paid / PPSR Fail"
        }
    }

    var passedRegister: RegisterTest {
        switch self {
        case .ppsrPassedBoatFactsDeclined: .ppsr
        case .boatFactsPaidPPSRFailed: .boatFacts
        }
    }

    var failedRegister: RegisterTest {
        switch self {
        case .ppsrPassedBoatFactsDeclined: .boatFacts
        case .boatFactsPaidPPSRFailed: .ppsr
        }
    }

    var detailSummary: String {
        switch self {
        case .ppsrPassedBoatFactsDeclined:
            "PPSR passed this card, while BoatFacts declined the $15 report."
        case .boatFactsPaidPPSRFailed:
            "BoatFacts charged $15 for a report, while PPSR failed this card."
        }
    }
}

@Observable
final class TestCard: Identifiable {
    private(set) var id: String
    let number: String
    let expiryMonth: String
    let expiryYear: String
    let cvv: String
    let brand: CardBrand
    private(set) var addedAt: Date
    /// What PPSR says about this card, and nothing else. Written only by the
    /// PPSR paths on this type and by `beginBusy`/`endBusy` for the spinner.
    var status: CardStatus
    var testResults: [CardTestResult]
    /// What the lookup knows about this card's range.
    ///
    /// A value type now. It used to be an observable reference the lookup actor
    /// reached back to mutate, which meant a mutable object shared across two
    /// isolation domains and a list rebuild every time an answer landed.
    var binData: BINDetails?

    /// Reference details imported alongside the card. Storage only — never
    /// submitted to the vehicle check, which uses the rotation email instead.
    var billing: BillingAddress?

    /// The newest tokenisation record for this card, when one exists.
    ///
    /// Kept on the card so the card page can show what it was stored as, with
    /// the number written out in full.
    var tokenisation: TokenisationRecord?

    /// The newest $Pay payment's headline, kept so a row can draw its badge
    /// without reading the payment log. Never affects `status`.
    var paymentBadge: CardPaymentBadge? {
        didSet { syncPaymentHistory() }
    }

    /// Every payment this card has completed through PayWay, newest first —
    /// not just the newest one the badge shows. A card that pays twice is
    /// twice proven, and the tally reads the whole history. Seeded from the
    /// badge for cards saved before this existed.
    var paymentHistory: [CardPaymentBadge] = []

    /// Every attempt this card has made at BoatFacts, newest first — the
    /// second register, held to the same standard as the payment history
    /// above. A $15 receipt counts as a pass, a decline as a fail.
    var boatFactsHistory: [CardPaymentBadge] = []

    /// Keeps `paymentHistory` in step with `paymentBadge`, whichever of the
    /// two is written — `applyPayment`, a migration, or a decode restoring an
    /// old library that only ever saved the one badge.
    private func syncPaymentHistory() {
        paymentHistory = PaymentHistoryPolicy.syncedHistory(
            badge: paymentBadge,
            existing: paymentHistory
        )
    }

    /// What the card was before a payment or tokenisation borrowed its spinner.
    ///
    /// Written down rather than held only in a closure, because a closure dies
    /// with the process. A card left `.testing` by a run that was killed is
    /// swept back to `.untested` on the next launch — correct for a PPSR check,
    /// and quietly destructive for a payment, which is not allowed to change a
    /// result and was never asking for one. This is how launch recovery knows
    /// the difference.
    var busyRestoreStatus: CardStatus?

    /// Set when a tokenise double-check contradicted a PPSR fail.
    ///
    /// The card is untested again and waiting its turn like any other; this is
    /// only the reason it is there. Cleared the moment a real verdict lands, so
    /// the badge can never outlive the doubt that put it up.
    var retestMark: RetestMark?

    /// Set once a fail has survived its own second opinion.
    ///
    /// What stops the argument. While this is set the card is never offered to
    /// the bank again, so a card the bank always accepts cannot loop between
    /// the queue and the fail list buying a report every time round.
    var failSettlement: FailSettlement?

    /// True while the card is waiting on a PayWay payment to settle a question.
    ///
    /// Set when a PPSR fail was contradicted by the tokenise test — the bank
    /// accepted the card a report called dead — and cleared when that payment
    /// lands. Membership of the Needs PayWay Verify list is this flag alone;
    /// `status` stays exactly as the PPSR report left it, because only a PPSR
    /// check decides a card. The one exception is written on
    /// `settleVerification(passed:)`, where the payment is itself the verdict
    /// the user asked for.
    var needsPayWayVerify: Bool = false

    /// True when this card is back in the queue because the bank disagreed.
    var needsRetest: Bool { retestMark != nil && status == .untested }

    /// True when this fail is sealed certain-dead (3/4 systems) or already settled.
    var isFailConfirmed: Bool {
        status == .dead && (failSettlement != nil || isCertainDead)
    }

    /// True when a second opinion may still be asked for.
    ///
    /// A fail that has already been through the loop is excluded here rather
    /// than at the call site, so every path that collects fails — the run, the
    /// immediate timing, the Settings button — obeys the same rule.
    var isEligibleForSecondOpinion: Bool {
        status == .dead && failSettlement == nil
    }

    /// True when a tokenise confirmation may be asked for this card's verdict,
    /// whichever way the verdict went. A fail that has already been argued out
    /// is never re-asked, and a pass carrying a contradiction mark is waiting
    /// on its re-test instead.
    var isEligibleForConfirmation: Bool {
        switch status {
        case .dead: failSettlement == nil
        case .working: retestMark == nil
        case .untested, .testing: false
        }
    }

    /// What PPSR said last, for the confirmation wording.
    var lastFailureReason: String {
        testResults.first { !$0.success && !$0.requeued }?.errorMessage ?? ""
    }

    // MARK: - Secondary badges

    /// The stored-card badge, when this card has ever been through a tokenise.
    var storedBadge: CardOutcomeBadge? {
        guard let tokenisation else { return nil }
        let tone: CardBadgeTone
        let label: String
        switch tokenisation.outcome {
        case .tokenised:
            tone = .stored
            label = "Stored"
        case .declined:
            tone = .declined
            label = "Declined"
        case .undetermined:
            tone = .unclear
            label = "Unclear"
        case .failed:
            tone = .idle
            label = "Nothing Sent"
        }
        return CardOutcomeBadge(
            source: .stored,
            label: label,
            tone: tone,
            detail: tokenisation.accountCode ?? "",
            at: tokenisation.checkedAt ?? tokenisation.timestamp
        )
    }

    /// Every secondary badge this card carries, newest first.
    ///
    /// Deliberately not folded into `status`: these are what happened alongside
    /// the result, and each one says so on its own face.
    var outcomeBadges: [CardOutcomeBadge] {
        [paymentBadge?.badge, storedBadge]
            .compactMap { $0 }
            .sorted { $0.at > $1.at }
    }

    /// True when the payment service is holding this card.
    var isStoredWithPaymentService: Bool {
        tokenisation?.outcome == .tokenised
    }

    /// Record of what the importer had to fix or flag on this card.
    var importInfo: CardImportInfo?

    var binPrefix: String {
        String(number.prefix(6))
    }

    /// The number as a person reads it: in groups of four.
    ///
    /// For display only, and named so that anything writing to a form, a clipboard
    /// or a file has to reach for `number` instead and be seen to do it. Sixteen
    /// unbroken digits is the shape that gets mistyped, and a card is copied off
    /// this screen and typed into somebody else's checkout by hand.
    var displayNumber: String {
        CardDigits.grouped(number)
    }

    /// The export line. Digits only — the grouping above never travels.
    var pipeFormat: String {
        "\(number)|\(expiryMonth)|\(expiryYear)|\(cvv)"
    }

    func overrideId(_ newId: String) {
        id = newId
    }

    func overrideAddedAt(_ date: Date) {
        addedAt = date
    }

    var formattedExpiry: String {
        "\(expiryMonth)/\(expiryYear)"
    }

    /// True when the importer recomputed a check digit Excel had zeroed.
    var wasCheckDigitRepaired: Bool {
        importInfo?.repairedCheckDigit ?? false
    }

    /// True when the number does not satisfy its own checksum.
    var failsChecksum: Bool {
        importInfo?.failsChecksum ?? false
    }

    /// True when this card carries any imported reference details.
    var hasBillingDetails: Bool {
        guard let billing else { return false }
        return !billing.isEmpty
    }

    /// The expiry month as a number, or `nil` when it is not a month.
    var expiryMonthValue: Int? { CardExpiry.month(from: expiryMonth) }

    /// The expiry year as a four-digit year, or `nil` when it cannot be read.
    var expiryFullYear: Int? { CardExpiry.fullYear(from: expiryYear) }

    /// True when both halves of the expiry can be read as a date.
    var hasReadableExpiry: Bool { expiryExpiresAt != nil }

    /// The expiry as a date at the final moment the card is valid.
    ///
    /// One shared rule — see `CardExpiry`, which is also what the import readers
    /// and the screen reader use.
    var expiryExpiresAt: Date? {
        CardExpiry.expiresAt(month: expiryMonth, year: expiryYear)
    }

    /// True when the card's expiry has already passed.
    ///
    /// An expiry that cannot be read is not expired — it is unknown, and
    /// `isWaitingInQueue` keeps the app from spending on it either way.
    ///
    /// A card expiring this month is *not* expired. This used to compare the
    /// end-of-month boundary against the current instant, which is the same
    /// answer for most of the month and the wrong one on the days it matters.
    /// The shared rule judges month against month instead.
    var isExpired: Bool {
        CardExpiry.hasPassed(month: expiryMonth, year: expiryYear, on: Date())
    }

    /// True when this card lapses at the end of the current month.
    ///
    /// Still queueable and still testable — this only exists so a screen can
    /// say "use it now" rather than implying it is already dead.
    var expiresThisMonth: Bool {
        CardExpiry.expiresThisMonth(month: expiryMonth, year: expiryYear, on: Date())
    }

    /// Every attempt made against this card, including ones that were requeued.
    var totalTests: Int { testResults.count }

    var successCount: Int { testResults.filter { $0.success }.count }

    /// The tally with every PayWay and BoatFacts result folded in: a paid
    /// payment or report counts as a pass, a declined one as a fail, and every
    /// attempt in the card's history counts — not just the newest. Unclear and
    /// nothing-sent endings count nothing, because they say nothing.
    ///
    /// This is the figure the rows draw. PayWay never decides a card; BoatFacts
    /// does, through `applyBoatFacts`, exactly as PPSR does.
    var combinedSuccessCount: Int {
        successCount + payWaySuccessCount + boatFactsSuccessCount
    }

    /// The denominator of the combined tally. See `combinedSuccessCount`.
    var combinedConclusiveCount: Int {
        conclusiveCount + payWayConclusiveCount + boatFactsConclusiveCount
    }

    /// PayWay passes: every payment in the card's history where money moved.
    var payWaySuccessCount: Int {
        paymentHistory.filter(\.isPaid).count
    }

    /// PayWay answers: paid and declined endings both settle a question.
    var payWayConclusiveCount: Int {
        paymentHistory.filter { $0.outcome == .paid || $0.outcome == .declined }.count
    }

    /// Everything this card has ever paid, added up across payments.
    var payWayPaidDollarsTotal: Int {
        paymentHistory.reduce(0) { $0 + $1.paidDollars }
    }

    /// BoatFacts passes: every non-proving $15 report in the card's history
    /// where money moved.
    var boatFactsSuccessCount: Int {
        boatFactsHistory.filter { !$0.isProving && $0.isPaid }.count
    }

    /// BoatFacts answers: a receipt and a decline both settle a question.
    var boatFactsConclusiveCount: Int {
        boatFactsHistory.filter { !$0.isProving && ($0.outcome == .paid || $0.outcome == .declined) }.count
    }

    /// Everything this card has ever paid BoatFacts, added up across reports.
    var boatFactsPaidDollarsTotal: Int {
        boatFactsHistory.filter { !$0.isProving }.reduce(0) { $0 + $1.paidDollars }
    }

    /// True when BoatFacts has declined this card at least once — one vote
    /// toward `DeathCertaintyPolicy` certain-dead.
    var hasBoatFactsDecline: Bool {
        boatFactsHistory.contains { !$0.isProving && $0.outcome == .declined }
    }

    /// True when PPSR has returned at least one conclusive fail — requeues
    /// excluded, because they say nothing about the card.
    var hasConclusivePPSRFail: Bool {
        testResults.contains { !$0.success && !$0.requeued }
    }

    /// True when PayWay has declined at least one non-proving charge.
    var hasPayWayDecline: Bool {
        paymentHistory.contains { !$0.isProving && $0.outcome == .declined }
            || (paymentBadge.map { !$0.isProving && $0.outcome == .declined } ?? false)
    }

    /// True when Tokenise has declined this card (latest stored outcome).
    var hasTokeniseDecline: Bool {
        tokenisation?.outcome == .declined
    }

    /// True when ≥3 of PPSR / PayWay / BoatFacts / Tokenise have failed the card.
    var isCertainDead: Bool { DeathCertaintyPolicy.isCertainDead(self) }

    /// Which property register's failure placed this card into Needs PayWay
    /// Verify, or `nil` when Verify came from a PayWay decline on a card
    /// neither register is currently failing.
    var verifyFailedRegister: RegisterTest? {
        let ppsrFailed = lastTestSuccess == false
        let boatFactsFailed = lastBoatFactsSuccess == false
        switch (ppsrFailed, boatFactsFailed) {
        case (true, false):
            return .ppsr
        case (false, true):
            return .boatFacts
        case (true, true):
            let ppsrAt = testResults.first { !$0.success && !$0.requeued }?.timestamp ?? .distantPast
            let boatAt = boatFactsHistory.first { !$0.isProving && $0.outcome == .declined }?.at ?? .distantPast
            return boatAt > ppsrAt ? .boatFacts : .ppsr
        case (false, false):
            if hasConclusivePPSRFail && !hasBoatFactsDecline { return .ppsr }
            if hasBoatFactsDecline && !hasConclusivePPSRFail { return .boatFacts }
            return nil
        }
    }

    /// True when every conclusive answer the card has — PPSR, BoatFacts and
    /// PayWay together — is a pass.
    var hasPerfectCombinedRecord: Bool {
        combinedConclusiveCount > 0 && combinedSuccessCount == combinedConclusiveCount
    }

    /// The optimal card is one proven on both systems: at least one report
    /// register answered in its favour — PPSR or BoatFacts, they are
    /// interchangeable — and at least one PayWay payment that landed. One
    /// without the other is half a card.
    var isProvenOnBothSystems: Bool {
        (successCount > 0 || boatFactsSuccessCount > 0) && payWaySuccessCount > 0
    }

    /// The scoreboard line under a row, split by system, so a card proven on
    /// both reads differently from one proven on only one: "3/3 checks · 2/2
    /// PayWay · 1/1 BoatFacts". Empty while the card has no conclusive answer
    /// on any system.
    var combinedTallyText: String {
        var parts: [String] = []
        if conclusiveCount > 0 {
            parts.append("\(successCount)/\(conclusiveCount) checks")
        }
        if payWayConclusiveCount > 0 {
            parts.append("\(payWaySuccessCount)/\(payWayConclusiveCount) PayWay")
        }
        if boatFactsConclusiveCount > 0 {
            parts.append("\(boatFactsSuccessCount)/\(boatFactsConclusiveCount) BoatFacts")
        }
        return parts.joined(separator: " · ")
    }

    /// Attempts that definitively failed. Requeues are excluded — they say nothing
    /// about the card, only that the run did not get an answer.
    var failureCount: Int { testResults.filter { !$0.success && !$0.requeued }.count }

    /// Attempts that ended without a verdict and sent the card back to the queue.
    var requeueCount: Int { testResults.filter(\.requeued).count }

    /// Attempts that did not go out on the route that was picked.
    ///
    /// Surfaced on the card page so a verdict reached over a fallback can be
    /// re-run deliberately rather than discovered by accident later.
    var fallbackCount: Int { testResults.filter(\.tookFallback).count }

    /// Attempts that actually settled something.
    var conclusiveCount: Int { testResults.filter(\.isConclusive).count }

    var successRate: Double {
        guard conclusiveCount > 0 else { return 0 }
        return Double(successCount) / Double(conclusiveCount)
    }

    /// A card the app keeps paying to retry without ever getting an answer.
    ///
    /// Attempts cut off by Stop Now are left out: the run was interrupted, the
    /// card was not at fault, and three stops in a row must not read as a card
    /// that never answers.
    var isStuckInRequeueLoop: Bool {
        let unanswered = testResults.filter { $0.requeued && $0.outcome != CheckOutcome.cancelled.rawValue }.count
        return unanswered >= 3 && conclusiveCount == 0
    }

    var lastTestedAt: Date? {
        testResults.first?.timestamp
    }

    /// The last attempt that reached a verdict, ignoring requeues.
    ///
    /// Reading `testResults.first` would report a requeued attempt as a failure and
    /// paint an untested card red.
    var lastTestSuccess: Bool? {
        testResults.first(where: \.isConclusive)?.success
    }

    /// The latest conclusive BoatFacts verdict (`true` when paid, `false` when
    /// declined), ignoring proving checks and `.failed`/`.undetermined` attempts.
    var lastBoatFactsSuccess: Bool? {
        guard let latest = boatFactsHistory.first(where: { !$0.isProving && ($0.outcome == .paid || $0.outcome == .declined) }) else {
            return nil
        }
        return latest.outcome == .paid
    }

    /// Non-nil whenever the card's latest conclusive PPSR check and latest
    /// conclusive BoatFacts attempt produced opposite verdicts.
    var registerConflict: RegisterConflict? {
        guard let ppsr = lastTestSuccess, let boat = lastBoatFactsSuccess, ppsr != boat else {
            return nil
        }
        return ppsr ? .ppsrPassedBoatFactsDeclined : .boatFactsPaidPPSRFailed
    }

    /// When this card last actually settled something across PPSR or BoatFacts.
    ///
    /// Distinct from `lastTestedAt`, which moves every time a card is requeued. A
    /// list of recent *results* ordered by `lastTestedAt` would be led by cards
    /// that have produced no result at all.
    var lastConclusiveAt: Date? {
        let ppsrAt = testResults.first(where: \.isConclusive)?.timestamp
        let boatAt = boatFactsHistory.first(where: { !$0.isProving && ($0.outcome == .paid || $0.outcome == .declined) })?.at
        switch (ppsrAt, boatAt) {
        case let (p?, b?):
            return max(p, b)
        case let (p?, nil):
            return p
        case let (nil, b?):
            return b
        case (nil, nil):
            return nil
        }
    }

    /// The verdict (`true` for alive, `false` for dead) of whichever register
    /// check settled this card most recently across PPSR and BoatFacts.
    var lastConclusiveVerdict: Bool? {
        let ppsr = testResults.first(where: \.isConclusive)
        let boat = boatFactsHistory.first(where: { !$0.isProving && ($0.outcome == .paid || $0.outcome == .declined) })
        switch (ppsr, boat) {
        case let (p?, b?):
            return b.at > p.timestamp ? (b.outcome == .paid) : p.success
        case let (p?, nil):
            return p.success
        case let (nil, b?):
            return b.outcome == .paid
        case (nil, nil):
            return nil
        }
    }

    var countryDisplay: String {
        binData?.country ?? ""
    }

    var issuerDisplay: String {
        binData?.issuer ?? ""
    }

    var cardTypeDisplay: String {
        binData?.type ?? ""
    }

    /// Card tier, e.g. classic, gold, platinum, world, business.
    var cardTierDisplay: String {
        binData?.category ?? ""
    }

    init(
        number: String,
        expiryMonth: String,
        expiryYear: String,
        cvv: String,
        billing: BillingAddress? = nil,
        importInfo: CardImportInfo? = nil
    ) {
        self.id = UUID().uuidString
        self.number = number
        self.expiryMonth = Self.sanitizeTwoDigit(expiryMonth)
        self.expiryYear = Self.sanitizeTwoDigit(expiryYear)
        self.cvv = cvv
        self.brand = CardBrand.detect(number)
        self.addedAt = Date()
        self.status = .untested
        self.testResults = []
        self.billing = billing
        self.importInfo = importInfo
    }

    func recordResult(
        success: Bool,
        vin: String,
        duration: TimeInterval,
        error: String? = nil,
        route: RouteStamp? = nil,
        timeline: AttemptTimeline? = nil,
        outcome: String? = nil
    ) {
        let result = CardTestResult(
            success: success,
            vin: vin,
            duration: duration,
            errorMessage: error,
            route: route,
            timeline: timeline,
            outcome: outcome
        )
        testResults.insert(result, at: 0)

        if success {
            status = .working
        } else {
            status = .dead
        }
        // A fail that lands while a rescue mark is up is the second report the
        // mark was waiting for, and it agreed with the first. That settles it:
        // the card is never offered for a third opinion.
        if !success, let mark = retestMark {
            failSettlement = FailSettlement(
                reason: error ?? "",
                contradicted: mark.accountCode.isEmpty
                    ? "the payment service accepted it"
                    : "the payment service stored it as \(mark.accountCode)"
            )
        } else if success {
            // A pass is the rescue vindicated. Nothing is settled against this
            // card, so any earlier settlement or pending verify must not survive.
            failSettlement = nil
            needsPayWayVerify = false
        }
        // A real verdict answers the question the mark was asking, whichever way
        // it goes. Leaving it up would badge a card that has just been re-tested.
        retestMark = nil
        if success {
            rememberForever(.passed, source: .ppsr, note: error ?? "")
        } else {
            // Provisional register fails stay in the library for more opinions.
            // Permanent import exclusion waits for DeathCertaintyPolicy (3/4).
            sealAsCertainDeadIfReady(note: error ?? "")
        }
    }

    // MARK: - Busy, without deciding anything

    /// Marks the card busy for a non-PPSR job and hands back how to undo it.
    ///
    /// The only way a payment or a tokenisation may touch `status`. They need
    /// the spinner, and they must not be able to leave a verdict behind: the
    /// returned closure puts the card back exactly as it was found, whatever
    /// the job discovered.
    ///
    /// A card already mid-PPSR is left alone — taking its `.testing` away would
    /// hide a live check from every list that draws one.
    func beginBusy() -> () -> Void {
        let previous = status
        guard previous != .testing else { return {} }
        // Noted before the spinner goes on, so a kill between here and the end
        // of the job leaves the way back on disk rather than only in memory.
        busyRestoreStatus = previous
        status = .testing
        return { [weak self] in
            guard let self else { return }
            self.busyRestoreStatus = nil
            guard self.status == .testing else { return }
            self.status = previous
        }
    }

    /// Puts a card that was left mid-payment back as it was found.
    ///
    /// Returns false when this card was not borrowed by a payment at all, in
    /// which case it was a real interrupted check and belongs to the queue.
    @discardableResult
    func restoreAfterInterruptedBusyWork() -> Bool {
        guard let previous = busyRestoreStatus else { return false }
        busyRestoreStatus = nil
        status = previous == .testing ? .untested : previous
        return true
    }

    /// Sends a failed card back to the queue because the bank accepted it.
    ///
    /// The fail itself is left in the history untouched — it happened, it was
    /// paid for, and hiding it would make the contradiction impossible to see.
    /// What changes is only what happens next: the card is waiting again.
    func markForRetestAfterDoubleCheck(_ mark: RetestMark) {
        retestMark = mark
        status = .untested
    }

    /// Puts a PPSR fail the bank contradicted into Needs PayWay Verify.
    ///
    /// The report called the card dead and the bank disagreed, so the question
    /// is settled the expensive way: with a real payment. Nothing about the
    /// card's result changes here — the flag only moves the card to the list
    /// that is waiting on that payment.
    func markNeedsPayWayVerify() {
        needsPayWayVerify = true
        retestMark = nil
    }

    /// Settles the verify question with the payment's answer.
    ///
    /// A pass returns the card to Working — this is the one place a payment is
    /// allowed to write a verdict, because settling the verify question is the
    /// whole job the user asked the payment to do. A fail leaves the card
    /// exactly as the register left it. Either answer clears Verify membership
    /// (`VerifyPolicy.failClearsMembership`); the payment badge (via
    /// `applyPayment`) tells the money story.
    func settleVerification(passed: Bool) {
        guard needsPayWayVerify else { return }
        let registerSource: CardLedgerSource = verifyFailedRegister == .boatFacts ? .boatFacts : .ppsr
        // Product rule: both pass and fail clear Verify membership when
        // `VerifyPolicy.failClearsMembership` is true (the locked default).
        if passed || VerifyPolicy.failClearsMembership {
            needsPayWayVerify = false
        }
        retestMark = nil
        if passed {
            status = .working
            failSettlement = nil
            rememberForever(.passed, source: registerSource, note: "Settled Working via PayWay verification")
        } else {
            // Declined Verify is itself a PayWay fail vote toward certain-dead.
            sealAsCertainDeadIfReady(note: "PayWay Verify declined")
        }
    }

    /// Records a payment against this card.
    ///
    /// A paid charge is bank acceptance — it moves the card to Working /
    /// Passed the same way a PPSR pass or BoatFacts paid report does.
    /// Declines / unclear / nothing-sent stay badge-only. Verify settle still
    /// goes through `settleVerification` when `needsPayWayVerify` is set.
    func applyPayment(_ record: WayPaymentRecord) {
        let badge = CardPaymentBadge(
            outcome: record.outcome,
            amount: record.amount,
            reference: record.reference,
            at: record.finishedAt,
            isProving: record.isProvingPayment
        )
        paymentHistory.insert(badge, at: 0)
        paymentBadge = badge
        if record.outcome == .declined, !record.isProvingPayment {
            sealAsCertainDeadIfReady(note: "PayWay declined \(record.amount)")
            return
        }
        guard record.outcome == .paid, !record.isProvingPayment else { return }
        // Verify membership is settled by `settleVerification` so BIN marks
        // and copy stay on that path; ordinary paid charges promote here.
        if needsPayWayVerify { return }
        status = .working
        retestMark = nil
        failSettlement = nil
        rememberForever(
            .passed,
            source: .tokenisation,
            note: "PayWay paid \(record.amount)"
        )
    }

    /// Records a BoatFacts attempt against this card — and, unlike a PayWay
    /// payment, lets the verdict decide.
    ///
    /// BoatFacts is the second register, PPSR's equal: a paid $15 report is a
    /// receipt, so the card works; a decline is the bank refusing the charge,
    /// so the card is dead — subject to the same tokenise second opinion any
    /// PPSR fail gets, which the runner's caller arranges. Unclear and
    /// nothing-sent endings say nothing and touch nothing.
    ///
    /// Safe to call while the card holds a spinner: `endBusy()` only restores
    /// a status it still finds as `.testing`, so the verdict written here
    /// survives the restore.
    func applyBoatFacts(_ record: BoatFactsRecord) {
        let outcome: WayPaymentOutcome
        switch record.outcome {
        case .paid: outcome = .paid
        case .declined: outcome = .declined
        case .undetermined: outcome = .undetermined
        case .failed: outcome = .failed
        }
        let badge = CardPaymentBadge(
            outcome: outcome,
            amount: String(format: "%.2f", record.amount),
            reference: record.reference,
            at: record.startedAt,
            isProving: record.isProvingRun
        )
        boatFactsHistory.insert(badge, at: 0)
        // A deliberate proving check exists to verify the live BoatFacts flow
        // end to end without altering the card's status or verification queue.
        guard !record.isProvingRun else { return }
        switch record.outcome {
        case .paid:
            // A receipt is the bank accepting the card — the same evidence a
            // PPSR pass is, so it carries the same authority. It also settles
            // any doubt the card was carrying: a card the bank just charged
            // is not waiting on anything.
            status = .working
            retestMark = nil
            needsPayWayVerify = false
            failSettlement = nil
            rememberForever(.passed, source: .boatFacts, note: record.detail ?? "")
        case .declined:
            // While PayWay Verify is outstanding, a BoatFacts decline must not
            // write Dead — Verify is still the deciding answer (StatusPolicy).
            if StatusPolicy.boatFactsDeclineShouldWriteDead(needsPayWayVerify: needsPayWayVerify) {
                status = .dead
                if let mark = retestMark {
                    failSettlement = FailSettlement(
                        reason: record.detail ?? "",
                        contradicted: mark.accountCode.isEmpty
                            ? "the payment service accepted it"
                            : "the payment service stored it as \(mark.accountCode)"
                    )
                }
                retestMark = nil
                // Permanent ledger exclusion waits for DeathCertaintyPolicy (3/4).
                sealAsCertainDeadIfReady(note: record.detail ?? "")
            } else {
                rememberForever(.unclear, source: .boatFacts, note: record.detail ?? "")
            }
        case .undetermined, .failed:
            rememberForever(.unclear, source: .boatFacts, note: record.detail ?? "")
        }
    }

    /// Records an attempt that ended without a verdict and returns the card to the queue.
    ///
    /// These attempts used to vanish entirely: a card that had consumed six paid
    /// searches was indistinguishable from one that had never been tried, so there
    /// was no way to notice the app was burning money on a card it could never
    /// resolve.
    func recordRequeuedAttempt(
        vin: String,
        duration: TimeInterval,
        reason: String,
        route: RouteStamp? = nil,
        timeline: AttemptTimeline? = nil,
        outcome: String? = nil
    ) {
        let result = CardTestResult(
            success: false,
            vin: vin,
            duration: duration,
            errorMessage: reason,
            requeued: true,
            route: route,
            timeline: timeline,
            outcome: outcome
        )
        testResults.insert(result, at: 0)
        status = .untested
        // Recorded as unclear rather than as a fail: a requeue says the app got
        // no answer, which is not evidence against the card and must never be
        // what keeps it out of a future import.
        rememberForever(.unclear, source: .ppsr, note: reason)
    }

    func applyCorrection(success: Bool) {
        if success {
            status = .working
        } else {
            status = .dead
        }
        retestMark = nil
        // A hand correction is the user overruling the loop, so the loop's own
        // conclusion goes with it.
        if success {
            failSettlement = nil
            needsPayWayVerify = false
        }
        rememberForever(
            success ? .passed : .failed,
            source: .ppsr,
            note: success ? "You marked it passed" : "You marked it failed"
        )
        // Correct the newest attempt, promoting a requeue into a real verdict.
        // The attempt's timeline and classification come with it — a corrected
        // verdict that lost its evidence would vanish from the diagnostics export
        // and the run health counts.
        if let latest = testResults.first {
            let corrected = CardTestResult(
                success: success,
                vin: latest.vin,
                duration: latest.duration,
                errorMessage: success ? nil : "Manually marked as fail",
                route: latest.route,
                timeline: latest.timeline,
                outcome: latest.outcome,
                timestamp: latest.timestamp
            )
            testResults[0] = corrected
        }
    }

    /// Records a tokenisation outcome on the card.
    ///
    /// A successful store is bank acceptance. Standalone Tokenise runs promote
    /// to Working / Passed. Double-check revive paths pass `promotesWorking:
    /// false` so a contradicted register fail stays Dead and moves to Needs
    /// PayWay Verify instead of leaping into Working. A decline is a vote toward
    /// certain-dead (3/4 systems).
    func applyTokenisation(_ record: TokenisationRecord, promotesWorking: Bool = true) {
        tokenisation = record
        if record.outcome == .declined {
            sealAsCertainDeadIfReady(note: record.errorMessage ?? "Tokenise declined")
            return
        }
        guard record.outcome == .tokenised, promotesWorking else { return }
        status = .working
        retestMark = nil
        needsPayWayVerify = false
        failSettlement = nil
        rememberForever(
            .passed,
            source: .tokenisation,
            note: record.accountCode.map { "Stored as \($0)" } ?? "Tokenised"
        )
    }

    /// Seals the card as certain-dead once ≥3 of 4 systems have failed it.
    ///
    /// Writes `FailSettlement`, permanent ledger exclusion, and is the only
    /// path a provisional register fail becomes never-see-again.
    @discardableResult
    func sealAsCertainDeadIfReady(note: String = "") -> Bool {
        let snap = DeathCertaintyPolicy.snapshot(for: self)
        guard snap.isCertainDead else { return false }
        if status != .dead { status = .dead }
        needsPayWayVerify = false
        retestMark = nil
        if failSettlement == nil {
            failSettlement = FailSettlement(
                reason: note.isEmpty ? snap.summary : note,
                contradicted: snap.summary
            )
        }
        rememberForever(.failed, source: snap.primaryFailSource, note: snap.summary)
        return true
    }

    /// Alternative register for Needs PayWay Verify — never the one that failed.
    var alternativeVerifyRegister: RegisterTest {
        switch verifyFailedRegister {
        case .ppsr: .boatFacts
        case .boatFacts, nil: .ppsr
        }
    }

    /// False when the alternative register is BIN-blocked (would only log).
    var canOfferAlternativeVerify: Bool {
        !BINCompatibilityStore.shared.isIncompatible(bin: binPrefix, with: alternativeVerifyRegister)
    }

    /// Writes a paid-register verdict into the ledger that outlives this card.
    func recordLedgerVerdict(_ verdict: CardLedgerVerdict, source: CardLedgerSource, note: String) {
        rememberForever(verdict, source: source, note: note)
    }

    private func rememberForever(_ verdict: CardLedgerVerdict, source: CardLedgerSource, note: String) {
        CardLedger.shared.record(
            number: number,
            brand: brand.rawValue,
            formattedExpiry: formattedExpiry,
            verdict: verdict,
            source: source,
            note: String(note.prefix(160))
        )
    }

    /// Fetches this card's range details, reusing anything already known.
    ///
    /// - Parameter forceRefresh: Ignores the cache and any remembered failure, for
    ///   the Refresh button on the card page.
    func loadBINData(forceRefresh: Bool = false) async {
        let details = await BINLookupService.shared.lookup(bin: binPrefix, forceRefresh: forceRefresh)
        // A failed lookup must not replace details already on screen with blanks.
        guard details.isLoaded || binData == nil else { return }
        binData = details
    }

    /// Adopts already-cached range details without touching the network.
    ///
    /// This is what list rows use. Every visible row used to start its own lookup,
    /// and each answer mutated a card and rebuilt the list — which is exactly what
    /// closed an open card page in the middle of an edit.
    @discardableResult
    func adoptCachedBINData() async -> Bool {
        guard binData == nil else { return false }
        guard let cached = await BINLookupService.shared.cached(bin: binPrefix), cached.isLoaded else {
            return false
        }
        binData = cached
        return true
    }

    static func sanitizeTwoDigit(_ value: String) -> String {
        CardLineParser.twoDigit(value)
    }

    static func smartParse(_ input: String) -> [TestCard] {
        let lines = input.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var cards: [TestCard] = []
        for line in lines {
            if let card = parseLine(line) {
                cards.append(card)
            }
        }
        return cards
    }

    /// One card from one line, or `nil` when the line cannot be read.
    ///
    /// The reading itself lives in `CardLineParser`, which reports *why* a line
    /// failed as well as whether it did. Keeping one reader means the paste screen's
    /// report and the cards that actually get saved can never disagree.
    static func parseLine(_ line: String) -> TestCard? {
        guard let parsed = CardLineParser.card(in: line) else { return nil }
        return TestCard(
            number: parsed.number,
            expiryMonth: parsed.month,
            expiryYear: parsed.year,
            cvv: parsed.cvv
        )
    }

    static func fromPipeFormat(_ input: String) -> TestCard? {
        return parseLine(input)
    }

    // MARK: - The one-press queue

    /// True when the one-press chain may pick this card up on its own.
    ///
    /// Narrower than "untested", and each exclusion is there for a reason:
    ///
    /// - An expired card is a paid search with a known answer.
    /// - A card whose expiry cannot be read is a search the form will reject.
    ///   Spending on it is guaranteed waste, and it costs the same as one that
    ///   would have worked.
    /// - A card stuck in a requeue loop has already consumed three or more searches
    ///   without ever producing a verdict. The Continue button presses the same
    ///   button repeatedly by design, so without this it would sit on one
    ///   unanswerable card and spend money on it indefinitely.
    ///
    /// Deliberately not the same rule as the app's own Untested tab, which is a
    /// truthful list of what the user has. This is a rule about what the app is
    /// allowed to spend money on unattended.
    var isWaitingInQueue: Bool {
        status == .untested && hasReadableExpiry && !isExpired && !isStuckInRequeueLoop
    }

    /// The card the one-press chain should run next, or `nil` when there is none.
    ///
    /// Ordered by how little has been tried rather than by age alone. A card that has
    /// never been attempted always goes first, oldest of those leading, so an early
    /// import is never left permanently at the back. A card the rescue requeued
    /// therefore falls in behind everything untried — the same behaviour the batch run
    /// gives it, where a stalled card goes to the end of the queue instead of being
    /// handed straight back to the engine that just failed to get an answer out of it.
    ///
    /// One rule in one place: `AutomationViewModel` publishes its count from the same
    /// filter, so the Lock Screen control cannot say "7 waiting" and then find none.
    static func nextInQueue(from cards: [TestCard]) -> TestCard? {
        cards.filter(\.isWaitingInQueue).min { lhs, rhs in
            if lhs.totalTests != rhs.totalTests { return lhs.totalTests < rhs.totalTests }
            let left = lhs.lastTestedAt ?? .distantPast
            let right = rhs.lastTestedAt ?? .distantPast
            if left != right { return left < right }
            return lhs.addedAt < rhs.addedAt
        }
    }

    /// This card flattened into the page the notch can draw.
    ///
    /// Everything the card looks need and nothing else: strings ready to put on a
    /// line, since the process drawing the pill has no access to this type and no
    /// business interpreting a model. Upper-cased where a checkout would expect it,
    /// because at four points mixed case is the first thing to go.
    ///
    /// `isWorking` is carried across rather than left for the notch to infer from
    /// position in the book. Two cards asks for cards that have been tested and
    /// passed, and "first in a list that happens to be sorted passes-first" is a
    /// different question that gives the wrong answer the moment the book is short.
    var notchNote: NotchCardNote {
        NotchCardNote(
            number: number,
            expiry: formattedExpiry,
            code: cvv,
            brand: brand.rawValue,
            name: (billing?.cardholderName ?? "").uppercased(),
            bank: billing?.bank ?? "",
            addressLine: billing?.addressLine1 ?? "",
            locality: billing?.localityLine ?? "",
            country: billing?.country ?? "",
            isWorking: status == .working
        )
    }
}
