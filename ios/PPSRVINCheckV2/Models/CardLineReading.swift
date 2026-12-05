import Foundation

/// The four fields a check needs, as read from one pasted line or block.
nonisolated struct ParsedCardLine: Sendable, Equatable {
    let number: String
    let month: String
    let year: String
    let cvv: String
    /// True when the expiry arrived year first and had to be turned around.
    var didReorderExpiry: Bool = false
    /// Reference details that came in alongside the card, when the paste had any.
    ///
    /// Only ever filled by the block reader \u{2014} a single `number|mm|yy|cvv` line
    /// carries no name or address to find. Never submitted to the vehicle check,
    /// which uses the rotation email; this is storage for the checkout form the
    /// user is going to fill in by hand later.
    var billing: BillingAddress? = nil

    var brand: CardBrand { CardBrand.detect(number) }
    var formattedExpiry: String { "\(month)/\(year)" }

    /// The number as a person reads it: in groups of four.
    ///
    /// Display only, matching `TestCard.displayNumber`. Nothing that gets imported,
    /// exported or typed into a form goes through here — those all use `number`.
    var displayNumber: String { CardDigits.grouped(number) }

    /// A one-line description of the card, for a report row about a whole block.
    ///
    /// A block is seventeen lines long, so echoing its raw text back into a
    /// narrow row says nothing useful. This says what was actually read out of
    /// it, which is the only thing worth checking at a glance.
    var summary: String {
        var parts: [String] = [displayNumber, formattedExpiry, cvv]
        if let name = billing?.cardholderName, !name.isEmpty {
            parts.append(name)
        }
        return parts.joined(separator: "  \u{2022}  ")
    }
}

/// Why a pasted line could not become a card.
///
/// A count of failures is not actionable on its own — the line has to say what is
/// wrong with it, because the fix is different every time: a truncated number, a
/// missing CVV column and a swapped month all look identical in a total.
nonisolated enum CardLineIssue: Sendable, Equatable {
    case noCardNumber
    case numberWrongLength(Int)
    case failsChecksum
    case notEnoughFields(Int)
    case noExpiry
    case monthOutOfRange(String)
    case cvvWrongLength(Int)

    /// How far the read got before giving up.
    ///
    /// One line is split several ways before it is called unreadable, and each
    /// split fails differently. The attempt that got furthest is the one worth
    /// reporting: "CVV is 2 digits" tells the user what to fix, where the same
    /// line's "no card number found" from a worse split would mislead.
    var depth: Int {
        switch self {
        case .noCardNumber: 0
        case .numberWrongLength, .failsChecksum: 1
        case .notEnoughFields: 2
        case .noExpiry: 2
        case .monthOutOfRange: 3
        case .cvvWrongLength: 3
        }
    }

    var message: String {
        switch self {
        case .noCardNumber:
            "No card number on this line"
        case .numberWrongLength(let count):
            "Card number is \(count) digit\(count == 1 ? "" : "s") — needs \(CardNumberRules.minimumDigits) to \(CardNumberRules.maximumDigits)"
        case .failsChecksum:
            "Fails the card checksum"
        case .notEnoughFields(let found):
            "Only \(found) value\(found == 1 ? "" : "s") here — needs number, month, year and CVV"
        case .noExpiry:
            "No expiry on this line"
        case .monthOutOfRange(let month):
            "\u{201C}\(month)\u{201D} is not a month from 1 to 12"
        case .cvvWrongLength(let count):
            count == 0
                ? "No CVV on this line"
                : "CVV is \(count) digit\(count == 1 ? "" : "s") — needs the brand's exact length (3, or 4 for Amex)"
        }
    }
}

/// Something worth knowing about a line that did read as a card.
nonisolated enum CardLineWarning: Sendable, Hashable {
    case failsChecksum
    case alreadyExpired
    case alreadySaved
    case repeatedInPaste
    /// The expiry was written year first; the value is how it has been read.
    case expiryReordered(String)
    /// Left out because the brand is turned off in Settings.
    case excludedJCB
    case excludedDiscover
    /// This number has been tested before and did not work.
    ///
    /// Read from the permanent ledger rather than the card list, so it still
    /// applies long after the dead card itself was deleted.
    case previouslyFailed

    var message: String {
        switch self {
        case .failsChecksum: "Fails the card checksum"
        case .alreadyExpired: "Expiry has already passed"
        case .alreadySaved: "Already in your saved cards"
        case .repeatedInPaste: "Repeated earlier in this paste"
        case .expiryReordered(let expiry): "Expiry was written year first, read as \(expiry)"
        case .excludedJCB: "JCB is excluded in Settings"
        case .excludedDiscover: "Discover is excluded in Settings"
        case .previouslyFailed: "Tested before and failed"
        }
    }

    var symbol: String {
        switch self {
        case .failsChecksum: "exclamationmark.triangle.fill"
        case .alreadyExpired: "calendar.badge.exclamationmark"
        case .alreadySaved: "square.on.square"
        case .repeatedInPaste: "arrow.triangle.2.circlepath"
        case .expiryReordered: "arrow.left.arrow.right"
        case .excludedJCB: "j.circle.slash.fill"
        case .excludedDiscover: "d.circle.slash.fill"
        case .previouslyFailed: "clock.badge.xmark.fill"
        }
    }

    /// Whether this warning means the line should not be saved again.
    ///
    /// Expiry blocks now: a paid search on an expired card has a known answer,
    /// so the importer leaves it out and says why rather than saving a card
    /// that can never be worth checking.
    var blocksImport: Bool {
        switch self {
        case .alreadySaved, .repeatedInPaste, .alreadyExpired, .excludedJCB, .excludedDiscover,
             .previouslyFailed, .failsChecksum: true
        case .expiryReordered: false
        }
    }
}

/// One line of a paste and what became of it.
nonisolated struct CardLineReading: Sendable, Identifiable, Equatable {
    let lineNumber: Int
    let text: String
    let card: ParsedCardLine?
    let issue: CardLineIssue?
    var warnings: [CardLineWarning]

    var id: Int { lineNumber }
    var isReadable: Bool { card != nil }
    var isBlocked: Bool { warnings.contains { $0.blocksImport } }
}

/// Everything read from one paste, ready to be shown before anything is saved.
///
/// Every grouping is worked out once when the report is built rather than each time
/// it is read. They used to be computed properties, and the report screen reads them
/// a dozen times per redraw — which on a five-thousand-line paste meant filtering
/// sixty thousand lines to draw one card.
/// Whether a paste was read a line at a time or a labelled block at a time.
///
/// Carried on the report rather than worked out again by the screen, so the
/// wording, the counting and the removal of a bad entry can never end up
/// disagreeing about what an "entry" is.
nonisolated enum PasteInputShape: Sendable, Equatable {
    case lines
    case records

    /// What one entry is called, for wording that has to name it.
    func noun(count: Int) -> String {
        switch self {
        case .lines: count == 1 ? "line" : "lines"
        case .records: count == 1 ? "card block" : "card blocks"
        }
    }

    /// The same word for the start of a sentence or a button title.
    func capitalisedNoun(count: Int) -> String {
        switch self {
        case .lines: count == 1 ? "Line" : "Lines"
        case .records: count == 1 ? "Card Block" : "Card Blocks"
        }
    }
}

nonisolated struct PasteCardReport: Sendable, Equatable {
    let lines: [CardLineReading]
    /// How the text was read. Drives wording and how a bad entry is removed.
    let shape: PasteInputShape
    let readable: [CardLineReading]
    let unreadable: [CardLineReading]
    /// Read, new, but carrying something the user should see.
    let flagged: [CardLineReading]
    /// Read and not a repeat of anything already saved or listed above it.
    let newCards: [CardLineReading]
    let importable: [ParsedCardLine]
    /// Non-card lines or blocks (such as `"order:"` headers, dividers, or incomplete
    /// lines without a card) that were excluded rather than flagged as malformed cards.
    let excludedNonCardCount: Int

    static let empty = PasteCardReport()

    /// How many problem or note rows are drawn before the rest become a count.
    ///
    /// A file with thousands of bad lines would otherwise ask SwiftUI to lay out
    /// thousands of rows inside a scroll view and bring the screen to its knees. The
    /// lines themselves are all still there — the copy button takes every one.
    static let displayLimit = 100

    init(
        lines: [CardLineReading] = [],
        shape: PasteInputShape = .lines,
        excludedNonCardCount: Int = 0
    ) {
        self.lines = lines
        self.shape = shape
        self.excludedNonCardCount = excludedNonCardCount
        var readable: [CardLineReading] = []
        var unreadable: [CardLineReading] = []
        var flagged: [CardLineReading] = []
        var newCards: [CardLineReading] = []
        var importable: [ParsedCardLine] = []
        readable.reserveCapacity(lines.count)

        for line in lines {
            guard line.isReadable else {
                unreadable.append(line)
                continue
            }
            readable.append(line)
            if !line.warnings.isEmpty { flagged.append(line) }
            guard !line.isBlocked else { continue }
            newCards.append(line)
            if let card = line.card { importable.append(card) }
        }

        self.readable = readable
        self.unreadable = unreadable
        self.flagged = flagged
        self.newCards = newCards
        self.importable = importable
    }

    var hasLines: Bool { !lines.isEmpty }
    var hasContent: Bool { !lines.isEmpty || excludedNonCardCount > 0 }

    /// True when the paste was a set of labelled blocks.
    var isRecordShaped: Bool { shape == .records }

    /// Total valid cards parsed from the input (before duplicate or rule filtering).
    var parsedCardCount: Int { readable.count }

    /// Prominent summary of total cards parsed, e.g. `"12 cards parsed"`.
    var parsedDescription: String {
        "\(parsedCardCount) card\(parsedCardCount == 1 ? "" : "s") parsed"
    }

    /// Summary shown in headers: total cards parsed plus any excluded non-card count.
    var entryDescription: String {
        if excludedNonCardCount > 0 {
            return "\(parsedDescription) \u{2022} \(excludedNonCardCount) excluded"
        }
        return parsedDescription
    }

    var readableCount: Int { readable.count }
    var unreadableCount: Int { unreadable.count }

    /// Lines held back only because the ledger has seen the number fail before.
    ///
    /// Counted so the paste screen can offer to let them in, which it only does
    /// when there is actually something to let in.
    var previouslyFailedCount: Int {
        readable.reduce(into: 0) { total, line in
            if line.warnings.contains(.previouslyFailed) { total += 1 }
        }
    }
    var skippedCount: Int { readable.count - newCards.count }
    var importableCount: Int { newCards.count }
    var isClean: Bool { unreadable.isEmpty }

    /// The problem rows that get drawn.
    var unreadableShown: [CardLineReading] {
        Array(unreadable.prefix(Self.displayLimit))
    }

    /// How many problem rows are counted rather than drawn.
    var unreadableHiddenCount: Int {
        max(0, unreadable.count - Self.displayLimit)
    }

    var flaggedShown: [CardLineReading] {
        Array(flagged.prefix(Self.displayLimit))
    }

    var flaggedHiddenCount: Int {
        max(0, flagged.count - Self.displayLimit)
    }

    /// The unreadable lines exactly as they were written, for copying back out.
    ///
    /// Every one of them, not just the drawn ones: the whole point of the copy button
    /// is to get the bad lines out and fix them somewhere else.
    var unreadableText: String {
        unreadable.map(\.text).joined(separator: "\n")
    }
}

/// Reads pasted card data line by line, saying what it could not read and why.
///
/// The tolerance is deliberately wide — separators are guessed, extra columns are
/// ignored, and a `MM/YY` expiry is accepted in place of two fields — because a
/// paste comes from wherever the user had the data, not from a format the app
/// chose. What is *not* tolerated is a silently dropped line: every line comes
/// back either as a card or as a named failure.
nonisolated enum CardLineParser {
    private static let separators: [String] = ["|", ":", ";", ",", "\t", " "]
    private static let minimumNumberLength = CardNumberRules.minimumDigits
    private static let maximumNumberLength = CardNumberRules.maximumDigits

    /// Reads a paste, in whichever of the two shapes it arrived in.
    ///
    /// The shape is decided here rather than by the screen, so every caller —
    /// the paste sheet, the import wizard, the clipboard sniffer — gets the same
    /// answer for the same text. A paste of labelled blocks is handed to the
    /// block reader; anything else is read a line at a time as it always was.
    /// - Parameter failedNumbers: Numbers the ledger has already seen fail. Pass
    ///   an empty set to let them through — that is what the import screens' own
    ///   "include cards that failed before" switch does, rather than this reader
    ///   having to know about a preference.
    static func read(
        _ text: String,
        existingNumbers: Set<String> = [],
        failedNumbers: Set<String> = [],
        referenceDate: Date = Date(),
        exclusions: ImportExclusions = .default
    ) -> PasteCardReport {
        if CardRecordParser.looksLikeRecords(text) {
            let parsed = CardRecordParser.readWithExclusions(
                text,
                existingNumbers: existingNumbers,
                failedNumbers: failedNumbers,
                referenceDate: referenceDate,
                exclusions: exclusions
            )
            return PasteCardReport(
                lines: parsed.readings,
                shape: .records,
                excludedNonCardCount: parsed.excludedNonCardCount
            )
        }
        let prepared = DelimitedTextReader.isPipeRecordText(text)
            ? DelimitedTextReader.prepare(text)
            : text
        return readLines(
            prepared,
            existingNumbers: existingNumbers,
            failedNumbers: failedNumbers,
            referenceDate: referenceDate,
            exclusions: exclusions
        )
    }

    /// Reads every non-blank line into parsed cards while excluding `"order:"` and
    /// any non-card lines rather than flagging them as badly formed cards.
    private static func readLines(
        _ text: String,
        existingNumbers: Set<String>,
        failedNumbers: Set<String>,
        referenceDate: Date,
        exclusions: ImportExclusions
    ) -> PasteCardReport {
        var readings: [CardLineReading] = []
        var excludedNonCards = 0
        var seenInPaste = Set<String>()
        var lineNumber = 0

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            lineNumber += 1

            switch outcome(for: line, requireLuhn: true) {
            case .card(let card):
                var warnings: [CardLineWarning] = []
                if card.didReorderExpiry { warnings.append(.expiryReordered(card.formattedExpiry)) }
                if let exclusion = exclusions.warning(
                    forNumber: card.number,
                    month: card.month,
                    year: card.year,
                    referenceDate: referenceDate
                ) {
                    warnings.append(exclusion)
                }
                if existingNumbers.contains(card.number) { warnings.append(.alreadySaved) }
                if failedNumbers.contains(card.number) { warnings.append(.previouslyFailed) }
                if !seenInPaste.insert(card.number).inserted { warnings.append(.repeatedInPaste) }
                readings.append(CardLineReading(
                    lineNumber: lineNumber,
                    text: line,
                    card: card,
                    issue: nil,
                    warnings: warnings
                ))
            case .issue:
                excludedNonCards += 1
            }
        }
        return PasteCardReport(
            lines: readings,
            shape: .lines,
            excludedNonCardCount: excludedNonCards
        )
    }

    /// The single card on a line, or `nil` when the line cannot be read.
    ///
    /// Defaults to requiring a Luhn-valid card number so non-Luhn numbers are
    /// automatically ignored across paste, pipe-record, and spreadsheet paths;
    /// OCR/screen-reader paths pass `requireLuhn: false` so single-glyph OCR
    /// confusion repair can run before enforcing Luhn in `CardScreenReader.validated`.
    static func card(in line: String, requireLuhn: Bool = true) -> ParsedCardLine? {
        guard case .card(let card) = outcome(for: line, requireLuhn: requireLuhn) else { return nil }
        return card
    }

    /// True when a cell or line is non-card metadata (such as `"order: #9205019"`,
    /// `"Order ID: 17918558894210"`, `"External Order ID: ..."`, or `"Ref: ..."`)
    /// rather than a card line. If a full card follows the label on the same line,
    /// `card(in:)` succeeds and this returns `false` so the card is still parsed.
    static func isNonCardMetadataText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if card(in: trimmed) != nil { return false }
        return trimmed.range(
            of: "(?i)^(?:[^A-Za-z0-9\\s]+\\s*)*(?:external\\s+)?(?:order(?:\\s*(?:id|no|number|#))?|ref(?:erence)?|invoice|batch|transaction|txn|total|count)\\s*[:#\\-]",
            options: .regularExpression
        ) != nil
    }

    /// Whether a blob is worth pulling in as card data at all.
    ///
    /// Guards the automatic clipboard read: absorbing a copied URL, note, or bare
    /// `"order: ..."` reference would fill the box with non-card text, while any
    /// clipboard carrying card lines or labelled blocks is absorbed automatically.
    static func looksLikeCardData(_ text: String) -> Bool {
        if CardRecordParser.looksLikeRecords(text) { return true }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if card(in: line) != nil { return true }
            if isNonCardMetadataText(line) { continue }
            if digitGroups(in: line).contains(where: {
                $0.count >= minimumNumberLength && $0.count <= maximumNumberLength && Luhn.isValid($0)
            }) {
                return true
            }
        }
        return false
    }

    /// How many cards a paste parses into (and what shape it arrived in).
    static func entryCount(_ text: String) -> (count: Int, shape: PasteInputShape) {
        if CardRecordParser.looksLikeRecords(text) {
            return (CardRecordParser.recordCount(text), .records)
        }
        let prepared = DelimitedTextReader.isPipeRecordText(text)
            ? DelimitedTextReader.prepare(text)
            : text
        var cards = 0
        for raw in prepared.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if card(in: line) != nil { cards += 1 }
        }
        return (cards, .lines)
    }

    /// How many non-blank lines a paste holds, without reading any of them.
    static func lineCount(_ text: String) -> Int {
        var total = 0
        for raw in text.components(separatedBy: .newlines) {
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            total += 1
        }
        return total
    }

    /// Removes whole entries from a paste, whatever an entry happens to be here.
    ///
    /// A block is seventeen lines long, so removing one by line number would
    /// shred the paste instead of tidying it. The shape comes from the report
    /// that listed the problem, so the removal and the report cannot disagree.
    static func removing(entries numbers: Set<Int>, from text: String, shape: PasteInputShape) -> String {
        switch shape {
        case .records: CardRecordParser.removing(records: numbers, from: text)
        case .lines: removing(lines: numbers, from: text)
        }
    }

    /// Removes whole lines from a paste, keeping everything else byte for byte.
    static func removing(lines numbers: Set<Int>, from text: String) -> String {
        var lineNumber = 0
        var kept: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            lineNumber += 1
            if !numbers.contains(lineNumber) { kept.append(trimmed) }
        }
        return kept.joined(separator: "\n")
    }

    /// Pads a one-digit value and keeps the last two digits of a longer one.
    static func twoDigit(_ value: String) -> String {
        let digits = value.filter(\.isNumber)
        if digits.count >= 2 { return String(digits.suffix(2)) }
        if digits.count == 1 { return "0\(digits)" }
        return "00"
    }

    // MARK: - Reading one line

    private enum Outcome {
        case card(ParsedCardLine)
        case issue(CardLineIssue)
    }

    /// Tries every plausible split of a line and keeps the most telling failure.
    private static func outcome(for line: String, requireLuhn: Bool = true) -> Outcome {
        var deepest: CardLineIssue = .noCardNumber

        for separator in separators {
            let parts = line.components(separatedBy: separator)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard parts.count >= 3 else { continue }
            switch build(from: parts, requireLuhn: requireLuhn) {
            case .card(let card): return .card(card)
            case .issue(let issue): if issue.depth > deepest.depth { deepest = issue }
            }
        }

        let groups = digitGroups(in: line)
        if groups.count >= 3 {
            switch build(from: groups, requireLuhn: requireLuhn) {
            case .card(let card): return .card(card)
            case .issue(let issue): if issue.depth > deepest.depth { deepest = issue }
            }
        }

        // No ordered reading worked. Read the line as prose instead, which is how
        // a paste with spaces inside the number, labels, or the code before the
        // expiry arrives.
        switch salvage(from: line, requireLuhn: requireLuhn) {
        case .card(let card): return .card(card)
        case .issue(let issue): if issue.depth > deepest.depth { deepest = issue }
        }

        // Nothing split into enough pieces. Say what is actually missing rather
        // than reporting the last split's complaint.
        if deepest.depth == 0 {
            let longest = groups.map(\.count).max() ?? 0
            if longest == 0 {
                deepest = .noCardNumber
            } else if longest < minimumNumberLength || longest > maximumNumberLength {
                deepest = .numberWrongLength(longest)
            } else if requireLuhn, !groups.contains(where: {
                $0.count >= minimumNumberLength && $0.count <= maximumNumberLength && Luhn.isValid($0)
            }) {
                deepest = .failsChecksum
            } else {
                deepest = .notEnoughFields(max(groups.count, 1))
            }
        }
        return .issue(deepest)
    }

    /// Builds a card from ordered fields: number, then expiry, then CVV.
    private static func build(from parts: [String], requireLuhn: Bool = true) -> Outcome {
        let number = parts[0].filter(\.isNumber)
        guard number.count >= minimumNumberLength, number.count <= maximumNumberLength else {
            return .issue(number.isEmpty ? .noCardNumber : .numberWrongLength(number.count))
        }
        if requireLuhn, !Luhn.isValid(number) {
            return .issue(.failsChecksum)
        }

        var reading: ExpiryParser.Reading?
        var cvv = ""
        var expiryField = parts[1]

        if parts.count >= 4 {
            if let single = expiryFromOneField(parts[1]) {
                // A whole expiry in one field, the code next, a spare column after.
                reading = single
                cvv = parts[2].filter(\.isNumber)
            } else if let pair = ExpiryParser.resolve(first: parts[1], second: parts[2]) {
                reading = pair
                expiryField = parts[1] + "/" + parts[2]
                cvv = parts[3].filter(\.isNumber)
            }
        } else {
            // Three fields: number, a combined expiry, then the CVV. Common when a
            // sheet keeps the expiry in one cell.
            reading = expiryFromOneField(parts[1])
            cvv = parts[2].filter(\.isNumber)
        }

        guard let expiry = reading else {
            return .issue(expiryIssue(for: expiryField, fieldCount: parts.count))
        }
        let brand = CardNumberRules.detectBrand(number)
        guard CardCVVRules.isValidDigits(cvv, brand: brand) else {
            return .issue(.cvvWrongLength(cvv.count))
        }

        return .card(ParsedCardLine(
            number: number,
            month: expiry.month,
            year: expiry.year,
            cvv: String(cvv.prefix(CardCVVRules.expectedLength(for: brand))),
            didReorderExpiry: expiry.didReorder
        ))
    }

    /// A whole expiry held in one field, such as `12/28`, `27-12` or `1228`.
    ///
    /// A bare three-digit value is refused even though it reads as an expiry
    /// elsewhere: on a card line that is almost always the security code.
    private static func expiryFromOneField(_ field: String) -> ExpiryParser.Reading? {
        if hasDateSeparator(field) {
            return ExpiryParser.resolveCombined(field)
        }
        let digits = field.filter(\.isNumber)
        guard digits.count == 4 || digits.count == 6 else { return nil }
        return ExpiryParser.resolveCombined(digits)
    }

    /// Names what went wrong when no expiry could be read from a field.
    private static func expiryIssue(for field: String, fieldCount: Int) -> CardLineIssue {
        let digits = field.filter(\.isNumber)
        if digits.isEmpty {
            return fieldCount >= 4 ? .noExpiry : .notEnoughFields(fieldCount)
        }
        return .monthOutOfRange(field.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func hasDateSeparator(_ value: String) -> Bool {
        value.contains("/") || value.contains("-") || value.contains(".")
    }

    // MARK: - Reading a line as prose

    /// A run of digits and where it sits in the line.
    private struct DigitRun {
        let digits: String
        let start: Int
        let end: Int
    }

    /// Reads a line that no ordered split could handle.
    ///
    /// Real pastes are messier than a column layout: the number arrives in groups
    /// of four, the code sometimes comes before the expiry, and either can be
    /// introduced by a label. This finds the card number first, then reads what is
    /// left as labelled or loose values, so the order stops mattering.
    private static func salvage(from line: String, requireLuhn: Bool = true) -> Outcome {
        let characters = Array(line)
        let runs = digitRuns(in: characters)
        guard let number = numberCandidate(in: characters, runs: runs, requireLuhn: requireLuhn) else {
            let longest = runs.map(\.digits.count).max() ?? 0
            if longest == 0 { return .issue(.noCardNumber) }
            if requireLuhn, numberCandidate(in: characters, runs: runs, requireLuhn: false) != nil {
                return .issue(.failsChecksum)
            }
            return .issue(.numberWrongLength(longest))
        }

        let afterNumber = String(characters[number.end...])
        let beforeNumber = String(characters[0..<number.start])
        // Read tokens after the card number first so a leading `"Order: 1001"`
        // prefix before the card number never outranks the real CVV after it.
        let remainder = afterNumber + " | " + beforeNumber

        let fields = readFields(in: remainder)
        guard let expiry = fields.expiry else {
            if fields.cvv.isEmpty, fields.rejectedExpiry.isEmpty {
                return .issue(.notEnoughFields(1 + fields.valueCount))
            }
            if !fields.rejectedExpiry.isEmpty {
                return .issue(.monthOutOfRange(fields.rejectedExpiry))
            }
            return .issue(.noExpiry)
        }
        let brand = CardNumberRules.detectBrand(number.digits)
        guard CardCVVRules.isValidDigits(fields.cvv, brand: brand) else {
            return .issue(.cvvWrongLength(fields.cvv.count))
        }

        return .card(ParsedCardLine(
            number: number.digits,
            month: expiry.month,
            year: expiry.year,
            cvv: fields.cvv,
            didReorderExpiry: expiry.didReorder
        ))
    }

    /// Every run of digits in a line, with the offsets it covers.
    private static func digitRuns(in characters: [Character]) -> [DigitRun] {
        var runs: [DigitRun] = []
        var current = ""
        var start = 0
        for (index, character) in characters.enumerated() {
            if character.isNumber {
                if current.isEmpty { start = index }
                current.append(character)
            } else if !current.isEmpty {
                runs.append(DigitRun(digits: current, start: start, end: index))
                current = ""
            }
        }
        if !current.isEmpty {
            runs.append(DigitRun(digits: current, start: start, end: characters.count))
        }
        return runs
    }

    /// True when only the punctuation people put inside a card number lies between.
    private static func isSoftGap(_ characters: [Character], from: Int, to: Int) -> Bool {
        guard from < to else { return true }
        for index in from..<to {
            let character = characters[index]
            let isSoft = character == " " || character == "-"
                || character == "\u{2013}" || character == "\u{00A0}"
            if !isSoft { return false }
        }
        return true
    }

    /// The best card number on a line, joining the groups a number is typed in.
    ///
    /// Several joins are possible once the code or the expiry sits beside the
    /// number, so candidates are ranked rather than taken in order: one that passes
    /// the checksum wins outright, then one of a real card length.
    private static func numberCandidate(
        in characters: [Character],
        runs: [DigitRun],
        requireLuhn: Bool = true
    ) -> DigitRun? {
        var best: DigitRun?
        var bestScore = 0

        for startIndex in runs.indices {
            var digits = ""
            var index = startIndex
            while index < runs.count {
                let run = runs[index]
                if index > startIndex {
                    guard run.digits.count >= 2, runs[startIndex].digits.count >= 2 else { break }
                    guard isSoftGap(characters, from: runs[index - 1].end, to: run.start) else { break }
                }
                digits += run.digits
                if digits.count > maximumNumberLength { break }
                if digits.count >= minimumNumberLength {
                    if !requireLuhn || Luhn.isValid(digits) {
                        let candidateScore = numberScore(digits)
                        if candidateScore > bestScore {
                            bestScore = candidateScore
                            best = DigitRun(digits: digits, start: runs[startIndex].start, end: run.end)
                        }
                    }
                }
                index += 1
            }
        }
        return best
    }

    /// How much a run of digits looks like a card number rather than a coincidence.
    private static func numberScore(_ digits: String) -> Int {
        var score = 0
        if Luhn.isValid(digits) { score += 1000 }
        switch digits.count {
        case 15, 16: score += 500
        case 13, 14, 19: score += 400
        default: score += 300
        }
        return score + digits.count
    }

    /// What a label introduces.
    private enum FieldLabel {
        case cvv
        case expiry
        case ignored
    }

    private enum LineToken {
        case label(FieldLabel)
        case word
        case value(String)
    }

    /// The expiry and code found in whatever is left once the number is cut out.
    private struct LooseFields {
        var expiry: ExpiryParser.Reading?
        var cvv: String = ""
        var valueCount: Int = 0
        /// A value shaped like an expiry that could not be read as one.
        var rejectedExpiry: String = ""
    }

    private static func readFields(in text: String) -> LooseFields {
        let tokens = tokenize(text)
        var labelledExpiry = ""
        var labelledCVV = ""
        var loose: [String] = []
        var pending: FieldLabel?

        for token in tokens {
            switch token {
            case .label(let label):
                pending = label
            case .word:
                pending = nil
            case .value(let raw):
                if pending == .ignored {
                    pending = nil
                    continue
                }
                if pending == .cvv, labelledCVV.isEmpty {
                    labelledCVV = raw.filter(\.isNumber)
                } else if pending == .expiry, labelledExpiry.isEmpty {
                    labelledExpiry = raw
                } else {
                    loose.append(raw)
                }
                pending = nil
            }
        }

        var fields = LooseFields()
        fields.valueCount = loose.count
        if !labelledExpiry.isEmpty { fields.valueCount += 1 }
        if !labelledCVV.isEmpty { fields.valueCount += 1 }

        if !labelledExpiry.isEmpty {
            fields.expiry = expiryFromOneField(labelledExpiry)
            if fields.expiry == nil, !loose.isEmpty,
               let paired = ExpiryParser.resolve(first: labelledExpiry, second: loose[0]) {
                // A labelled expiry split across two values, as in `exp: 12 28`.
                fields.expiry = paired
                loose.removeFirst()
            }
            if fields.expiry == nil { fields.rejectedExpiry = labelledExpiry }
        }

        if fields.expiry == nil {
            var index = 0
            while index < loose.count {
                if let single = expiryFromOneField(loose[index]) {
                    fields.expiry = single
                    loose.remove(at: index)
                    break
                }
                if index + 1 < loose.count,
                   let paired = expiryFromPair(loose[index], loose[index + 1]) {
                    fields.expiry = paired
                    loose.removeSubrange(index...(index + 1))
                    break
                }
                if hasDateSeparator(loose[index]), fields.rejectedExpiry.isEmpty {
                    fields.rejectedExpiry = loose[index]
                }
                index += 1
            }
        }

        fields.cvv = labelledCVV
        if fields.cvv.isEmpty {
            for value in loose {
                let digits = value.filter(\.isNumber)
                guard digits.count == value.count, digits.count >= 3, digits.count <= 4 else { continue }
                fields.cvv = digits
                break
            }
        }
        return fields
    }

    /// Two neighbouring values read as a month and a year.
    private static func expiryFromPair(_ first: String, _ second: String) -> ExpiryParser.Reading? {
        let leading = first.filter(\.isNumber)
        let trailing = second.filter(\.isNumber)
        guard leading.count == first.count, trailing.count == second.count else { return nil }
        guard !leading.isEmpty, !trailing.isEmpty else { return nil }
        guard leading.count <= 4, trailing.count <= 4 else { return nil }
        // Three digits is a security code, never half an expiry.
        guard leading.count != 3, trailing.count != 3 else { return nil }
        guard leading.count <= 2 || trailing.count <= 2 else { return nil }
        return ExpiryParser.resolve(first: leading, second: trailing)
    }

    /// Splits a line into labels, words and values.
    private static func tokenize(_ text: String) -> [LineToken] {
        var tokens: [LineToken] = []
        var word = ""
        var value = ""

        func flushWord() {
            guard !word.isEmpty else { return }
            tokens.append(classify(word))
            word = ""
        }
        func flushValue() {
            guard !value.isEmpty else { return }
            if value.contains(where: \.isNumber) { tokens.append(.value(value)) }
            value = ""
        }

        for character in text {
            if character.isLetter {
                flushValue()
                word.append(character)
            } else if character.isNumber {
                flushWord()
                value.append(character)
            } else if character == "/" || character == "-" || character == "." {
                // Punctuation belongs to a value only when it sits inside one.
                if value.isEmpty { flushWord() } else { value.append(character) }
            } else {
                flushWord()
                flushValue()
            }
        }
        flushWord()
        flushValue()
        return tokens
    }

    /// Recognises the words people put in front of an expiry or a security code.
    private static func classify(_ word: String) -> LineToken {
        let key = word.lowercased()
        if key.hasPrefix("cvv") || key.hasPrefix("cvc") || key.hasPrefix("csc")
            || key.hasPrefix("cvn") || key.hasPrefix("cid") || key.hasPrefix("sec")
            || key == "code" || key == "pin" {
            return .label(.cvv)
        }
        if key.hasPrefix("exp") || key.hasPrefix("valid") || key.hasPrefix("thru")
            || key == "date" || key == "mm" || key == "mmyy" || key == "mmyyyy" {
            return .label(.expiry)
        }
        if key == "order" || key == "orderid" || key == "orderno" || key == "ordernumber"
            || key == "ref" || key == "reference" || key == "invoice" || key == "batch" {
            return .label(.ignored)
        }
        return .word
    }

    /// The longest unbroken run of digits anywhere in a line.
    static func longestDigitRun(in text: String) -> Int {
        digitGroups(in: text).map(\.count).max() ?? 0
    }

    private static func digitGroups(in line: String) -> [String] {
        var groups: [String] = []
        var current = ""
        for character in line {
            if character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                groups.append(current)
                current = ""
            }
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

}
