import Foundation

/// Condenses the batch label in the Base column.
///
/// These values follow a fixed shape, so the common case is handled exactly
/// rather than heuristically:
///
///     2026_07_25_US_TR_CA(wan***8)  ->  07_25_US_TR_CA(wan)
///     2026_07_26_DE_CA_CH(Ace*****) ->  07_26_DE_CA_CH(Ace)
///
/// The leading year is dropped, the region codes are preserved verbatim, and the
/// masked remainder of the bracketed name is cut at its first mask character.
nonisolated enum BaseLabel {
    /// Characters used to mask the tail of a name.
    private static let maskCharacters: Set<Character> = ["*", "•", "·", "×", "#"]

    /// Shortens a Base value, falling back to a general rule for odd shapes.
    static func shorten(_ raw: String) -> String {
        let cleaned = TextSanitizer.clean(raw)
        guard !cleaned.isEmpty else { return "" }

        if let exact = shortenCanonical(cleaned) { return exact }
        return shortenGeneral(cleaned)
    }

    /// Handles the `YYYY_MM_DD_XX_YY_ZZ(name)` form.
    ///
    /// Parsing by component rather than by regular expression keeps the region
    /// codes untouched however many there are.
    private static func shortenCanonical(_ value: String) -> String? {
        let separator: Character = value.contains("_") ? "_" : "-"
        let parts = value.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4 else { return nil }

        // A four-digit year followed by two date components is the signature.
        let year = parts[0]
        guard year.count == 4, year.allSatisfy(\.isNumber) else { return nil }
        let month = parts[1]
        let day = parts[2]
        guard (1...2).contains(month.count), month.allSatisfy(\.isNumber),
              (1...2).contains(day.count), day.allSatisfy(\.isNumber) else { return nil }

        var remainder = Array(parts.dropFirst(3))
        guard !remainder.isEmpty else { return nil }

        // The bracketed name rides on the final component.
        if let openIndex = remainder[remainder.count - 1].firstIndex(of: "(") {
            let tail = remainder[remainder.count - 1]
            let prefix = String(tail[tail.startIndex..<openIndex])
            let inner = String(tail[tail.index(after: openIndex)...])
                .replacingOccurrences(of: ")", with: "")
            let name = unmask(inner)

            if prefix.isEmpty {
                remainder.removeLast()
            } else {
                remainder[remainder.count - 1] = prefix
            }
            let head = ([pad(month), pad(day)] + remainder).joined(separator: String(separator))
            return name.isEmpty ? head : "\(head)(\(name))"
        }

        let head = ([pad(month), pad(day)] + remainder).joined(separator: String(separator))
        return head
    }

    /// Fallback for values that do not match the canonical shape.
    ///
    /// Keeps any date it can find plus the first distinctive chunk of the rest,
    /// and returns the original untouched when shortening would leave nothing.
    private static func shortenGeneral(_ value: String) -> String {
        let dateFragment = findDateFragment(in: value)

        var working = value
        if let fragment = dateFragment {
            working = working.replacingOccurrences(of: fragment.matched, with: " ")
        }

        // Bracketed names survive the general path too.
        var bracketName = ""
        if let openIndex = working.firstIndex(of: "("),
           let closeIndex = working.firstIndex(of: ")"),
           openIndex < closeIndex {
            let inner = String(working[working.index(after: openIndex)..<closeIndex])
            bracketName = unmask(inner)
            working.removeSubrange(openIndex...closeIndex)
        }

        let filler: Set<String> = ["base", "bases", "fullz", "fresh", "new", "cc", "cards", "card"]
        let chunks = working
            .split(whereSeparator: { "_-|/ ".contains($0) })
            .map(String.init)
            .filter { !$0.isEmpty && !filler.contains($0.lowercased()) }

        var pieces: [String] = []
        if let fragment = dateFragment { pieces.append(fragment.shortened) }
        if let first = chunks.first { pieces.append(first) }

        var result = pieces.joined(separator: "_")
        if !bracketName.isEmpty {
            result = result.isEmpty ? bracketName : "\(result)(\(bracketName))"
        }

        // Never trade a real value for an empty one.
        return result.isEmpty ? value : result
    }

    /// Locates a date anywhere in the string and reports its condensed form.
    private static func findDateFragment(in value: String) -> (matched: String, shortened: String)? {
        let characters = Array(value)
        var index = 0

        while index < characters.count {
            guard characters[index].isNumber else {
                index += 1
                continue
            }
            var end = index
            while end < characters.count, characters[end].isNumber || "_-/.".contains(characters[end]) {
                end += 1
            }
            let candidate = String(characters[index..<end])
            if let shortened = condenseDate(candidate) {
                return (candidate, shortened)
            }
            index = max(end, index + 1)
        }
        return nil
    }

    /// Reduces a date-like run of digits to `MM_DD`, dropping the year.
    private static func condenseDate(_ candidate: String) -> String? {
        let groups = candidate
            .split(whereSeparator: { "_-/.".contains($0) })
            .map(String.init)
            .filter { !$0.isEmpty }

        if groups.count >= 3 {
            // Year-first and year-last orderings both reduce to the middle pair.
            if groups[0].count == 4, groups[0].allSatisfy(\.isNumber) {
                return "\(pad(groups[1]))_\(pad(groups[2]))"
            }
            if groups[2].count == 4, groups[2].allSatisfy(\.isNumber) {
                return "\(pad(groups[0]))_\(pad(groups[1]))"
            }
        }

        // A bare eight-digit stamp such as 20260725.
        let digits = candidate.filter(\.isNumber)
        if groups.count == 1, digits.count == 8, digits.hasPrefix("20") {
            let month = String(digits.dropFirst(4).prefix(2))
            let day = String(digits.suffix(2))
            return "\(month)_\(day)"
        }
        return nil
    }

    /// Cuts a name at its first mask character.
    private static func unmask(_ inner: String) -> String {
        let trimmed = inner.trimmingCharacters(in: .whitespaces)
        guard let maskIndex = trimmed.firstIndex(where: { maskCharacters.contains($0) }) else {
            return trimmed
        }
        let visible = String(trimmed[trimmed.startIndex..<maskIndex])
            .trimmingCharacters(in: .whitespaces)
        // An entirely masked name still beats an empty label, so the mask
        // characters are stripped instead.
        if visible.isEmpty {
            return trimmed.filter { !maskCharacters.contains($0) }.trimmingCharacters(in: .whitespaces)
        }
        return visible
    }

    /// Zero-pads a single-digit month or day.
    private static func pad(_ value: String) -> String {
        value.count == 1 ? "0" + value : value
    }
}
