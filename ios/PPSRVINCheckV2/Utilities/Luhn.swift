import Foundation

/// Card-number checksum maths, plus recovery of the single digit Excel destroys.
///
/// Excel stores numbers as IEEE 754 doubles, which hold only 15 significant
/// decimal digits. A 16-digit card number pasted into a cell that is not
/// formatted as Text therefore loses its 16th digit, which Excel replaces with a
/// zero. Because that final digit is the Luhn check digit, and a check digit is
/// uniquely determined by the digits in front of it, the loss is fully
/// reversible — the original value is recomputed rather than guessed.
nonisolated enum Luhn {
    /// True when `number` satisfies the Luhn checksum.
    static func isValid(_ number: String) -> Bool {
        let digits = number.compactMap { $0.wholeNumberValue }
        guard digits.count >= 2, digits.count == number.filter({ $0.isNumber }).count else {
            return false
        }
        return checksum(of: digits) % 10 == 0
    }

    /// The check digit that makes `payload` (a number *without* its final digit) valid.
    static func checkDigit(for payload: String) -> Int? {
        let digits = payload.compactMap { $0.wholeNumberValue }
        guard !digits.isEmpty, digits.count == payload.filter({ $0.isNumber }).count else {
            return nil
        }
        // The payload is one digit shorter than the final number, so the doubling
        // pattern is offset by one relative to `checksum(of:)`.
        let sum = checksum(of: digits + [0])
        return (10 - (sum % 10)) % 10
    }

    /// Weighted digit sum, doubling every second digit from the right.
    private static func checksum(of digits: [Int]) -> Int {
        var total = 0
        for (offset, digit) in digits.reversed().enumerated() {
            if offset % 2 == 1 {
                let doubled = digit * 2
                total += doubled > 9 ? doubled - 9 : doubled
            } else {
                total += digit
            }
        }
        return total
    }

    /// The outcome of examining a card number for Excel float damage.
    enum Repair: Equatable {
        /// The number already passes its checksum; nothing was changed.
        case notNeeded
        /// The trailing zero was replaced with the recomputed check digit.
        case repaired(number: String, from: String)
        /// The number fails its checksum but does not match the damage signature.
        case checksumFailed
        /// More than one digit was lost, so the value cannot be reconstructed.
        case unrecoverable(lostDigits: Int)
    }

    /// Longest card number Excel can store without losing any digits.
    private static let significantDigitLimit = 15

    /// Attempts to undo Excel's truncation of a card number's final digit.
    ///
    /// Only numbers matching the exact damage signature are touched: the right
    /// length to have overflowed 15 significant digits, a trailing zero where the
    /// check digit belongs, and a failing checksum. A number that legitimately
    /// ends in zero passes its checksum and is returned untouched, so valid cards
    /// are never "corrected" into invalid ones.
    static func repairExcelTruncation(_ number: String) -> Repair {
        let digits = number.filter { $0.isNumber }
        guard !digits.isEmpty else { return .checksumFailed }
        if isValid(digits) { return .notNeeded }

        // Numbers short enough to survive Excel intact were damaged some other
        // way, so there is nothing deterministic to recover.
        guard digits.count > significantDigitLimit else { return .checksumFailed }

        let lostDigits = digits.count - significantDigitLimit
        guard lostDigits == 1 else { return .unrecoverable(lostDigits: lostDigits) }

        // Excel zeroes the digits it cannot hold. Anything else in that position
        // means the number was mistyped rather than truncated.
        guard digits.hasSuffix("0") else { return .checksumFailed }

        let payload = String(digits.dropLast())
        guard let recovered = checkDigit(for: payload), recovered != 0 else {
            return .checksumFailed
        }
        return .repaired(number: payload + String(recovered), from: digits)
    }
}
