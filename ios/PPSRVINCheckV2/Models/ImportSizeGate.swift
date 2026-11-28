import Foundation

/// Which end of a spreadsheet holds the newest rows.
///
/// Exists because the size gate used to assume one answer. "Latest 500" took the
/// bottom 500 rows on the reasoning that a log grows downward — true of an export
/// that appends, and exactly backwards for one that inserts at the top. There is
/// no way to tell from the file alone which kind you have, so the app guesses,
/// shows its working, and lets the answer be changed.
nonisolated enum ImportFileEnd: String, Sendable, Hashable, CaseIterable, Identifiable {
    /// Newest first: row one is the most recent card.
    case top
    /// Newest last: the file appends, so the final row is the most recent card.
    case bottom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .top: "Top of the file"
        case .bottom: "Bottom of the file"
        }
    }

    var icon: String {
        switch self {
        case .top: "arrow.up.to.line"
        case .bottom: "arrow.down.to.line"
        }
    }

    /// One plain sentence for whichever end is selected.
    var detail: String {
        switch self {
        case .top: "The newest cards are at the top, so the window starts at row one."
        case .bottom: "The file appends, so the newest cards are the last rows."
        }
    }

    var opposite: ImportFileEnd { self == .top ? .bottom : .top }
}

/// Where the chosen end is remembered between imports.
///
/// Remembered rather than asked every time: the shape of a person's export does
/// not change from one file to the next, and being made to re-answer a question
/// whose answer never changes is how a gate turns into a nuisance.
nonisolated enum ImportFileEndStore {
    private static let key = "import_file_end_v1"

    /// The end chosen last time, or the bottom for an install that has never said.
    ///
    /// Bottom is the default only because it is what every build before this one
    /// did; the first import that disagrees writes the other answer and keeps it.
    static func load() -> ImportFileEnd {
        guard let raw = UserDefaults.standard.string(forKey: key) else { return .bottom }
        return ImportFileEnd(rawValue: raw) ?? .bottom
    }

    static func save(_ end: ImportFileEnd) {
        UserDefaults.standard.set(end.rawValue, forKey: key)
    }
}

/// How much of an oversized spreadsheet the user wants to bring in.
///
/// Exists because "import the file" stops being one decision somewhere around a
/// few thousand rows. A five-thousand-row export is usually a running log with
/// the useful part at one end, and reading all of it costs a long parse, a
/// review screen nobody can scroll and a queue full of cards that were checked
/// last month. So the app asks first, rather than deciding for you either way.
nonisolated enum ImportSizeChoice: Sendable, Hashable, Identifiable {
    /// Everything the file holds, after any exclusions.
    case all
    /// The newest `count` cards, taken from whichever end holds the newest.
    case latest(Int)

    var id: String {
        switch self {
        case .all: "all"
        case .latest(let count): "latest-\(count)"
        }
    }

    /// How many cards this choice keeps out of `available`.
    func keeps(from available: Int) -> Int {
        switch self {
        case .all: available
        case .latest(let count): min(count, available)
        }
    }

    var icon: String {
        switch self {
        case .all: "tray.full"
        case .latest(500): "square.stack.3d.down.right"
        case .latest: "clock.arrow.circlepath"
        }
    }
}

/// One card in the chosen window, drawn so the window can be recognised.
///
/// The whole number, grouped, with its expiry. It used to be four digits behind
/// dots, which made the one job this has — letting you confirm you are looking
/// at the right end of your own file before reading five thousand rows — harder
/// than reading the spreadsheet itself.
nonisolated struct ImportRowPreview: Sendable, Equatable {
    /// One-based row number in the source, matching what the review screen shows.
    let sourceRow: Int
    /// The card number as it appears in the file, digits only.
    let number: String
    let expiry: String

    /// The last four, for the slots too tight for a whole number.
    var lastFour: String { CardDigits.lastFour(number) }

    var label: String {
        let shown = CardDigits.grouped(number)
        return expiry.isEmpty ? shown : "\(shown)  ·  \(expiry)"
    }
}

/// What one choice would actually take, described before anything is read.
nonisolated struct ImportWindow: Sendable, Equatable {
    let cardCount: Int
    /// One-based source row numbers of the first and last card in the window.
    let firstSourceRow: Int
    let lastSourceRow: Int
    /// The last data row in the sheet, so the window can be placed in the file.
    let finalSourceRow: Int
    let firstCard: ImportRowPreview?
    let lastCard: ImportRowPreview?

    /// "rows 2 to 501 of 5,000" — unambiguous about which slice is being taken.
    var rowRangeDescription: String {
        "rows \(firstSourceRow.formatted()) to \(lastSourceRow.formatted()) of \(finalSourceRow.formatted())"
    }
}

/// A cheap first pass over a spreadsheet, made before anything is really read.
///
/// The expensive parse normalises addresses, resolves states, repairs check
/// digits and raises flags on every row. None of that is needed to answer *how
/// many cards are in here and how many are new*, and asking that question first
/// is the whole point of the size gate: the answer decides how much of the
/// expensive work is worth doing at all.
nonisolated struct ImportSizeScan: Sendable, Equatable {
    /// Rows below the header that held anything at all.
    var populatedRows: Int = 0
    /// Rows that held something the length of a card number.
    var cardRows: Int = 0
    /// Rows whose number is already in the saved list.
    var alreadySaved: Int = 0
    /// Rows whose number is saved *and* was already marked dead.
    var alreadyFailed: Int = 0
    /// Rows repeating a number that appears elsewhere in the same file.
    var repeatedInFile: Int = 0
    /// Row positions that survive the exclusions, in file order.
    ///
    /// Positions into the data rows, so the reader can skip everything else
    /// without renumbering the rows it does read — a source row number that no
    /// longer points at the right line in the original file is worse than useless.
    var eligibleRows: [Int] = []
    /// Every card row's position, ignoring exclusions.
    var allCardRows: [Int] = []
    /// Rows left out because their brand is turned off in Settings.
    var excludedJCB: Int = 0
    var excludedDiscover: Int = 0
    /// Rows whose expiry has already passed.
    var expired: Int = 0

    /// The end this scan was taken for. Windows and duplicate resolution both
    /// depend on it, so it travels with the numbers rather than beside them.
    var fileEnd: ImportFileEnd = .bottom

    /// The end the file's own dates point at, when it has a date column at all.
    ///
    /// Nil when there is nothing to read it from, which is the common case: a
    /// card export is usually numbers and expiries and nothing else. Only ever a
    /// suggestion — the file is not authoritative about its own ordering.
    var datedEnd: ImportFileEnd?

    /// Where the header sat, so a position can be turned back into a row number.
    var headerRowIndex: Int?
    /// How many data rows the sheet holds, header excluded.
    var dataRowCount: Int = 0

    /// Landmarks for the rows worth naming, keyed by position.
    ///
    /// Only the ends of each candidate window are ever drawn, but which rows
    /// those are depends on choices made after the scan, so every card row keeps
    /// a four-digit landmark. Small enough to be free at five thousand rows.
    var previews: [Int: ImportRowPreview] = [:]

    /// Cards left out by the import rules: JCB, Discover and expired.
    ///
    /// Counted alongside `excludedCards` but kept separate so the breakdown can
    /// say *which* rule did it — a count alone would send the user looking for
    /// a card that was excluded for an entirely different reason.
    var excludedByRules: Int { excludedJCB + excludedDiscover + expired }

    /// Cards left once the exclusions are applied.
    var newCards: Int { eligibleRows.count }

    /// Cards dropped by the exclusions.
    var excludedCards: Int { max(0, cardRows - newCards) }

    /// True when this file is big enough to be worth asking about.
    var needsGate: Bool { cardRows > ImportSizeScan.gateThreshold }

    /// Above this many cards, the app asks before reading the lot.
    static let gateThreshold = 500

    /// Turns a position among the data rows into the row number a person sees.
    func sourceRow(for offset: Int) -> Int {
        headerRowIndex.map { $0 + offset + 2 } ?? (offset + 1)
    }

    /// The choices worth offering for a file this size.
    ///
    /// A "latest 1,500" button on a 700-row file would be the same button as
    /// "all", which is how a screen full of options ends up meaning nothing.
    func choices(excludingKnown: Bool) -> [ImportSizeChoice] {
        let available = excludingKnown ? newCards : cardRows
        var options: [ImportSizeChoice] = [.all]
        for step in [500, 1000, 1500] where available > step {
            options.append(.latest(step))
        }
        return options
    }

    /// The positions one choice keeps, in file order.
    ///
    /// Taken from whichever end `fileEnd` says is newest. That is the whole fix:
    /// the window used to be the file's last N rows unconditionally, which on a
    /// newest-first export is precisely the oldest N.
    func windowRows(for choice: ImportSizeChoice, excludingKnown: Bool) -> [Int] {
        let pool = excludingKnown ? eligibleRows : allCardRows
        switch choice {
        case .all:
            return pool
        case .latest(let count):
            guard pool.count > count else { return pool }
            return fileEnd == .top ? Array(pool.prefix(count)) : Array(pool.suffix(count))
        }
    }

    /// The rows to actually read, for one choice.
    ///
    /// Unreadable rows are kept when they sit inside the window that was chosen,
    /// so narrowing the file does not quietly hide the rows that need fixing —
    /// but a row from four thousand lines outside the window is not dragged in.
    func rows(for choice: ImportSizeChoice, excludingKnown: Bool) -> Set<Int>? {
        switch choice {
        case .all where !excludingKnown:
            // Nothing to filter: the reader takes the file as it stands.
            return nil
        case .latest(let count) where !excludingKnown:
            let pool = allCardRows
            guard pool.count > count else { return nil }
            return Set(windowRows(for: choice, excludingKnown: false))
        default:
            return Set(windowRows(for: choice, excludingKnown: excludingKnown))
        }
    }

    /// The first row of the window a choice keeps, for reporting.
    func windowStart(for choice: ImportSizeChoice, excludingKnown: Bool) -> Int? {
        windowRows(for: choice, excludingKnown: excludingKnown).first
    }

    /// What a choice would take, named well enough to be recognised on sight.
    ///
    /// The point of drawing the first and last card is that a wrong end is
    /// obvious *before* the expensive read rather than after it: a window that
    /// starts at row 4,501 on a file whose newest rows are at the top is a
    /// mistake you can see, where "the latest 500" reads as correct either way.
    func window(for choice: ImportSizeChoice, excludingKnown: Bool) -> ImportWindow? {
        let rows = windowRows(for: choice, excludingKnown: excludingKnown)
        guard let first = rows.first, let last = rows.last else { return nil }
        return ImportWindow(
            cardCount: rows.count,
            firstSourceRow: sourceRow(for: first),
            lastSourceRow: sourceRow(for: last),
            finalSourceRow: sourceRow(for: max(0, dataRowCount - 1)),
            firstCard: previews[first],
            lastCard: previews[last]
        )
    }
}
