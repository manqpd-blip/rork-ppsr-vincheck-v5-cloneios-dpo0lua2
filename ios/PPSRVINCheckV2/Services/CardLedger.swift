import Foundation

/// The permanent record of every **paid register** verdict this app has ever
/// reached — PPSR and BoatFacts (`StatusPolicy.isAuthoritativeRegister`).
///
/// Nothing in here is ever pruned. That is the whole point, and it is what makes
/// it different from every other store in the app: the card library forgets a
/// card the moment it is deleted, the Removed list keeps five hundred, and the
/// tokenisation records are a log of attempts rather than a view of cards. So a
/// dead card could be swept away in the morning and bought again in the
/// afternoon, out of the next spreadsheet, with nothing anywhere to say it had
/// already been tried.
///
/// Paid registers only, and that restriction is load-bearing. This file is what
/// decides which numbers an import leaves out, and it used to accept bank
/// declines and tokenisation outcomes on equal footing with a paid report. A
/// card the bank happened to refuse at zero dollars was therefore struck out of
/// every future spreadsheet on evidence that says nothing about a register.
/// Writes from any other source are refused at the door — see `record`.
///
/// One row per card number, updated in place. A hundred thousand rows is a few
/// megabytes, which is a price worth paying to never spend on the same dead card
/// twice.
@MainActor
final class CardLedger {
    static let shared = CardLedger()

    /// How long writes are coalesced for. A run reaches this once per card, and
    /// rewriting the whole ledger each time would be the slowest thing in the run.
    private static let saveDebounce: Duration = .milliseconds(700)

    private var entriesByNumber: [String: CardLedgerEntry]
    /// Numbers whose last verdict was a failure, kept as a set so an import can
    /// ask about five thousand rows without walking the ledger five thousand times.
    private(set) var failedNumbers: Set<String>
    private let fileURL: URL?
    /// Where the one-time seeding is marked as done.
    private let adoptionKey: String
    private var saveTask: Task<Void, Never>?
    private var isDirty: Bool = false

    /// - Parameters:
    ///   - fileURL: Where the ledger lives. Injectable so tests get their own
    ///     file instead of trampling the one on the device.
    ///   - adoptionKey: Where the one-time seeding pass records that it has run.
    ///     Injectable for the same reason.
    init(
        fileURL: URL? = CardLedger.defaultFileURL(creatingDirectory: false),
        adoptionKey: String = "card_ledger_adopted_v1"
    ) {
        self.fileURL = fileURL
        self.adoptionKey = adoptionKey
        let loaded = Self.read(from: fileURL)
        self.entriesByNumber = loaded
        self.failedNumbers = Set(loaded.values.filter(\.isFailure).map(\.number))
    }

    nonisolated static func defaultFileURL(creatingDirectory: Bool) -> URL? {
        let manager = FileManager.default
        guard let directory = try? manager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: creatingDirectory
        ) else { return nil }
        if creatingDirectory {
            try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory.appendingPathComponent("card_ledger_v1.json")
    }

    // MARK: - Reading

    var count: Int { entriesByNumber.count }

    var isEmpty: Bool { entriesByNumber.isEmpty }

    /// Every entry, most recent result first.
    var entriesNewestFirst: [CardLedgerEntry] {
        entriesByNumber.values.sorted { $0.lastResultAt > $1.lastResultAt }
    }

    func entry(for number: String) -> CardLedgerEntry? {
        entriesByNumber[CardDigits.plain(number)]
    }

    /// True when this number has been tried and did not work.
    func hasFailed(_ number: String) -> Bool {
        failedNumbers.contains(CardDigits.plain(number))
    }

    /// The headline counts, worked out in one pass rather than four filters.
    var summary: CardLedgerSummary {
        var summary = CardLedgerSummary()
        for entry in entriesByNumber.values {
            summary.total += 1
            if entry.verdict.isFailure {
                summary.failed += 1
            } else if entry.verdict.isSuccess {
                summary.passed += 1
            } else {
                summary.unclear += 1
            }
        }
        return summary
    }

    // MARK: - Writing

    /// Folds one verdict into the ledger, creating the card's row if it is new.
    ///
    /// - Parameter note: Why the verdict came out that way. Scrubbed on the way in
    ///   rather than trusted: these sentences come from result pages and service
    ///   replies, this file is written to disk and kept for good, and one reply
    ///   that quotes the card back is all it would take.
    @discardableResult
    func record(
        number: String,
        brand: String,
        formattedExpiry: String,
        verdict: CardLedgerVerdict,
        source: CardLedgerSource,
        note: String = "",
        at date: Date = Date()
    ) -> CardLedgerEntry? {
        // Refused rather than removed from the signature, so a caller that has
        // not been updated fails loudly in one place instead of silently
        // writing a zero-dollar bank opinion into the record that governs imports.
        // Both paid registers (PPSR and BoatFacts) are authoritative.
        guard StatusPolicy.isAuthoritativeRegister(source) else { return nil }
        let key = CardDigits.plain(number)
        // A row with no number cannot be looked up again, so it is not a record —
        // it is a leak of a slot that will never match anything.
        guard !key.isEmpty else { return nil }

        let entry: CardLedgerEntry
        if let existing = entriesByNumber[key] {
            entry = existing.adding(
                verdict: verdict,
                source: source,
                brand: brand,
                formattedExpiry: formattedExpiry,
                note: note,
                at: date
            )
        } else {
            entry = CardLedgerEntry(
                number: key,
                brand: brand,
                formattedExpiry: formattedExpiry,
                firstSeenAt: date,
                lastResultAt: date,
                verdict: verdict,
                source: source,
                passes: verdict.isSuccess ? 1 : 0,
                fails: verdict.isFailure ? 1 : 0,
                unclears: verdict == .unclear ? 1 : 0,
                note: note
            )
        }

        entriesByNumber[key] = entry
        // A card that failed and later passes has to leave the exclusion set, or
        // the ledger would keep a recovered card out of every future import.
        if entry.isFailure {
            failedNumbers.insert(key)
        } else {
            failedNumbers.remove(key)
        }
        scheduleSave()
        return entry
    }

    /// Seeds the ledger from cards that already carry a verdict.
    ///
    /// Runs once, on the first launch after the ledger arrives, so an install with
    /// two thousand tested cards starts with a history rather than an empty one.
    /// Existing rows always win: a real recorded verdict is better evidence than
    /// a status read off a card long after the fact.
    ///
    /// Strictly once, and that matters more than it looks: a card let back in
    /// from the history screen is still sitting in the library marked dead, so a
    /// seeding pass that ran on every launch would quietly undo the decision the
    /// next morning.
    func adopt(cards: [TestCard], removed: [RemovedCard]) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: adoptionKey) else { return }
        // A fresh install must not spend its one pass on an empty library and
        // then never seed the cards a restore brings in a minute later.
        guard !cards.isEmpty || !removed.isEmpty else { return }

        var didChange = false

        func seed(_ card: TestCard, removedAt: Date?) {
            let key = CardDigits.plain(card.number)
            guard !key.isEmpty, entriesByNumber[key] == nil else { return }
            guard let verdict = Self.verdict(for: card.status) else { return }
            let when = card.lastConclusiveAt ?? card.lastTestedAt ?? removedAt ?? card.addedAt
            let entry = CardLedgerEntry(
                number: key,
                brand: card.brand.rawValue,
                formattedExpiry: card.formattedExpiry,
                firstSeenAt: card.addedAt,
                lastResultAt: when,
                verdict: verdict,
                source: .ppsr,
                passes: card.successCount,
                fails: card.failureCount,
                unclears: card.requeueCount,
                note: "Adopted from your existing cards"
            )
            entriesByNumber[key] = entry
            if entry.isFailure { failedNumbers.insert(key) }
            didChange = true
        }

        for card in cards { seed(card, removedAt: nil) }
        for entry in removed { seed(entry.card, removedAt: entry.removedAt) }

        defaults.set(true, forKey: adoptionKey)
        guard didChange else { return }
        scheduleSave()
    }

    /// The ledger verdict a stored status implies, or `nil` when it implies none.
    private static func verdict(for status: CardStatus) -> CardLedgerVerdict? {
        switch status {
        case .working: .passed
        case .dead: .failed
        // Untested and testing say nothing happened, and a row that records
        // nothing would be a card in the history that was never in a run.
        case .untested, .testing: nil
        }
    }

    /// Drops one card's history, so a number excluded by mistake can be let back in.
    ///
    /// The only way anything ever leaves this store, and it is always a deliberate
    /// press. Nothing in the app calls it on its own.
    func forget(number: String) {
        let key = CardDigits.plain(number)
        guard entriesByNumber.removeValue(forKey: key) != nil else { return }
        failedNumbers.remove(key)
        scheduleSave()
    }

    /// How many rows carry a verdict that did not come from a PPSR check.
    var tokenisationRowCount: Int {
        entriesByNumber.values.filter(Self.isNotFromPPSR).count
    }

    /// Drops every row whose standing verdict came from anything but PPSR.
    ///
    /// Part of the end-to-end purge. A row is one current verdict plus its
    /// counters, so a card tokenised after a PPSR run has already had its PPSR
    /// verdict overwritten — there is nothing underneath to fall back to, and
    /// the honest result is no row at all rather than a verdict nobody trusts.
    ///
    /// Numbers leave the exclusion set with their rows. A card kept out of
    /// imports by a bank decline is being kept out by exactly the kind of
    /// answer this purge exists to discard.
    @discardableResult
    func forgetTokenisationHistory() -> Int {
        let doomed = entriesByNumber.values.filter(Self.isNotFromPPSR)
        guard !doomed.isEmpty else { return 0 }
        for entry in doomed {
            entriesByNumber.removeValue(forKey: entry.number)
            failedNumbers.remove(entry.number)
        }
        scheduleSave()
        return doomed.count
    }

    /// True when this row was written by tokenisation rather than a paid register check.
    ///
    /// Any of the three is enough: the source names tokenisation as what
    /// wrote the row last, and either tokenisation verdict names one even on a row
    /// written before the source was recorded. `declined` matters as much as
    /// `tokenised` here — a zero-dollar decline is the half that was keeping
    /// numbers out of imports, whereas paid PPSR and BoatFacts verdicts use `.failed`.
    private static func isNotFromPPSR(_ entry: CardLedgerEntry) -> Bool {
        entry.source == .tokenisation || entry.verdict == .tokenised || entry.verdict == .declined
    }

    /// Empties the ledger. Settings only, behind a confirmation.
    func removeAll() {
        guard !entriesByNumber.isEmpty else { return }
        entriesByNumber.removeAll()
        failedNumbers.removeAll()
        scheduleSave()
    }

    // MARK: - Storage

    private func scheduleSave() {
        isDirty = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDebounce)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes anything outstanding now. Called when the app is about to be put away.
    ///
    /// Always writes to the file this instance was built with, so a test never
    /// writes over the real ledger and the app never writes into a test's
    /// temporary file.
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard isDirty, let destination = fileURL else { return }
        let rows = entriesByNumber.values.map { $0.storageDictionary() }
        guard let data = try? JSONSerialization.data(withJSONObject: rows) else {
            // Encoding failed — keep dirty so a later flush can retry.
            return
        }
        let directory = destination.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let sealed: Data
        do {
            sealed = try CardVault.seal(data)
        } catch {
            AppLog.failure(AppLog.persistence, "Card ledger seal failed", error: error)
            // Leave isDirty set — authoritative rows must not evaporate after a seal miss.
            return
        }
        do {
            try sealed.write(to: destination, options: .atomic)
            isDirty = false
        } catch {
            AppLog.failure(AppLog.persistence, "Card ledger write failed", error: error)
        }
    }

    private static func read(from url: URL?) -> [String: CardLedgerEntry] {
        guard let url,
              let raw = try? Data(contentsOf: url),
              let data = try? CardVault.open(raw),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return [:]
        }
        var entries: [String: CardLedgerEntry] = [:]
        entries.reserveCapacity(rows.count)
        // Row by row, so one unreadable entry cannot take the rest of a very long
        // history down with it.
        for row in rows {
            guard let entry = CardLedgerEntry(storage: row) else { continue }
            entries[entry.number] = entry
        }
        return entries
    }
}
