import Foundation

/// What one BoatFacts attempt ended as.
///
/// The same four endings a PayWay payment has: a receipt (the $15 report was
/// bought, so the card works), a decline, a failure where nothing was sent,
/// and an ending nobody could read. Only a receipt and a decline are verdicts;
/// the other two say nothing about the card.
nonisolated enum BoatFactsOutcome: String, Codable, Sendable, Equatable {
    case paid
    case declined
    case failed
    case undetermined
}

/// One BoatFacts attempt, kept the way a payment record is kept: money moved
/// here too, so the record outlives the card list it came from.
nonisolated struct BoatFactsRecord: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    /// The card the attempt charged.
    let cardID: String
    /// Masked, as everywhere a number is shown.
    let number: String
    let brand: String
    /// The Australian hull identifier the report was bought for.
    let hin: String
    /// Always 15 — BoatFacts sells one report at one price.
    let amount: Double
    let reference: String
    let outcome: BoatFactsOutcome
    /// What the page said, or why nothing was sent.
    let detail: String?
    let milliseconds: TimeInterval
    let startedAt: Date
    /// True when the run exists to prove a check can complete, matching the
    /// payment records' same mark.
    let isProvingRun: Bool

    init(
        id: UUID = UUID(),
        cardID: String,
        number: String,
        brand: String,
        hin: String,
        amount: Double = 15.0,
        reference: String,
        outcome: BoatFactsOutcome,
        detail: String?,
        milliseconds: TimeInterval,
        startedAt: Date = Date(),
        isProvingRun: Bool = false
    ) {
        self.id = id
        self.cardID = cardID
        self.number = number
        self.brand = brand
        self.hin = hin
        self.amount = amount
        self.reference = reference
        self.outcome = outcome
        self.detail = detail
        self.milliseconds = milliseconds
        self.startedAt = startedAt
        self.isProvingRun = isProvingRun
    }
}

/// Persists BoatFacts records, newest first, in their own file — the exact
/// shape `WayPaymentRecordStore` keeps, for the same reason: a paid report is
/// money that moved, and the proof of it must not live in a card list that can
/// be tidied away.
@MainActor
final class BoatFactsRecordStore {
    static let shared = BoatFactsRecordStore()

    /// How many records are kept before the oldest are dropped.
    static let recordLimit = 500

    /// Set when the last load or save failed, so callers can surface it.
    private(set) var lastFault: String?

    /// Where this store's records live. Injectable so a test gets its own file
    /// instead of writing over the one on the device.
    private let fileURL: URL?

    init(fileURL: URL? = BoatFactsRecordStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    nonisolated static var defaultFileURL: URL? {
        let manager = FileManager.default
        guard let directory = try? manager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else { return nil }
        return directory.appendingPathComponent("boatfacts_records_v1.json")
    }

    func load() -> [BoatFactsRecord] {
        guard let url = fileURL else { return [] }
        guard FileManager.default.fileExists(atPath: url.path) else {
            lastFault = nil
            return []
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            AppLog.failure(AppLog.persistence, "BoatFactsRecordStore load failed", error: error)
            lastFault = "BoatFacts history could not be read."
            return []
        }
        do {
            let records = try JSONDecoder().decode([BoatFactsRecord].self, from: data)
            lastFault = nil
            return records
        } catch {
            AppLog.failure(AppLog.persistence, "BoatFactsRecordStore decode failed", error: error)
            lastFault = "BoatFacts history could not be decoded."
            return []
        }
    }

    /// Adds a record to the top of the store.
    func append(_ record: BoatFactsRecord) {
        var all = load()
        all.insert(record, at: 0)
        if all.count > Self.recordLimit {
            all = Array(all.prefix(Self.recordLimit))
        }
        save(all)
    }

    /// Empties the history. Explicit and confirmation-gated, exactly like the
    /// payment store's clear: this is proof of spending, never a side effect.
    func clear() {
        save([])
    }

    /// Typed write path for callers that want to handle persistence faults.
    func persist(_ records: [BoatFactsRecord]) throws(AppError) {
        try write(records)
        lastFault = nil
    }

    private func save(_ records: [BoatFactsRecord]) {
        do {
            try write(records)
            lastFault = nil
        } catch {
            AppLog.failure(AppLog.persistence, "BoatFactsRecordStore save failed", error: error)
            lastFault = error.errorDescription ?? "BoatFacts history could not be saved."
        }
    }

    private func write(_ records: [BoatFactsRecord]) throws(AppError) {
        guard let url = fileURL else {
            throw AppError.persistence("BoatFacts history file is unavailable.")
        }
        let data: Data
        do {
            data = try JSONEncoder().encode(records)
        } catch {
            throw AppError.decoding("BoatFacts history could not be encoded.")
        }
        let directory = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw AppError.persistence("BoatFacts history folder could not be created.")
            }
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw AppError.persistence("BoatFacts history could not be written.")
        }
    }
}

/// The single source of truth for the wording that settles a BoatFacts result.
///
/// Built on the same two rules `ResultWording` keeps: matches are whole-word,
/// and verdicts are read from the page's own result statements — never from
/// the whole page's text, where a footer's mention of a bank would be enough
/// to kill a good card.
nonisolated enum BoatFactsWording {
    /// Wording that settles a pass: the report was sold, so the card was
    /// charged and accepted.
    static let passPhrases: [String] = [
        "payment successful", "payment was successful", "payment approved",
        "payment received", "transaction approved", "order confirmed",
        "report purchased", "purchase complete", "thank you for your order",
        "thank you for your purchase",
    ]

    /// Wording that settles a fail: the bank refused the charge. Fail wording
    /// wins over pass wording, exactly as PPSR's does.
    static let failPhrases: [String] = [
        "declined", "unable to process your payment", "could not process your payment",
        "payment was not successful", "payment failed", "transaction failed",
        "payment unsuccessful", "card was declined", "do not honour", "insufficient funds",
    ]

    /// Wording that frames a result without settling it.
    static let contextPhrases: [String] = ["receipt", "thank you", "your report", "boat details"]

    /// Every phrase worth locating on a result page.
    static let allOutcomePhrases: [String] = passPhrases + failPhrases + contextPhrases

    /// `allOutcomePhrases` as a JavaScript array literal, for the capture
    /// framing the session draws.
    static var outcomePhrasesJSArray: String {
        "[" + allOutcomePhrases.map { "'\($0)'" }.joined(separator: ",") + "]"
    }

    /// Reads a verdict from the page's own result statements.
    ///
    /// Mirrors `ResultWording.read`: fail wording wins over pass wording when
    /// a page carries both.
    static func read(statements: [String]) -> ResultReading {
        for statement in statements {
            if let phrase = ResultWording.firstPhrase(in: failPhrases, from: statement) {
                return ResultReading(verdict: .fail, phrase: phrase, statement: statement)
            }
        }
        for statement in statements {
            if let phrase = ResultWording.firstPhrase(in: passPhrases, from: statement) {
                return ResultReading(verdict: .pass, phrase: phrase, statement: statement)
            }
        }
        return .unread
    }
}

/// Whether a BoatFacts hull report has ever actually completed end to end on this device.
///
/// Mirrors `WayCompletionProof`: a paid report or a bank decline both prove that
/// the live form filled, submitted, reached the payment gateway, and returned a
/// readable verdict; only unclear and nothing-sent attempts leave completion unproven.
nonisolated struct BoatFactsCompletionProof: Sendable, Equatable {
    let provenAt: Date?
    let outcome: BoatFactsOutcome?
    let reference: String?
    let hin: String?
    let wasDeliberate: Bool
    let definiteCount: Int
    let unclearCount: Int
    let attemptCount: Int

    var isProven: Bool { provenAt != nil }

    var line: String {
        guard let provenAt, let outcome else {
            if attemptCount == 0 {
                return "No BoatFacts hull check has ever completed on this device, so nothing here proves one can."
            }
            if unclearCount > 0 {
                return "\(attemptCount) check\(attemptCount == 1 ? " has" : "s have") been attempted and none returned a definite verdict — \(unclearCount) went unclear."
            }
            return "\(attemptCount) check\(attemptCount == 1 ? " has" : "s have") been attempted and none reached a definite verdict yet."
        }
        let when = provenAt.formatted(DateFormatting.exportDateTime)
        let what = outcome == .paid ? "was paid ($15.00)" : "was declined by the bank"
        let how = wasDeliberate ? " (a deliberate proving check)" : ""
        return "Proven \(when): a BoatFacts check \(what)\(how), proving the full end-to-end path."
    }

    var daysSinceProof: Int? {
        guard let provenAt else { return nil }
        return Calendar.current.dateComponents([.day], from: provenAt, to: Date()).day
    }

    static func read(from records: [BoatFactsRecord]) -> BoatFactsCompletionProof {
        let definite = records.filter { $0.outcome == .paid || $0.outcome == .declined }
        let newest = definite.max { $0.startedAt < $1.startedAt }
        return BoatFactsCompletionProof(
            provenAt: newest?.startedAt,
            outcome: newest?.outcome,
            reference: newest?.reference,
            hin: newest?.hin,
            wasDeliberate: newest?.isProvingRun ?? false,
            definiteCount: definite.count,
            unclearCount: records.filter { $0.outcome == .undetermined }.count,
            attemptCount: records.count
        )
    }

    @MainActor
    static func current() -> BoatFactsCompletionProof {
        read(from: BoatFactsRecordStore.shared.load())
    }

    var reportLines: [String] {
        var lines = ["  \(line)"]
        if let reference {
            lines.append("  proving check reference: \(reference)")
        }
        if let hin {
            lines.append("  hull identifier (HIN): \(hin)")
        }
        lines.append("  amount: \(BoatFactsRunner.amountLabel)")
        lines.append("  checks with a definite answer: \(definiteCount) of \(attemptCount)")
        if unclearCount > 0 {
            lines.append("  checks that went unclear: \(unclearCount)")
        }
        if let days = daysSinceProof, days > 30 {
            lines.append("  the proof is \(days) days old, so it says what worked then rather than what works now")
        }
        return lines
    }
}
