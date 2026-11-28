import Foundation

/// The second look at a card number that only added up after a digit was repaired.
///
/// A repaired number is a guess. It is a *disciplined* guess — one modelled glyph
/// confusion, unambiguous, and it has to land on a real brand prefix — but it is
/// still the reader deciding what the screen probably said, and the next thing that
/// happens to it is a paid search.
///
/// The evidence to check it against was already gathered and thrown away. Text
/// recognition does not return one reading per line, it returns several ranked
/// ones, and only the top of each was ever parsed. If a lower-ranked reading of the
/// same line adds up on its own with no repair at all, that reading is the card and
/// the guess should be discarded.
///
/// This is deliberately not a re-read of the image. It is free, instant, needs no
/// model and no network, and it can only settle what the recognizer already saw.
nonisolated enum RepairedNumberSecondLook {
    /// What the evidence had to say about a repaired number.
    enum Verdict: Equatable {
        /// A clean reading was found and should be used instead of the guess.
        case replaced(number: String)
        /// A clean reading agreed with the repair exactly.
        case upheld
        /// Nothing in the gathered evidence corroborates the repair.
        case unconfirmed
    }

    /// How many positions two readings of the same number may differ by.
    ///
    /// The repair changes exactly one digit, and a recognizer's runner-up reading of
    /// the same glyphs usually differs in one or two places. Past that it is a
    /// different number from somewhere else on the screen, and swapping that in
    /// would be a worse mistake than the guess it replaced.
    static let maximumDrift = 2

    private static let minimumNumberLength = 13
    private static let maximumNumberLength = 19

    /// Weighs a repaired number against every other reading already gathered.
    ///
    /// - Parameters:
    ///   - preRepair: The number exactly as it was read, before any correction.
    ///   - repaired: The corrected number the reader wants to spend a search on.
    ///   - texts: Every reading the recognizer produced, runners-up included.
    static func verdict(preRepair: String, repaired: String, texts: [String]) -> Verdict {
        let clean = cleanReadings(near: preRepair, in: texts)
        guard !clean.isEmpty else { return .unconfirmed }

        // An independent clean reading that lands on the same number is the
        // strongest confirmation available: two readings, no correction, agreed.
        if clean.contains(repaired) { return .upheld }

        // More than one clean rival leaves nothing to choose between, and a coin
        // toss here is charged to the user exactly as a bad repair would be.
        guard clean.count == 1, let only = clean.first else { return .unconfirmed }
        return .replaced(number: only)
    }

    /// Every distinct reading in the evidence that adds up on its own.
    ///
    /// Letters are mapped back to digits first, which cannot manufacture a false
    /// positive here: a candidate still has to pass the checksum, carry a real brand
    /// prefix, match the length, and sit within a couple of digits of what was
    /// actually read.
    static func cleanReadings(near preRepair: String, in texts: [String]) -> Set<String> {
        guard preRepair.count >= minimumNumberLength else { return [] }

        var found: Set<String> = []
        for text in texts {
            for candidate in numberCandidates(in: text) {
                guard candidate.count == preRepair.count else { continue }
                guard candidate != preRepair else { continue }
                guard Luhn.isValid(candidate) else { continue }
                guard CardBrand.detect(candidate) != .unknown else { continue }
                guard drift(candidate, preRepair) <= maximumDrift else { continue }
                found.insert(candidate)
            }
        }
        return found
    }

    /// How many positions two equal-length numbers disagree on.
    static func drift(_ lhs: String, _ rhs: String) -> Int {
        guard lhs.count == rhs.count else { return Int.max }
        var total = 0
        for (left, right) in zip(lhs, rhs) where left != right {
            total += 1
        }
        return total
    }

    /// Every card-length run of digits in a text, including groups joined by spaces.
    ///
    /// Groups have to be joined because a card number is written in fours far more
    /// often than not, and a reading that only ever looked at unbroken digit runs
    /// would never see one.
    static func numberCandidates(in text: String) -> [String] {
        let characters = Array(OCRDigitRepair.normalisingLetters(in: text))
        let runs = digitRuns(in: characters)

        var candidates: [String] = []
        for startIndex in runs.indices {
            var digits = ""
            var index = startIndex
            while index < runs.count {
                if index > startIndex,
                   !isSoftGap(characters, from: runs[index - 1].end, to: runs[index].start) {
                    break
                }
                digits += runs[index].digits
                if digits.count > maximumNumberLength { break }
                if digits.count >= minimumNumberLength { candidates.append(digits) }
                index += 1
            }
        }
        return candidates
    }

    // MARK: - Scanning

    private struct DigitRun {
        let digits: String
        let start: Int
        let end: Int
    }

    private static func digitRuns(in characters: [Character]) -> [DigitRun] {
        var runs: [DigitRun] = []
        var current = ""
        var start = 0
        for (index, character) in characters.enumerated() {
            if character.isNumber {
                if current.isEmpty { start = index }
                current.append(character)
            } else if !current.isEmpty {
                runs.append(DigitRun(digits: current, start: start, end: index))
                current = ""
            }
        }
        if !current.isEmpty {
            runs.append(DigitRun(digits: current, start: start, end: characters.count))
        }
        return runs
    }

    /// True when only the punctuation people put inside a card number lies between.
    private static func isSoftGap(_ characters: [Character], from: Int, to: Int) -> Bool {
        guard from < to else { return true }
        for index in from..<to {
            let character = characters[index]
            let isSoft = character == " " || character == "-"
                || character == "\u{2013}" || character == "\u{00A0}"
            if !isSoft { return false }
        }
        return true
    }
}
