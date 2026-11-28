import Foundation

/// Digit-preserving text handling for values that must survive intact.
///
/// A card number cannot be routed through `Double` or `NSNumber` for formatting,
/// because doing so re-applies the very 15-significant-digit rounding this app
/// exists to undo. Every transformation here works on the characters themselves.
nonisolated enum NumericText {
    /// Expands scientific notation into plain digits without any float maths.
    ///
    /// Excel writes a truncated card number as `4.11111111111111E+15`. Parsing that
    /// as a `Double` and printing it back would risk a second rounding, so the
    /// mantissa digits are shifted by the exponent directly.
    static func expandScientificNotation(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let separatorIndex = trimmed.firstIndex(where: { $0 == "e" || $0 == "E" }) else {
            return nil
        }

        var mantissa = String(trimmed[trimmed.startIndex..<separatorIndex])
        let exponentText = String(trimmed[trimmed.index(after: separatorIndex)...])
            .replacingOccurrences(of: "+", with: "")
        guard let exponent = Int(exponentText) else { return nil }

        var isNegative = false
        if mantissa.hasPrefix("-") {
            isNegative = true
            mantissa.removeFirst()
        } else if mantissa.hasPrefix("+") {
            mantissa.removeFirst()
        }

        let parts = mantissa.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let integerPart = String(parts.first ?? "")
        let fractionPart = parts.count > 1 ? String(parts[1]) : ""
        guard integerPart.allSatisfy(\.isNumber), fractionPart.allSatisfy(\.isNumber),
              !(integerPart.isEmpty && fractionPart.isEmpty) else { return nil }

        var digits = integerPart + fractionPart
        // The exponent moves the point right past the fraction; whatever it
        // overshoots becomes trailing zeroes, which is exactly the padding Excel
        // applied when it dropped the real digits.
        let shift = exponent - fractionPart.count

        if shift >= 0 {
            digits += String(repeating: "0", count: shift)
        } else {
            let keep = digits.count + shift
            guard keep > 0 else { return nil }
            let whole = String(digits.prefix(keep))
            let remainder = String(digits.suffix(-shift))
            // A genuine fractional result is not an identifier, so it is returned
            // as-is and later rejected by digit-count checks.
            digits = remainder.allSatisfy { $0 == "0" } ? whole : whole + "." + remainder
        }

        while digits.count > 1 && digits.hasPrefix("0") && !digits.hasPrefix("0.") {
            digits.removeFirst()
        }
        return isNegative ? "-" + digits : digits
    }

    /// Normalises a cell's raw text into plain digits, undoing Excel's mangling.
    ///
    /// Handles scientific notation, a `.0` suffix from float storage, and the
    /// separators people type into card numbers.
    static func digitsPreservingLength(from raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let expanded = expandScientificNotation(value) {
            value = expanded
        }
        // Excel stores whole numbers as floats, so a trailing ".0" is storage
        // noise rather than part of the number.
        if let dotIndex = value.firstIndex(of: "."), value[value.index(after: dotIndex)...].allSatisfy({ $0 == "0" }) {
            value = String(value[value.startIndex..<dotIndex])
        }
        return value.filter(\.isNumber)
    }
}
