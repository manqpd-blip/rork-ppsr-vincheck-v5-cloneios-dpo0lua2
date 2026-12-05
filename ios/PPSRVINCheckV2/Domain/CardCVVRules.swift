import Foundation

/// Brand-correct CVV length and admission rules shared by every import path.
nonisolated enum CardCVVRules {
    /// Digits expected for a brand. Amex is 4; everything else is 3.
    static func expectedLength(for brand: CardBrand) -> Int {
        brand == .amex ? 4 : 3
    }

    /// True when the CVV matches the brand's length exactly.
    static func isValid(_ cvv: String, brand: CardBrand) -> Bool {
        isValidDigits(cvv.filter(\.isNumber), brand: brand)
    }

    /// Same as `isValid`, but tolerates a string that still has spaces stripped.
    static func isValidDigits(_ digits: String, brand: CardBrand) -> Bool {
        digits.count == expectedLength(for: brand) && digits.allSatisfy(\.isNumber)
    }

    /// Human-readable complaint when length is wrong or empty.
    static func complaint(for digits: String, brand: CardBrand) -> String? {
        let expected = expectedLength(for: brand)
        if digits.isEmpty {
            return "No security code — \(brand.rawValue) needs a \(expected)-digit CVV."
        }
        if digits.count != expected {
            return "\(brand.rawValue) expects a \(expected)-digit security code but this has \(digits.count)."
        }
        return nil
    }
}
