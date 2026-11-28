import Foundation

/// Recovers a card expiry from however the spreadsheet mangled it.
///
/// The hard case is Excel silently converting an expiry into a real date. Typing
/// `12/26` into a General cell makes Excel store 26 December of the *current*
/// year, so the expiry year ends up in the day component and the year component
/// is meaningless. Typing `12/2026` instead stores 1 December 2026, where the year
/// component is the real one. The two are told apart by the day.
nonisolated enum ExpiryParser {
    nonisolated struct Result: Sendable, Equatable {
        let month: String
        let year: String
        /// Set when a transformation was applied that the user should see.
        let note: String?
    }

    /// A month and year recovered from two values, and whether they were swapped.
    nonisolated struct Reading: Sendable, Equatable {
        let month: String
        let year: String
        /// True when the values arrived year first, as in `27/12` meaning December 2027.
        let didReorder: Bool

        var formatted: String { "\(month)/\(year)" }
    }

    /// Reads two values as a month and a year, in whichever order they arrived.
    ///
    /// Expiries are written backwards often enough that refusing them is the wrong
    /// answer: `27/12`, `26|10`, `2026/09` and `30|01` all mean a month and a year,
    /// and only one reading of each is possible. The rule is that a value above 12
    /// or of four digits can only be a year, so the other one must be the month.
    /// When both could be months the conventional month-first order is kept, since
    /// guessing there would be a coin toss.
    static func resolve(first: String, second: String) -> Reading? {
        let leading = first.filter(\.isNumber)
        let trailing = second.filter(\.isNumber)
        guard let leadingValue = Int(leading), let trailingValue = Int(trailing) else { return nil }

        let leadingIsYear = leading.count == 4
        let trailingIsYear = trailing.count == 4

        if leadingIsYear, !trailingIsYear {
            guard (1...12).contains(trailingValue) else { return nil }
            return Reading(month: pad(trailingValue), year: shortYear(from: leading), didReorder: true)
        }
        if trailingIsYear, !leadingIsYear {
            guard (1...12).contains(leadingValue) else { return nil }
            return Reading(month: pad(leadingValue), year: shortYear(from: trailing), didReorder: false)
        }

        let leadingCouldBeMonth = (1...12).contains(leadingValue)
        let trailingCouldBeMonth = (1...12).contains(trailingValue)

        if leadingCouldBeMonth, !trailingCouldBeMonth {
            return Reading(month: pad(leadingValue), year: shortYear(from: trailing), didReorder: false)
        }
        if trailingCouldBeMonth, !leadingCouldBeMonth {
            return Reading(month: pad(trailingValue), year: shortYear(from: leading), didReorder: true)
        }
        if leadingCouldBeMonth, trailingCouldBeMonth {
            return Reading(month: pad(leadingValue), year: shortYear(from: trailing), didReorder: false)
        }
        return nil
    }

    /// Reads a whole expiry held in one value, however it is punctuated.
    static func resolveCombined(_ text: String) -> Reading? {
        let separators: Set<Character> = ["/", "-", ".", "\\", " "]
        if text.contains(where: { separators.contains($0) }) {
            let parts = text
                .split(whereSeparator: { separators.contains($0) })
                .map { $0.filter(\.isNumber) }
                .filter { !$0.isEmpty }
            if parts.count >= 2 { return resolve(first: parts[0], second: parts[1]) }
            if parts.count == 1 { return resolveDigits(parts[0]) }
            return nil
        }
        return resolveDigits(text.filter(\.isNumber))
    }

    /// Splits an unpunctuated run of digits into a month and a year.
    private static func resolveDigits(_ digits: String) -> Reading? {
        switch digits.count {
        case 3:
            return resolve(first: String(digits.prefix(1)), second: String(digits.suffix(2)))
        case 4:
            return resolve(first: String(digits.prefix(2)), second: String(digits.suffix(2)))
        case 5:
            return resolve(first: String(digits.prefix(1)), second: String(digits.suffix(4)))
        case 6:
            if let reading = resolve(first: String(digits.prefix(2)), second: String(digits.suffix(4))) {
                return reading
            }
            return resolve(first: String(digits.prefix(4)), second: String(digits.suffix(2)))
        default:
            return nil
        }
    }

    /// The note shown when an expiry had to be turned around.
    static func reorderNote(_ reading: Reading, original: String) -> String? {
        guard reading.didReorder else { return nil }
        let trimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = trimmed.isEmpty ? "it" : "\u{201C}\(trimmed)\u{201D}"
        return "Expiry \(shown) was written year first, so it was read as \(reading.formatted)."
    }

    /// Parses an expiry from a single cell.
    static func parse(_ cell: SpreadsheetCell, referenceDate: Date = Date()) -> Result? {
        if cell.isDateFormatted, let serial = cell.numericValue {
            return parseDateSerial(serial, referenceDate: referenceDate)
        }
        return parseText(cell.text, referenceDate: referenceDate)
    }

    /// Combines separate month and year cells.
    ///
    /// The two columns are read in either order, because a sheet whose month and
    /// year headings are the wrong way round is far more common than a sheet with
    /// a month of 27 in it.
    static func parse(monthText: String, yearText: String) -> Result? {
        guard let reading = resolve(first: monthText, second: yearText) else { return nil }
        let note = reorderNote(reading, original: "\(monthText)/\(yearText)")
        return Result(month: reading.month, year: reading.year, note: note)
    }

    /// Reconstructs an expiry from an Excel date serial.
    private static func parseDateSerial(_ serial: Double, referenceDate: Date) -> Result? {
        guard let parts = ExcelDate.components(fromSerial: serial) else { return nil }
        // Which year it is *now* is a judgement about the present, so it is
        // made in the zone every other expiry judgement uses rather than in the
        // UTC calendar that reads the serial itself.
        let currentYear = CardExpiry.calendar.component(.year, from: referenceDate)
        let currentShortYear = currentYear % 100

        // `MM/YY` lands the expiry year in the day slot, with the year defaulted to
        // the current one. A day at or beyond the current short year is therefore
        // far more likely to be the intended expiry year than a real day.
        if parts.year == currentYear, parts.day >= currentShortYear, parts.day <= 99 {
            return Result(
                month: pad(parts.month),
                year: pad(parts.day),
                note: "Expiry rebuilt from a date cell Excel had converted"
            )
        }

        // Otherwise the year component is genuine, as with `MM/YYYY`.
        guard parts.year >= 2000 else { return nil }
        return Result(
            month: pad(parts.month),
            year: pad(parts.year % 100),
            note: "Expiry rebuilt from a date cell Excel had converted"
        )
    }

    /// Parses the textual forms an expiry arrives in.
    private static func parseText(_ raw: String, referenceDate: Date) -> Result? {
        let trimmed = TextSanitizer.clean(raw)
        guard !trimmed.isEmpty else { return nil }

        // An ISO timestamp appears when a date cell was stored as text.
        if trimmed.count >= 10, trimmed.prefix(4).allSatisfy(\.isNumber), trimmed.dropFirst(4).hasPrefix("-") {
            let pieces = trimmed.prefix(10).split(separator: "-")
            if pieces.count == 3, let year = Int(pieces[0]), let month = Int(pieces[1]),
               (1...12).contains(month) {
                return Result(month: pad(month), year: pad(year % 100), note: nil)
            }
        }

        guard let reading = resolveCombined(trimmed) else { return nil }
        return Result(
            month: reading.month,
            year: reading.year,
            note: reorderNote(reading, original: trimmed)
        )
    }

    /// Reduces a two- or four-digit year to two digits.
    private static func shortYear(from digits: String) -> String {
        if digits.count >= 4 {
            return String(digits.suffix(4).suffix(2))
        }
        if digits.count == 1 { return "0" + digits }
        return String(digits.suffix(2))
    }

    private static func pad(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}
