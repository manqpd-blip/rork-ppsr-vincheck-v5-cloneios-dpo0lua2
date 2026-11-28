import Foundation

/// Tidies money values without ever routing them through binary floating point.
///
/// The same reasoning as `NumericText` applies: these figures come out of
/// spreadsheets that have already mangled numbers once, so every transformation
/// here works on characters. A price is stored as the digits the user typed and
/// only formatted at the point of display.
nonisolated enum PriceText {
    /// Strips currency symbols, thousands separators and stray text.
    ///
    /// Keeps at most one decimal point and at most two digits after it, which is
    /// what makes this safe to run on every keystroke while typing.
    static func sanitize(_ raw: String) -> String {
        let parts = split(raw)
        let fraction = String(parts.fraction.prefix(2))
        guard !parts.whole.isEmpty || !fraction.isEmpty else { return "" }
        let head = parts.whole.isEmpty ? "0" : parts.whole
        return fraction.isEmpty ? head : head + "." + fraction
    }

    /// How many digits were actually written after the decimal separator.
    ///
    /// `sanitize` keeps at most two and silently drops the rest, so "10.005"
    /// tidies into "10.00". That is the right thing to do while somebody is
    /// typing and the wrong thing to do before sending money, because the
    /// tidied figure is no longer the figure that was asked for. This is the
    /// only way to tell the two apart.
    static func writtenFractionDigits(_ raw: String) -> Int {
        split(raw).fraction.count
    }

    /// The whole and fractional digits of a written figure, keeping every
    /// fractional digit so callers can decide whether to truncate or object.
    private static func split(_ raw: String) -> (whole: String, fraction: String) {
        var seenSeparator = false
        var whole = ""
        var fraction = ""

        for character in raw {
            if character.isNumber {
                if seenSeparator {
                    fraction.append(character)
                } else {
                    whole.append(character)
                }
            } else if character == "." || character == "," {
                // A comma is a thousands separator in these exports far more often
                // than a decimal comma, so it only counts as a separator when no
                // point has appeared and exactly two digits follow it.
                if character == "," && !looksLikeDecimalComma(raw, from: character) { continue }
                guard !seenSeparator else { continue }
                seenSeparator = true
            }
        }

        while whole.count > 1 && whole.hasPrefix("0") {
            whole.removeFirst()
        }
        return (whole, fraction)
    }

    /// Two-decimal display text, or an empty string when there is no number.
    static func display(_ raw: String) -> String {
        guard let parts = twoDecimals(raw) else { return "" }
        return grouped(parts.whole) + "." + parts.fraction
    }

    /// Two-decimal text without thousands separators: the form money is stored
    /// and sent in. `display` is for reading, this is for keeping.
    static func plain(_ raw: String) -> String {
        guard let parts = twoDecimals(raw) else { return "" }
        return parts.whole + "." + parts.fraction
    }

    /// A tidied figure padded to exactly two decimal places, or `nil` when
    /// there is no number in the text at all.
    private static func twoDecimals(_ raw: String) -> (whole: String, fraction: String)? {
        let value = sanitize(raw)
        guard !value.isEmpty else { return nil }

        let parts = value.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let whole = String(parts.first ?? "0")
        let fraction = parts.count > 1 ? String(parts[1]) : ""
        let padded = fraction.isEmpty ? "00" : fraction.count == 1 ? fraction + "0" : fraction
        return (whole, padded)
    }

    /// Inserts thousands separators into a run of digits.
    private static func grouped(_ digits: String) -> String {
        guard digits.count > 3 else { return digits }
        var result = ""
        for (offset, character) in digits.reversed().enumerated() {
            if offset > 0 && offset % 3 == 0 { result.append(",") }
            result.append(character)
        }
        return String(result.reversed())
    }

    /// True when a comma in this string is acting as a decimal point.
    private static func looksLikeDecimalComma(_ raw: String, from character: Character) -> Bool {
        guard let index = raw.lastIndex(of: character) else { return false }
        let tail = raw[raw.index(after: index)...].filter(\.isNumber)
        let hasPoint = raw.contains(".")
        return !hasPoint && tail.count == 2 && raw.filter { $0 == "," }.count == 1
    }
}
