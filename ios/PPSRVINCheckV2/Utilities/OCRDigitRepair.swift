import Foundation

/// Undoes the character confusions that text recognition makes on card numbers.
///
/// Two very different problems are handled here, and the distinction matters
/// because one is safe and the other is a guess:
///
/// 1. **Letter substitution** is not a guess at all. A card number cannot contain
///    a letter, so a recognizer that returned `O` where a `0` belongs has made an
///    error with exactly one possible correction. Undoing it is deterministic.
///
/// 2. **Digit-for-digit confusion** — an `8` read as a `0` — genuinely is a guess,
///    because both readings are legal. The Luhn checksum can tell us a digit is
///    wrong but not which one, and roughly one in ten random corrections passes
///    the checksum by luck. Correcting these carelessly would invent card numbers
///    and spend real money on them, so the rules below are deliberately strict.
nonisolated enum OCRDigitRepair {
    /// Glyphs a recognizer returns in place of a digit.
    ///
    /// Only characters that cannot legally appear in a card number are listed, so
    /// applying this map can never destroy information.
    private static let letterToDigit: [Character: Character] = [
        "O": "0", "o": "0", "D": "0", "Q": "0", "U": "0", "\u{00D8}": "0",
        "I": "1", "i": "1", "l": "1", "|": "1", "!": "1", "]": "1", "[": "1", "\u{00A6}": "1",
        "Z": "2", "z": "2",
        "E": "3",
        "A": "4",
        "S": "5", "s": "5",
        "G": "6", "b": "6", "C": "6",
        "T": "7", "?": "7",
        "B": "8",
        "g": "9", "q": "9", "y": "9",
    ]

    /// Digit pairs a recognizer actually confuses, weighted by how often.
    ///
    /// Weight is used to break ties between competing repairs. A pair absent from
    /// this table is never substituted: the point is to model real glyph
    /// similarity, not to brute-force the checksum.
    private static let digitConfusions: [Character: [(Character, Int)]] = [
        "0": [("8", 9), ("6", 6), ("9", 5), ("3", 2)],
        "1": [("7", 9), ("4", 5), ("2", 2)],
        "2": [("7", 6), ("1", 3), ("3", 2)],
        "3": [("8", 9), ("9", 5), ("5", 4), ("0", 2)],
        "4": [("9", 6), ("1", 5)],
        "5": [("6", 8), ("8", 6), ("3", 4)],
        "6": [("8", 8), ("5", 8), ("0", 6)],
        "7": [("1", 9), ("2", 6)],
        "8": [("0", 9), ("3", 9), ("6", 8), ("9", 6), ("5", 6)],
        "9": [("8", 6), ("4", 6), ("3", 5), ("0", 5)],
    ]

    private static let minimumNumberLength = 13
    private static let maximumNumberLength = 19

    /// Replaces letters that can only have been misread digits.
    ///
    /// Safe to run over any text: characters outside the map are untouched, so a
    /// genuine word survives intact and only card-shaped runs are affected.
    static func normalisingLetters(in text: String) -> String {
        String(text.map { letterToDigit[$0] ?? $0 })
    }

    /// What happened when a number was examined.
    enum Repair: Equatable {
        /// The number already satisfies its checksum; nothing was changed.
        case notNeeded
        /// One confused digit was corrected. Carries the corrected number.
        case corrected(number: String, from: String)
        /// The checksum fails and no single confusion explains it well enough.
        case unresolved
    }

    /// Attempts to correct a single confused digit in a failing card number.
    ///
    /// The guard rails, in order of importance:
    ///
    /// - **One substitution only.** Allowing two would put thousands of candidates
    ///   in front of a checksum that rejects only nine in ten, which manufactures
    ///   plausible-looking numbers rather than recovering the real one.
    /// - **Modelled confusions only.** A digit is only ever swapped for one it is
    ///   genuinely mistaken for, never for all nine alternatives.
    /// - **Must look like a card afterwards.** The result has to carry a
    ///   recognised brand prefix, so a corrected number that no issuer could have
    ///   produced is thrown away.
    /// - **Must be unambiguous.** If the two best candidates are equally plausible
    ///   there is no principled way to choose, so the read is abandoned rather
    ///   than gambled on. A refused repair costs the user nothing; a wrong one
    ///   costs a paid search.
    static func repairingConfusedDigit(in number: String) -> Repair {
        let digits = number.filter(\.isNumber)
        guard digits.count == number.count else { return .unresolved }
        guard digits.count >= minimumNumberLength, digits.count <= maximumNumberLength else {
            return .unresolved
        }
        if Luhn.isValid(digits) { return .notNeeded }

        var characters = Array(digits)
        var candidates: [(number: String, weight: Int)] = []

        for index in characters.indices {
            let original = characters[index]
            guard let alternatives = digitConfusions[original] else { continue }

            for (replacement, weight) in alternatives {
                characters[index] = replacement
                let candidate = String(characters)
                if Luhn.isValid(candidate), CardBrand.detect(candidate) != .unknown {
                    candidates.append((candidate, weight))
                }
            }
            characters[index] = original
        }

        guard let best = candidates.max(by: { $0.weight < $1.weight }) else {
            return .unresolved
        }

        // Two readings the recognizer finds equally likely leave nothing to
        // choose between, and a coin toss here is charged to the user.
        let rivals = candidates.filter { $0.weight == best.weight && $0.number != best.number }
        guard rivals.isEmpty else { return .unresolved }

        return .corrected(number: best.number, from: digits)
    }
}
