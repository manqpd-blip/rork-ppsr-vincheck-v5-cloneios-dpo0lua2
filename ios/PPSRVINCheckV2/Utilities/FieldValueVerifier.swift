import Foundation

/// What kind of value a form field holds, for normalised comparison.
nonisolated enum FieldKind: Sendable, Equatable {
    /// Card number or security code: digits only, spaces and dashes ignored.
    case digits
    /// Expiry month or year: compared numerically, "09" equals "9", "24" equals "2024".
    case expiry
    /// VIN: letters and digits only, case-insensitive.
    case vin
    /// Email: case-insensitive, surrounding whitespace ignored.
    case email
}

/// Compares what the page accepted against what the app intended to type.
///
/// A page may reformat an input — group a card number, lowercase an email,
/// trim an expiry. That reformatting is fine; what is not fine is the app
/// believing a value it never verified. `matches` returns true only when the
/// page's accepted value normalises to the intended one.
nonisolated enum FieldValueVerifier {

    /// The canonical form for comparison. Never logged or stored.
    static func normalise(_ value: String, kind: FieldKind) -> String {
        switch kind {
        case .digits:
            return value.filter(\.isNumber)
        case .vin:
            return value
                .filter { $0.isLetter || $0.isNumber }
                .uppercased()
        case .email:
            return value
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
        case .expiry:
            return value.filter(\.isNumber)
        }
    }

    /// Whether the page's accepted value represents the intended value.
    static func matches(pageValue: String, intended: String, kind: FieldKind) -> Bool {
        let page = normalise(pageValue, kind: kind)
        let expected = normalise(intended, kind: kind)

        switch kind {
        case .digits, .vin, .email:
            return !expected.isEmpty && page == expected
        case .expiry:
            // "09" vs "9", "24" vs "2024": compare as numbers where possible.
            guard !page.isEmpty, !expected.isEmpty else { return false }
            if page == expected { return true }
            guard let pageNumber = Int(page), let expectedNumber = Int(expected) else {
                return false
            }
            if expectedNumber < 100 {
                // Two-digit intended value: the page may store the century.
                return pageNumber % 100 == expectedNumber
            }
            return pageNumber == expectedNumber
        }
    }
}
