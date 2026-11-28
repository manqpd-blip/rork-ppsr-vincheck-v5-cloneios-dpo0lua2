import Foundation

/// What the app last learned about a card, whatever produced the answer.
///
/// Deliberately flat rather than one enum per engine: the ledger's job is to
/// answer *is this card worth spending on again*, and a PPSR fail and a bank
/// decline answer that question the same way.
nonisolated enum CardLedgerVerdict: String, Sendable, Codable, CaseIterable {
    /// A PPSR report came back with a result.
    case passed
    /// A PPSR report came back refused.
    case failed
    /// The payment service stored the card.
    case tokenised
    /// The bank refused the card.
    case declined
    /// An attempt that settled nothing — a timeout, a stall, an unclear reply.
    case unclear

    /// True when this verdict means the card was tried and did not work.
    ///
    /// The one rule imports read. An unclear attempt is deliberately *not* a
    /// failure: nothing was learned about the card, so leaving it out of a future
    /// import would be throwing away a card on the strength of a network wobble.
    var isFailure: Bool {
        switch self {
        case .failed, .declined: true
        case .passed, .tokenised, .unclear: false
        }
    }

    /// True when the card worked.
    var isSuccess: Bool {
        switch self {
        case .passed, .tokenised: true
        case .failed, .declined, .unclear: false
        }
    }

    var label: String {
        switch self {
        case .passed: "Passed"
        case .failed: "Failed"
        case .tokenised: "Tokenised"
        case .declined: "Declined"
        case .unclear: "Unclear"
        }
    }

    var symbol: String {
        switch self {
        case .passed: "checkmark.seal.fill"
        case .failed: "xmark.octagon.fill"
        case .tokenised: "creditcard.fill"
        case .declined: "hand.raised.fill"
        case .unclear: "questionmark.circle.fill"
        }
    }
}

/// Which engine produced a result.
nonisolated enum CardLedgerSource: String, Sendable, Codable {
    case ppsr
    case boatFacts
    case tokenisation

    var label: String {
        switch self {
        case .ppsr: "PPSR"
        case .boatFacts: "BoatFacts"
        case .tokenisation: "Tokenisation"
        }
    }
}

/// One card's permanent record: every verdict it has ever reached, kept for good.
///
/// The card library forgets. A card is deleted, swept with the dead ones or
/// emptied out of Removed, and with it goes the only evidence that a paid search
/// was ever spent on that number — which is exactly how the same dead card comes
/// back in the next spreadsheet and gets bought a second time. This entry
/// outlives the card: one row per number, updated in place, never pruned.
///
/// One row per *number*, not per attempt, so re-importing a card and testing it
/// again extends its history rather than starting a second one.
nonisolated struct CardLedgerEntry: Sendable, Identifiable, Equatable {
    /// Digits only. The key, so the same card written with spaces still matches.
    let number: String
    var brand: String
    var formattedExpiry: String
    /// When this number first reached any verdict at all.
    let firstSeenAt: Date
    /// When it last reached one.
    var lastResultAt: Date
    var verdict: CardLedgerVerdict
    var source: CardLedgerSource
    /// Counts across every attempt ever made on this number.
    var passes: Int
    var fails: Int
    var unclears: Int
    /// The last thing that was said about it, exactly as it arrived.
    var note: String

    var id: String { number }

    /// Every attempt, conclusive or not.
    var attempts: Int { passes + fails + unclears }

    /// True when this card is one imports should leave out by default.
    var isFailure: Bool { verdict.isFailure }

    /// The number as the history list shows it: whole, grouped in fours.
    var displayNumber: String { CardDigits.grouped(number) }

    var lastFour: String { String(number.suffix(4)) }

    init(
        number: String,
        brand: String,
        formattedExpiry: String,
        firstSeenAt: Date,
        lastResultAt: Date,
        verdict: CardLedgerVerdict,
        source: CardLedgerSource,
        passes: Int = 0,
        fails: Int = 0,
        unclears: Int = 0,
        note: String = ""
    ) {
        self.number = CardDigits.plain(number)
        self.brand = brand
        self.formattedExpiry = formattedExpiry
        self.firstSeenAt = firstSeenAt
        self.lastResultAt = lastResultAt
        self.verdict = verdict
        self.source = source
        self.passes = passes
        self.fails = fails
        self.unclears = unclears
        self.note = note
    }

    /// Folds a fresh verdict into this entry.
    ///
    /// The tallies only ever grow, and `firstSeenAt` never moves: this is a
    /// history, so an entry that loses what came before it is not one.
    func adding(
        verdict newVerdict: CardLedgerVerdict,
        source newSource: CardLedgerSource,
        brand newBrand: String,
        formattedExpiry newExpiry: String,
        note newNote: String,
        at date: Date
    ) -> CardLedgerEntry {
        var updated = self
        updated.verdict = newVerdict
        updated.source = newSource
        updated.lastResultAt = date
        updated.note = newNote
        if !newBrand.isEmpty { updated.brand = newBrand }
        if !newExpiry.isEmpty, newExpiry != "/" { updated.formattedExpiry = newExpiry }
        switch newVerdict {
        case .passed, .tokenised: updated.passes += 1
        case .failed, .declined: updated.fails += 1
        case .unclear: updated.unclears += 1
        }
        return updated
    }

    /// True when the search term appears in this card's digits or its words.
    ///
    /// Digits match the number itself; anything else is matched against the
    /// brand, the verdict and the note, so "declined" or "visa" narrows the list
    /// as readily as a fragment of the number does.
    func matches(searchTerm: String) -> Bool {
        let term = CardDigits.normalisedSearch(searchTerm)
        guard !term.isEmpty else { return true }
        if term.allSatisfy(\.isNumber) {
            return number.contains(term) || term.contains(number)
        }
        let haystack = "\(brand) \(verdict.label) \(source.label) \(note) \(formattedExpiry)".lowercased()
        return haystack.contains(term.lowercased())
    }

    // MARK: - Storage

    func storageDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "number": number,
            "brand": brand,
            "formattedExpiry": formattedExpiry,
            "firstSeenAt": firstSeenAt.timeIntervalSince1970,
            "lastResultAt": lastResultAt.timeIntervalSince1970,
            "verdict": verdict.rawValue,
            "source": source.rawValue,
            "passes": passes,
            "fails": fails,
            "unclears": unclears,
        ]
        if !note.isEmpty { dict["note"] = note }
        return dict
    }

    init?(storage: [String: Any]) {
        guard let number = storage["number"] as? String, !number.isEmpty,
              let verdictRaw = storage["verdict"] as? String,
              let verdict = CardLedgerVerdict(rawValue: verdictRaw),
              let lastResultAt = storage["lastResultAt"] as? TimeInterval else {
            return nil
        }
        self.number = number
        self.brand = storage["brand"] as? String ?? ""
        self.formattedExpiry = storage["formattedExpiry"] as? String ?? ""
        // An entry written before a field existed reads as the sensible default
        // rather than taking the whole row down with it.
        let first = storage["firstSeenAt"] as? TimeInterval ?? lastResultAt
        self.firstSeenAt = Date(timeIntervalSince1970: first)
        self.lastResultAt = Date(timeIntervalSince1970: lastResultAt)
        self.verdict = verdict
        self.source = (storage["source"] as? String)
            .flatMap(CardLedgerSource.init(rawValue:)) ?? .ppsr
        self.passes = storage["passes"] as? Int ?? 0
        self.fails = storage["fails"] as? Int ?? 0
        self.unclears = storage["unclears"] as? Int ?? 0
        self.note = storage["note"] as? String ?? ""
    }
}

/// The ledger's headline counts, worked out in one pass.
nonisolated struct CardLedgerSummary: Sendable, Equatable {
    var total: Int = 0
    var passed: Int = 0
    var failed: Int = 0
    var unclear: Int = 0

    /// True when nothing has ever been recorded.
    var isEmpty: Bool { total == 0 }
}
