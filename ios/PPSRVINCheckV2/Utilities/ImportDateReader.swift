import Foundation

/// Reads a date out of a spreadsheet cell, for working out which way up a file is.
///
/// Deliberately separate from `ExpiryParser`, which exists to answer a different
/// question: an expiry is a two-part month and year that gets bent into shape,
/// where this wants a real point in time or nothing at all. Bending is exactly
/// what must not happen here — a misread date would flip the end of the file the
/// import takes, so anything ambiguous is better returned as nil.
nonisolated enum ImportDateReader {
    /// Formats tried in order, most explicit first.
    ///
    /// Day-first before month-first because the app's users are Australian and
    /// its exports are Australian. The pair is genuinely ambiguous for the first
    /// twelve days of a month, but both ends of a file are read with the same
    /// format, so a consistent misreading still compares correctly.
    private static let formats = [
        "yyyy-MM-dd'T'HH:mm:ssZ",
        "yyyy-MM-dd HH:mm:ss",
        "yyyy-MM-dd HH:mm",
        "yyyy-MM-dd",
        "yyyy/MM/dd HH:mm:ss",
        "yyyy/MM/dd",
        "dd/MM/yyyy HH:mm:ss",
        "dd/MM/yyyy HH:mm",
        "dd/MM/yyyy",
        "dd-MM-yyyy",
        "dd.MM.yyyy",
        "MM/dd/yyyy HH:mm:ss",
        "MM/dd/yyyy",
    ]

    /// A UTC, non-localised formatter, so the same text reads the same way on
    /// every device. A user's region must not change which end of a file is read.
    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        return formatter
    }

    /// The date a cell holds, or nil when it holds anything else.
    static func date(from cell: SpreadsheetCell) -> Date? {
        // Excel's own typing beats any amount of string sniffing. The floor keeps
        // an `MM/YY` expiry — which Excel also marks as a date — from being read
        // as a day in 1900 and quietly deciding the file's direction.
        if cell.isDateFormatted, let serial = cell.numericValue, serial > 3_000 {
            return ExcelDate.date(fromSerial: serial)
        }
        return date(fromText: cell.text)
    }

    /// The date a plain string holds, or nil.
    static func date(fromText text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6, trimmed.count <= 40 else { return nil }
        // A bare number is a serial or nothing; a year alone says too little to
        // separate two ends of a file that were exported the same year.
        if let serial = Double(trimmed) {
            guard serial > 3_000, serial < 2_958_466 else { return nil }
            return ExcelDate.date(fromSerial: serial)
        }
        guard trimmed.contains("-") || trimmed.contains("/") || trimmed.contains(".") else { return nil }
        for format in formats {
            if let date = formatter(format).date(from: trimmed) { return date }
        }
        return nil
    }
}
