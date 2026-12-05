import Foundation

/// How a card number is written for a person to read, and how it is written for
/// everything else.
///
/// The distinction is the entire point of this file. Sixteen unbroken digits is
/// the shape that gets mistyped, so everything on screen is grouped; a form, a
/// clipboard and an export all want the digits and nothing else, so those go
/// through `plain`. Keeping both in one place means the two can never drift, and
/// it is obvious at a call site which of the two was meant.
nonisolated enum CardDigits {
    /// How many digits go in a group. Fours, for every brand.
    static let groupSize = 4

    /// The number split into groups of four, separated by ordinary spaces.
    ///
    /// Strict fours, including the fifteen digits of an Amex, which is printed
    /// 4-6-5. That is a deliberate choice rather than an oversight: grouping is
    /// only useful if it is the same shape everywhere, and a number that regroups
    /// itself between the card list, the card page and the notch is worse than one
    /// that is grouped slightly differently from the plastic. An Amex therefore
    /// reads `3782 8224 6310 005`.
    ///
    /// Anything that is not a digit is dropped first, so calling this on an
    /// already-grouped string is safe and returns the same answer.
    static func grouped(_ number: String) -> String {
        let digits = plain(number)
        guard digits.count > groupSize else { return digits }

        var out = ""
        out.reserveCapacity(digits.count + digits.count / groupSize)
        for (offset, character) in digits.enumerated() {
            if offset > 0, offset % groupSize == 0 {
                out.append(" ")
            }
            out.append(character)
        }
        return out
    }

    /// Just the digits: what goes into a form, a clipboard or an export.
    ///
    /// Every write to the pasteboard and every value typed into the PPSR form is
    /// built from numbers that have been through here, so a space introduced for
    /// display can never travel with the card.
    static func plain(_ number: String) -> String {
        number.filter(\.isNumber)
    }

    /// True when the two strings are the same card, however either is written.
    static func sameNumber(_ lhs: String, _ rhs: String) -> Bool {
        plain(lhs) == plain(rhs)
    }

    /// A search term reduced to what it can sensibly be matched on.
    ///
    /// Typing `4242 4242` has to find a card stored as `4242424242424242`, which it
    /// would not if the spaces the user copied off the screen were taken literally.
    /// Only stripped when the term is otherwise all digits: a search for a bank
    /// called "St George" must keep its space.
    static func normalisedSearch(_ term: String) -> String {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.filter { !$0.isWhitespace && $0 != "-" }
        guard !stripped.isEmpty, stripped.allSatisfy(\.isNumber) else { return trimmed }
        return stripped
    }

    /// The last four digits, for the places that only have room for those.
    static func lastFour(_ number: String) -> String {
        String(plain(number).suffix(4))
    }

    /// Lock-screen / widget / export-safe mask: retains brand-readable shape, hides PAN body.
    ///
    /// Example: `4242424242424242` → `•••• •••• •••• 4242`.
    static func masked(_ number: String) -> String {
        let digits = plain(number)
        guard digits.count >= 4 else { return "••••" }
        let last = String(digits.suffix(4))
        let groups = max(1, (digits.count - 4 + groupSize - 1) / groupSize)
        let bullets = Array(repeating: "••••", count: groups).joined(separator: " ")
        return "\(bullets) \(last)"
    }

    /// Masks a pipe-format line `number|mm|yy|cvv` for extension surfaces.
    static func maskedPipeLine(_ line: String) -> String {
        let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 1 else { return masked(line) }
        var out = parts
        out[0] = masked(parts[0])
        if out.count >= 4 { out[3] = "•••" }
        return out.joined(separator: "|")
    }
}
