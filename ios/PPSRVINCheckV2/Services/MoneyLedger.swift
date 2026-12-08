import Foundation

/// Runs the actions that move money, and remembers every one of them.
///
/// Deliberately the only place a charge, hold, capture or release is ever
/// started, so three rules can hold everywhere at once:
///
/// 1. **One at a time.** A second action cannot start while one is in flight,
///    which is what stops a double tap becoming a double charge.
/// 2. **Nothing unclear is ever re-sent.** An unclear answer is recorded as
///    unclear and left alone, exactly as tokenisation already does. Money that
///    may already have moved is checked by hand, never resent automatically.
/// 3. **A record is written whatever happens** — including when nothing was
///    sent — so the money history is a complete account rather than a list of
///    successes.
@MainActor
@Observable
final class MoneyLedger {
    static let shared = MoneyLedger()

    /// How many records are kept before the oldest are dropped.
    static let recordLimit = 500

    /// What a liveness hold is placed for.
    ///
    /// Ten dollars rather than one: the card schemes discourage holds under
    /// ten, and a hold that trips a scheme rule proves nothing about the card
    /// except that the rule works.
    static let livenessHoldAmount = "10.00"

    private(set) var records: [MoneyActionRecord] = []

    /// The card an action is running against right now, and what it is doing.
    private(set) var busyCardID: String?
    private(set) var busyKind: MoneyActionKind?

    /// The newest thing worth saying out loud, for a toast or a log line.
    private(set) var lastMessage: String?

    /// Set when the record of a money action could not be written to disk.
    ///
    /// Its own field rather than folded into `lastMessage`, because the two say
    /// different things: `lastMessage` reports what the bank did, and this
    /// reports that the app failed to remember it. A hold placed but not
    /// recorded is the worst state this type can be in — money is sitting on a
    /// card with nothing on screen to say it needs releasing — so it is surfaced
    /// rather than swallowed.
    private(set) var storageFailure: String?

    private let directory: URL?
    private let makeReference: @Sendable () -> String

    init(
        directory: URL? = nil,
        makeReference: @escaping @Sendable () -> String = { "ppsr-money-\(UUID().uuidString)" }
    ) {
        self.directory = directory
        self.makeReference = makeReference
        records = loadRecords()
    }

    // MARK: - Reading

    var isBusy: Bool { busyCardID != nil }

    func isBusy(cardID: String) -> Bool { busyCardID == cardID }

    /// Every money action for one card, newest first.
    func records(for cardID: String) -> [MoneyActionRecord] {
        records.filter { $0.cardID == cardID }
    }

    /// The hold on this card that is still open, if there is one.
    func openHold(for cardID: String) -> MoneyActionRecord? {
        records.first { $0.cardID == cardID && $0.isOpenHold }
    }

    /// Every open hold across every card, oldest first, so the one closest to
    /// lapsing is the one that gets dealt with first.
    var openHolds: [MoneyActionRecord] {
        records.filter(\.isOpenHold).sorted { left, right in
            switch (left.expiresAt, right.expiresAt) {
            case let (lhs?, rhs?): lhs < rhs
            case (nil, _): false
            case (_, nil): true
            }
        }
    }

    /// Open holds that have run past the date the service gave them. Nothing
    /// can be captured or released against these any more.
    func lapsedHolds(asOf now: Date = Date()) -> [MoneyActionRecord] {
        records.filter { $0.isOpenHold && $0.hasLapsed(asOf: now) }
    }

    /// True when this card has an answer nobody has settled yet.
    func hasUnclearAction(for cardID: String) -> Bool {
        records.contains { $0.cardID == cardID && $0.outcome == .undetermined }
    }

    /// Every action still waiting on an answer, newest first.
    var unclearActions: [MoneyActionRecord] {
        records.filter(\.needsStatusCheck)
    }

    /// Re-asks about every action still waiting on an answer, one at a time.
    ///
    /// An unclear charge has always been settleable by hand, one row at a time
    /// on the card it belongs to. After a drop-out mid-run there can be a dozen
    /// of these, and tapping through them one card at a time is exactly the
    /// chore this exists to end. Each record is updated in place, and a check
    /// that cannot be made leaves its record standing — the same rule one
    /// check follows.
    ///
    /// - Returns: How many unclear answers were settled into a real verdict.
    @discardableResult
    func checkAllUnclear(using service: any MoneyServicing) async -> Int {
        guard busyCardID == nil else {
            lastMessage = "\(busyKind?.rawValue ?? "Something else") is still running. "
                + "One money action at a time."
            return 0
        }
        let due = unclearActions
        guard !due.isEmpty else {
            lastMessage = "Nothing is waiting on an answer."
            return 0
        }

        var settledCount = 0
        for record in due {
            if Task.isCancelled { break }
            let checked = await checkStatus(record, using: service)
            if let checked, checked.outcome != .undetermined, checked.id == record.id {
                settledCount += 1
            }
        }
        return settledCount
    }

    /// Money that has actually left the cards, across everything recorded.
    var totalMoved: Decimal {
        records.reduce(Decimal.zero) { $0 + $1.movedAmount }
    }

    /// Money sitting under holds that are still open.
    var totalHeld: Decimal {
        records.reduce(Decimal.zero) { $0 + $1.heldAmount }
    }

    /// The amount a charge on this card would go out at, or `nil` when the card
    /// carries no pay price. Never guessed — a card without one is skipped.
    static func chargeAmount(for card: TestCard) -> String? {
        let price = PriceText.sanitize(card.billing?.payPrice ?? "")
        guard let value = MoneyAmount.decimal(price), value > 0 else { return nil }
        return price
    }

    /// The stored-card code a money action would go out against.
    static func accountCode(for card: TestCard) -> String? {
        let code = (card.tokenisation?.accountCode ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return code.isEmpty ? nil : code
    }

    // MARK: - Actions

    /// Takes the card's pay price from it, captured immediately.
    @discardableResult
    func charge(_ card: TestCard, using service: any MoneyServicing) async -> MoneyActionRecord? {
        if let blocked = refuseIfUnsafeToStart(.charge, cardID: card.id, amount: Self.chargeAmount(for: card) ?? "") {
            return blocked
        }
        guard let amount = Self.chargeAmount(for: card) else {
            return record(
                skipped: .charge,
                card: card,
                amount: "",
                reason: "This card has no pay price, so there is no amount to charge."
            )
        }
        guard let account = Self.accountCode(for: card) else {
            return record(
                skipped: .charge,
                card: card,
                amount: amount,
                reason: "This card has not been stored with the payment service yet."
            )
        }
        if let complaint = MoneyAmount.complaint(amount) {
            return record(skipped: .charge, card: card, amount: amount, reason: complaint)
        }
        let reference = makeReference()
        return await run(.charge, card: card, amount: amount, externalID: reference) {
            await service.charge(
                accountCode: account,
                amount: amount,
                externalID: reference,
                description: "Card charge"
            )
        }
    }

    /// Places a small hold and lets it go again straight away.
    ///
    /// The strongest signal the app can get without taking anybody's money: a
    /// stored card only proves the number was accepted, whereas a hold that
    /// goes through proves the card is live and has funds behind it.
    ///
    /// If the release fails the hold is deliberately left open rather than
    /// retried, so it shows up on the card with its countdown and can be dealt
    /// with by hand.
    @discardableResult
    func holdAndRelease(_ card: TestCard, using service: any MoneyServicing) async -> MoneyActionRecord? {
        let amount = Self.livenessHoldAmount
        if let blocked = refuseIfUnsafeToStart(.hold, cardID: card.id, amount: amount) {
            return blocked
        }
        guard let account = Self.accountCode(for: card) else {
            return record(
                skipped: .hold,
                card: card,
                amount: amount,
                reason: "This card has not been stored with the payment service yet."
            )
        }
        // Busy for the whole hold→release compound so a second tap cannot slip
        // a charge or another hold between the two legs.
        guard busyCardID == nil else {
            lastMessage = "\(busyKind?.rawValue ?? "Something else") is still running. "
                + "One money action at a time."
            return nil
        }
        busyCardID = card.id
        busyKind = .hold
        defer {
            busyCardID = nil
            busyKind = nil
        }

        let reference = makeReference()
        let placed = await run(
            .hold,
            cardID: card.id,
            amount: amount,
            externalID: reference,
            manageBusy: false
        ) {
            await service.hold(
                accountCode: account,
                amount: amount,
                externalID: reference,
                description: "Card liveness hold"
            )
        }
        guard let placed, placed.isOpenHold else { return placed }
        await release(placed, using: service, manageBusy: false)
        // Report the hold as it stands now: released and closed if that worked,
        // still open if it did not.
        return records.first { $0.id == placed.id } ?? placed
    }

    /// Takes the money from a hold that is still open.
    ///
    /// Guarded before anything is sent, because the service allows exactly one
    /// capture per hold, for no more than the amount held, and nothing at all
    /// once the hold has lapsed. Sending a request that is certain to be
    /// refused costs an allowance and teaches nobody anything.
    @discardableResult
    func capture(
        _ hold: MoneyActionRecord,
        card: TestCard,
        using service: any MoneyServicing,
        amount: String? = nil
    ) async -> MoneyActionRecord? {
        if hasUnclearAction(for: hold.cardID) {
            return record(
                skipped: .capture,
                cardID: hold.cardID,
                amount: hold.amount,
                reason: "This card still has an unclear money action. Check its status before capturing again."
            )
        }
        guard let code = hold.authorizationCode, !code.isEmpty else {
            return record(
                skipped: .capture,
                cardID: hold.cardID,
                amount: hold.amount,
                reason: "This hold has no authorisation code, so there is nothing to capture."
            )
        }
        guard !hold.isSettled else {
            return record(
                skipped: .capture,
                cardID: hold.cardID,
                amount: hold.amount,
                reason: "This hold has already been captured or released."
            )
        }
        guard !hold.hasLapsed() else {
            return record(
                skipped: .capture,
                cardID: hold.cardID,
                amount: hold.amount,
                reason: "This hold lapsed on \(Self.dateText(hold.expiresAt)). It can no longer be captured."
            )
        }
        let requested = amount.map(PriceText.sanitize).flatMap { $0.isEmpty ? nil : $0 } ?? hold.amount
        let held = MoneyAmount.decimal(hold.amount) ?? 0
        if let value = MoneyAmount.decimal(requested), value > held {
            return record(
                skipped: .capture,
                cardID: hold.cardID,
                amount: requested,
                reason: "A capture cannot be more than the \(MoneyAmount.display(hold.amount)) that was held."
            )
        }
        let settled = await run(
            .capture,
            cardID: hold.cardID,
            amount: requested,
            externalID: hold.externalID
        ) {
            await service.capture(authorizationCode: code, amount: requested)
        }
        if settled?.outcome.isFavourable == true {
            // One capture closes the hold either way: capturing less than the
            // full amount releases the remainder, so nothing is left to take.
            markSettled(hold.id)
            if let value = MoneyAmount.decimal(requested), value < held {
                lastMessage = "Captured \(MoneyAmount.display(requested)); "
                    + "the remaining \(MoneyAmount.display(held - value)) was released."
            }
        } else if settled?.outcome == .undetermined {
            // HTTP may have succeeded; refuse a second Take by closing the hold
            // as non-actionable until a status check settles the truth.
            markSettled(hold.id)
        }
        return settled
    }

    /// Lets a hold go without taking anything.
    @discardableResult
    func release(
        _ hold: MoneyActionRecord,
        using service: any MoneyServicing,
        manageBusy: Bool = true
    ) async -> MoneyActionRecord? {
        if hasUnclearAction(for: hold.cardID) {
            return record(
                skipped: .release,
                cardID: hold.cardID,
                amount: hold.amount,
                reason: "This card still has an unclear money action. Check its status before releasing again."
            )
        }
        guard let code = hold.authorizationCode, !code.isEmpty else {
            return record(
                skipped: .release,
                cardID: hold.cardID,
                amount: hold.amount,
                reason: "This hold has no authorisation code, so there is nothing to release."
            )
        }
        guard !hold.isSettled else {
            return record(
                skipped: .release,
                cardID: hold.cardID,
                amount: hold.amount,
                reason: "This hold has already been captured or released."
            )
        }
        let settled = await run(
            .release,
            cardID: hold.cardID,
            amount: hold.amount,
            externalID: hold.externalID,
            manageBusy: manageBusy
        ) {
            await service.release(authorizationCode: code)
        }
        // Favourable release closes the hold. An undetermined or failed release
        // leaves it open so the operator can retry or check status — never mark
        // settled on a shrug (MoneyActionTests lock this).
        if settled?.outcome.isFavourable == true {
            markSettled(hold.id)
        }
        return settled
    }

    // MARK: - Status checks

    /// Re-asks the service what became of one action. Never re-sends it.
    ///
    /// The only way an unclear charge is ever settled from inside the app. It
    /// updates the record it was given rather than writing a new one, so the
    /// history stays an account of what was *asked for*, not of how many times
    /// somebody went looking for the answer.
    @discardableResult
    func checkStatus(
        _ record: MoneyActionRecord,
        using service: any MoneyServicing
    ) async -> MoneyActionRecord? {
        guard busyCardID == nil else {
            lastMessage = "Something else is still running on this card."
            return nil
        }
        busyCardID = record.cardID
        busyKind = record.kind
        defer {
            busyCardID = nil
            busyKind = nil
        }

        let result = await service.checkMoneyStatus(
            authorizationCode: record.authorizationCode,
            paymentCode: record.paymentCode,
            externalID: record.externalID,
            kind: record.kind.requestKind
        )
        // A check that comes back no clearer leaves the record exactly as it
        // was, rather than overwriting a real answer with a shrug.
        if case .undetermined(let reason) = result {
            lastMessage = reason
            guard let index = records.firstIndex(where: { $0.id == record.id }) else { return record }
            records[index].message = reason
            save()
            return records[index]
        }
        // So does a check that could not be made — a refused login, a spent
        // allowance, a stopped run. "Not sent" describes the *question*, and
        // writing it over an unclear answer would erase the one thing the
        // record was keeping safe: that money may already have moved.
        if case .notAttempted(let reason) = result {
            lastMessage = reason
            return record
        }

        var refreshed = Self.record(
            from: result,
            kind: record.kind,
            cardID: record.cardID,
            amount: record.amount,
            externalID: record.externalID,
            id: record.id,
            timestamp: record.timestamp,
            paymentCode: record.paymentCode
        )
        // A status check that learns a hold was captured/voided/released must
        // not reopen it as an actionable open hold (isSettled defaults false on
        // new records).
        if record.kind == .hold {
            switch result {
            case .succeeded(let receipt):
                if Self.holdLooksAlreadySettled(receipt) {
                    refreshed.isSettled = true
                }
            case .declined:
                // Bank already voided or refused the hold — nothing left to act on.
                refreshed.isSettled = true
            default:
                break
            }
        }
        // Capture/release successes are terminal for that action row.
        if (record.kind == .capture || record.kind == .release), case .succeeded = result {
            refreshed.isSettled = true
        }
        guard let index = records.firstIndex(where: { $0.id == record.id }) else { return refreshed }
        records[index] = refreshed
        save()
        lastMessage = refreshed.message ?? refreshed.headline
        return refreshed
    }

    /// True when a hold status reply shows the bank already captured or voided it.
    private static func holdLooksAlreadySettled(_ receipt: MoneyReceipt) -> Bool {
        if let captured = receipt.amountCaptured, MoneyAmount.decimal(captured) != nil {
            let value = MoneyAmount.decimal(captured) ?? 0
            if value > 0 { return true }
        }
        let status = (receipt.status ?? "").lowercased()
        if status.contains("captured")
            || status.contains("voided")
            || status.contains("void")
            || status.contains("released")
            || status.contains("already") {
            return true
        }
        // A payment code on a hold usually means capture already created a payment.
        if let pay = receipt.paymentCode, !pay.isEmpty, status.contains("success") == false {
            // paymentCode alone is weak; only treat as settled with capture evidence.
        }
        if let pay = receipt.paymentCode, !pay.isEmpty, receipt.amountCaptured != nil {
            return true
        }
        return false
    }

    // MARK: - Running

    private func run(
        _ kind: MoneyActionKind,
        card: TestCard,
        amount: String,
        externalID: String,
        manageBusy: Bool = true,
        work: @escaping () async -> PayAdvantageMoneyResult
    ) async -> MoneyActionRecord? {
        await run(
            kind,
            cardID: card.id,
            amount: amount,
            externalID: externalID,
            manageBusy: manageBusy,
            work: work
        )
    }

    /// The single gate every money action passes through.
    ///
    /// The reference is handed in rather than minted here, and it is the very
    /// same string the request went out under. Generating one for the record
    /// and another for the wire would leave a history that reads fine and
    /// matches nothing at the payment service — which is precisely the thing a
    /// reference exists to make possible.
    ///
    /// Pass `manageBusy: false` when the caller already holds `busyCardID` for a
    /// compound action (hold then release).
    private func run(
        _ kind: MoneyActionKind,
        cardID: String,
        amount: String,
        externalID: String,
        paymentCode: String? = nil,
        manageBusy: Bool = true,
        work: @escaping () async -> PayAdvantageMoneyResult
    ) async -> MoneyActionRecord? {
        if manageBusy {
            // One at a time, across the whole app. A second tap while something is
            // in flight is the easiest way to charge somebody twice.
            guard busyCardID == nil else {
                lastMessage = "\(busyKind?.rawValue ?? "Something else") is still running. "
                    + "One money action at a time."
                return nil
            }
            busyCardID = cardID
            busyKind = kind
        }
        defer {
            if manageBusy {
                busyCardID = nil
                busyKind = nil
            }
        }

        let result = await work()
        let record = Self.record(
            from: result,
            kind: kind,
            cardID: cardID,
            amount: amount,
            externalID: externalID,
            paymentCode: paymentCode
        )
        append(record)
        lastMessage = record.message ?? record.headline
        return record
    }

    /// Shared start gate: unclear answers and open holds block a second send.
    private func refuseIfUnsafeToStart(
        _ kind: MoneyActionKind,
        cardID: String,
        amount: String
    ) -> MoneyActionRecord? {
        if hasUnclearAction(for: cardID) {
            return record(
                skipped: kind,
                cardID: cardID,
                amount: amount,
                reason: "This card still has an unclear money action. Check its status before trying again."
            )
        }
        if openHold(for: cardID) != nil {
            return record(
                skipped: kind,
                cardID: cardID,
                amount: amount,
                reason: "This card already has an open hold. Capture or release it before starting another."
            )
        }
        return nil
    }

    /// Turns a service answer into the record that goes in the history.
    static func record(
        from result: PayAdvantageMoneyResult,
        kind: MoneyActionKind,
        cardID: String,
        amount: String,
        externalID: String,
        id: UUID = UUID(),
        timestamp: Date = Date(),
        paymentCode: String? = nil
    ) -> MoneyActionRecord {
        switch result {
        case .succeeded(let receipt):
            // What the service says it moved outranks what was asked for: a
            // partial capture is a different figure from the one requested, and
            // an on-charged fee makes the real one larger.
            let settledAmount = receipt.settledAmount(requested: amount)
            return MoneyActionRecord(
                id: id,
                cardID: cardID,
                kind: kind,
                outcome: .succeeded,
                amount: settledAmount,
                timestamp: timestamp,
                externalID: externalID,
                authorizationCode: receipt.authorizationCode,
                paymentCode: receipt.paymentCode ?? paymentCode,
                expiresAt: receipt.expiresAt,
                message: Self.note(for: kind, receipt: receipt)
            )

        case .declined(let reason, let failCode):
            let detail = [reason, failCode.map { "code \($0)" }]
                .compactMap { $0 }
                .joined(separator: " · ")
            return MoneyActionRecord(
                id: id,
                cardID: cardID,
                kind: kind,
                outcome: .declined,
                amount: amount,
                timestamp: timestamp,
                externalID: externalID,
                paymentCode: paymentCode,
                message: detail.isEmpty ? "The bank declined it." : detail
            )

        case .undetermined(let reason):
            return MoneyActionRecord(
                id: id,
                cardID: cardID,
                kind: kind,
                outcome: .undetermined,
                amount: amount,
                timestamp: timestamp,
                externalID: externalID,
                paymentCode: paymentCode,
                message: reason
            )

        case .notAttempted(let reason):
            return MoneyActionRecord(
                id: id,
                cardID: cardID,
                kind: kind,
                outcome: .failed,
                amount: amount,
                timestamp: timestamp,
                externalID: externalID,
                paymentCode: paymentCode,
                message: reason
            )
        }
    }

    private static func note(for kind: MoneyActionKind, receipt: MoneyReceipt) -> String? {
        guard let fees = receipt.amountIncludingFees,
              let total = MoneyAmount.decimal(fees),
              let captured = receipt.amountCaptured.flatMap(MoneyAmount.decimal),
              total > captured else {
            return nil
        }
        return "Includes \(MoneyAmount.display(total - captured)) of on-charged fees."
    }

    /// Records an action the app refused to start, and says why.
    @discardableResult
    private func record(
        skipped kind: MoneyActionKind,
        card: TestCard,
        amount: String,
        reason: String
    ) -> MoneyActionRecord {
        record(skipped: kind, cardID: card.id, amount: amount, reason: reason)
    }

    @discardableResult
    private func record(
        skipped kind: MoneyActionKind,
        cardID: String,
        amount: String,
        reason: String
    ) -> MoneyActionRecord {
        let record = MoneyActionRecord(
            cardID: cardID,
            kind: kind,
            outcome: .failed,
            amount: amount,
            externalID: "",
            message: reason
        )
        append(record)
        lastMessage = reason
        return record
    }

    private static func dateText(_ date: Date?) -> String {
        guard let date else { return "an earlier date" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    // MARK: - Storage

    private func append(_ record: MoneyActionRecord) {
        records.insert(record, at: 0)
        if records.count > Self.recordLimit {
            records = Array(records.prefix(Self.recordLimit))
        }
        save()
    }

    private func markSettled(_ id: UUID) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].isSettled = true
        save()
    }

    /// Forgets everything. Only the Settings screen calls this.
    func clear() {
        records = []
        save()
    }

    private func fileURL(creatingDirectory: Bool) -> URL? {
        let manager = FileManager.default
        let base: URL?
        if let directory {
            base = directory
        } else {
            base = try? manager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: creatingDirectory
            )
        }
        guard let base else { return nil }
        if creatingDirectory {
            try? manager.createDirectory(at: base, withIntermediateDirectories: true)
        }
        return base.appendingPathComponent("money_actions_v1.json")
    }

    private func loadRecords() -> [MoneyActionRecord] {
        guard let url = fileURL(creatingDirectory: false),
              let data = try? Data(contentsOf: url),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        // Read one row at a time, so a single unreadable entry cannot take
        // every record after it down with it.
        return rows.compactMap(MoneyActionRecord.init(storage:))
    }

    /// Writes the ledger, and says so when it cannot.
    ///
    /// Every step here used to be a `try?`, so a full disk, a protected-data
    /// window or an unserialisable row all read as a successful save. The one
    /// place that must never fail quietly: these records are the only evidence
    /// that a hold was placed.
    private func save() {
        let rows = records.map { $0.storageDictionary() }
        guard JSONSerialization.isValidJSONObject(rows) else {
            storageFailure = "The money records could not be written — one of them holds a value that cannot be saved."
            return
        }
        guard let url = fileURL(creatingDirectory: true) else {
            storageFailure = "The money records could not be written — the app's storage folder is unavailable."
            return
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: rows)
            try data.write(to: url, options: .atomic)
            storageFailure = nil
        } catch {
            storageFailure = "The money records could not be written: \(error.localizedDescription)"
        }
    }
}
