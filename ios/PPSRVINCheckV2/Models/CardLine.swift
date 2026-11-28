import Foundation

/// One of the three cells a card line can be split into.
nonisolated enum CardLineColumn: String, CaseIterable, Sendable, Hashable {
    case number
    case expiry
    case code

    var label: String {
        switch self {
        case .number: "Number"
        case .expiry: "Expiry"
        case .code: "Code"
        }
    }
}

/// A card line broken into its three parts for per-cell copying.
///
/// Derived from the line's text rather than read off the card, so the split can
/// never present something the exported line does not actually say.
nonisolated struct CardLineColumns: Sendable, Hashable {
    let number: String
    /// Always `MM/YY`, regardless of how the source line spelled it.
    let expiry: String
    let code: String

    func value(for column: CardLineColumn) -> String {
        switch column {
        case .number: number
        case .expiry: expiry
        case .code: code
        }
    }
}

/// One row of the one-tap list.
///
/// `text` is the whole point: it is `TestCard.pipeFormat` verbatim, the same string
/// `exportWorkingCards()` writes. Nothing here reformats it, so a line copied out of
/// this list and a line copied out of the export are the same bytes.
nonisolated struct CardLine: Identifiable, Sendable, Equatable {
    /// The owning card's id, so marks and selection survive the list regenerating.
    let id: String
    let text: String
    let brand: CardBrand
    /// When this card last reached a verdict, used by the Newest Pass order.
    let lastPassedAt: Date?
    /// Optional imported price, shown only when the user asked for it.
    let payPrice: String
    /// The three cells, or `nil` when the line cannot be split cleanly.
    let columns: CardLineColumns?

    init(id: String, text: String, brand: CardBrand, lastPassedAt: Date?, payPrice: String = "") {
        self.id = id
        self.text = text
        self.brand = brand
        self.lastPassedAt = lastPassedAt
        self.payPrice = payPrice
        self.columns = CardLineParser.columns(in: text)
    }

    /// True when this line can offer per-cell copying.
    var isSplittable: Bool { columns != nil }
}

extension CardLine {
    /// Built from a working card.
    ///
    /// Main-actor isolated because `TestCard` is live app state; the line itself is
    /// plain data, which is what lets the list sort and filter it freely.
    @MainActor
    init(card: TestCard) {
        self.init(
            id: card.id,
            text: card.pipeFormat,
            brand: card.brand,
            lastPassedAt: card.lastTestedAt,
            payPrice: card.billing?.payPrice ?? ""
        )
    }
}

/// Splitting a card line into number, expiry and code.
///
/// **No masking lives here any more.** This file used to own three separate ways of
/// hiding a card — a masked number, a masked line and a visibility switch — and every
/// one of them existed to protect the user from data the user already owns and had
/// explicitly asked to see. They are gone. A card in this app is shown in full on
/// every surface and read aloud in full when asked; the only rule left is that a
/// line the parser cannot read is not published, because half-parsed text is a bug
/// rather than a card.
///
/// Every member is `nonisolated`: this is pure string work with no app state in it,
/// called from `CardLine`'s own nonisolated initialiser and from background
/// reading passes. Default main-actor isolation would strand all of it.
///
/// An extension on the parser declared in `CardLineReading.swift` rather than a type
/// of its own: both halves answer "what does this line say", and callers (including
/// the tests) reach for a single `CardLineParser`.
///
/// Deliberately strict: every token has to be consumed and land somewhere
/// recognisable, otherwise the whole split is refused and the row stays full width.
/// A half-parsed line would be worse than an unparsed one here, because the user
/// would tap a cell and copy something silently truncated.
nonisolated extension CardLineParser {
    /// Card number lengths this app is willing to treat as a number.
    ///
    /// Matches the range the importer itself accepts, so a line the app was happy
    /// to store is a line this list can split.
    static let numberLengths: ClosedRange<Int> = 13...19

    /// Security code lengths, four first because Amex is the special case.
    static let codeLengths: Set<Int> = [4, 3]

    /// The separators a *already-formatted* line may use, as a character set.
    ///
    /// Named apart from the paste reader's own `separators` list, which is far more
    /// permissive because it faces arbitrary clipboard text rather than lines this
    /// app wrote itself.
    private static let columnSeparators = CharacterSet(charactersIn: "|/ \t")

    /// Trailing digits a human recognises a card by, for compact labels.
    ///
    /// Kept for the tight places where four digits is all that fits — a sliver of
    /// the collapsed island, a one-line row label. It is a *space* decision now,
    /// not a privacy one, and nothing in the app hides the other twelve.
    static let recognisableSuffixLength: Int = 4

    static func columns(in line: String) -> CardLineColumns? {
        let tokens = line
            .components(separatedBy: columnSeparators)
            .filter { !$0.isEmpty }

        // Digits only. A line carrying a name or a price is not a card line.
        guard tokens.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return nil }
        guard let number = tokens.first, numberLengths.contains(number.count) else { return nil }

        let rest = Array(tokens.dropFirst())
        switch rest.count {
        case 2:
            // number, MMYY, code
            guard rest[0].count == 4 else { return nil }
            return assemble(
                number: number,
                month: String(rest[0].prefix(2)),
                year: String(rest[0].suffix(2)),
                code: rest[1]
            )
        case 3:
            // number, MM, YY, code — the shape `pipeFormat` writes.
            return assemble(number: number, month: rest[0], year: rest[1], code: rest[2])
        default:
            return nil
        }
    }

    /// A whole line as every surface in this app now shows it: in full.
    ///
    /// Still routed through the parser rather than passed along verbatim, for the
    /// one reason that was never about privacy: a line this app cannot read is a
    /// line it should not publish. Half-parsed text on a pill reads as a bug, so an
    /// unrecognised line produces nothing at all.
    static func line(_ line: String) -> String {
        guard let columns = columns(in: line) else { return "" }
        let expiry = columns.expiry.split(separator: "/")
        guard expiry.count == 2 else { return "" }
        return [
            columns.number,
            String(expiry[0]),
            String(expiry[1]),
            columns.code
        ].joined(separator: "|")
    }

    /// Brand and last four, for labels with room for nothing else.
    ///
    /// A space decision, not a privacy one — see `recognisableSuffixLength`.
    static func shortLabel(_ number: String) -> String {
        String(number.suffix(recognisableSuffixLength))
    }

    private static func assemble(number: String, month: String, year: String, code: String) -> CardLineColumns? {
        guard let monthValue = Int(month), (1...12).contains(monthValue) else { return nil }
        guard year.count == 2 || year.count == 4 else { return nil }
        guard codeLengths.contains(code.count) else { return nil }

        let paddedMonth = String(format: "%02d", monthValue)
        return CardLineColumns(
            number: number,
            expiry: "\(paddedMonth)/\(String(year.suffix(2)))",
            code: code
        )
    }
}
