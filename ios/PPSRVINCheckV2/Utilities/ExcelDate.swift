import Foundation

/// Conversion between Excel's serial day numbers and real dates.
///
/// Excel counts days from 1 January 1900 but also believes 29 February 1900
/// existed, a bug inherited from Lotus 1-2-3 and kept for compatibility. Serials
/// above that phantom day are therefore one greater than a true day count, so the
/// epoch differs either side of serial 60.
nonisolated enum ExcelDate {
    /// Serial number of the phantom 29 February 1900.
    private static let phantomLeapDaySerial = 60
    /// Serial for 1 January 1970 under Excel's inflated count.
    private static let unixEpochSerial = 25569.0

    /// A UTC calendar, so a serial never shifts a day across a time-zone boundary.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }

    /// Converts an Excel serial into a `Date`, compensating for the 1900 bug.
    static func date(fromSerial serial: Double) -> Date? {
        guard serial > 0, serial < 2_958_466 else { return nil }
        // Serials at or below the phantom day are short by one relative to
        // everything above it, so the offset is reduced to compensate.
        let offset = serial < Double(phantomLeapDaySerial) ? unixEpochSerial - 1 : unixEpochSerial
        let seconds = (serial - offset) * 86_400
        return Date(timeIntervalSince1970: seconds)
    }

    /// Year, month and day of a serial, read in UTC.
    static func components(fromSerial serial: Double) -> (year: Int, month: Int, day: Int)? {
        guard let date = date(fromSerial: serial) else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        return (year, month, day)
    }

    /// Built-in number-format IDs that Excel reserves for dates and times.
    private static let builtInDateFormatIDs: Set<Int> = [
        14, 15, 16, 17, 18, 19, 20, 21, 22, 27, 30, 36, 45, 46, 47, 50, 57,
    ]

    /// True when a format ID represents a date or time.
    ///
    /// IDs below 164 are fixed by the spec. Anything higher is a custom format
    /// whose code has to be inspected for date tokens.
    static func isDateFormat(id: Int, customCode: String?) -> Bool {
        if builtInDateFormatIDs.contains(id) { return true }
        guard let code = customCode else { return false }
        return codeDescribesDate(code)
    }

    /// Detects date tokens in a custom format code.
    static func codeDescribesDate(_ code: String) -> Bool {
        var scanner = code.startIndex
        var insideQuotes = false
        var insideBrackets = false

        while scanner < code.endIndex {
            let character = code[scanner]
            switch character {
            case "\"":
                insideQuotes.toggle()
            case "[":
                insideBrackets = true
            case "]":
                insideBrackets = false
            case "y", "Y", "d", "D":
                // Literal text and colour/condition blocks are not format tokens,
                // so a "d" inside them says nothing about the value's type.
                if !insideQuotes && !insideBrackets { return true }
            case "m", "M":
                // "m" is minutes when it trails an hour token, but either way the
                // value is a date or time rather than a plain number.
                if !insideQuotes && !insideBrackets { return true }
            default:
                break
            }
            scanner = code.index(after: scanner)
        }
        return false
    }
}
