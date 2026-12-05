import Foundation

/// Single source of truth for PAN length, Luhn, and brand detection.
///
/// Spreadsheet import, paste, and OCR all call through here so the same number
/// cannot be accepted on one path and rejected on another.
nonisolated enum CardNumberRules {
    static let minimumDigits = 13
    static let maximumDigits = 19

    /// Digits only, length in range, and Luhn-valid.
    static func isValidPAN(_ number: String) -> Bool {
        let digits = number.filter(\.isNumber)
        guard digits.count >= minimumDigits, digits.count <= maximumDigits else { return false }
        return Luhn.isValid(digits)
    }

    /// Length check only (no Luhn) — used when a path still wants to stage a
    /// flagged card for review.
    static func isPlausibleLength(_ number: String) -> Bool {
        let count = number.filter(\.isNumber).count
        return count >= minimumDigits && count <= maximumDigits
    }

    /// Brand from BIN prefix. Mastercard uses the real 51–55 and 2221–2720 ranges
    /// rather than a bare `"2"` prefix, which mis-labelled many unrelated BINs.
    static func detectBrand(_ number: String) -> CardBrand {
        let n = number.filter(\.isNumber)
        if n.hasPrefix("4") { return .visa }
        if n.hasPrefix("34") || n.hasPrefix("37") { return .amex }
        if n.hasPrefix("35") { return .jcb }
        if n.hasPrefix("36") || n.hasPrefix("38")
            || n.hasPrefix("300") || n.hasPrefix("301") || n.hasPrefix("302")
            || n.hasPrefix("303") || n.hasPrefix("304") || n.hasPrefix("305") {
            return .dinersClub
        }
        if n.hasPrefix("6011") || n.hasPrefix("65")
            || n.hasPrefix("644") || n.hasPrefix("645") || n.hasPrefix("646")
            || n.hasPrefix("647") || n.hasPrefix("648") || n.hasPrefix("649") {
            return .discover
        }
        if n.hasPrefix("62") { return .unionPay }
        if isMastercardBIN(n) { return .mastercard }
        return .unknown
    }

    private static func isMastercardBIN(_ n: String) -> Bool {
        if n.hasPrefix("5") {
            guard let firstTwo = Int(n.prefix(2)) else { return false }
            return (51...55).contains(firstTwo)
        }
        guard n.count >= 4, let firstFour = Int(n.prefix(4)) else { return false }
        return (2221...2720).contains(firstFour)
    }
}
