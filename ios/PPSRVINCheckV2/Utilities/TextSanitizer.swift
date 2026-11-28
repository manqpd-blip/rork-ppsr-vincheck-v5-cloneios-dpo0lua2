import Foundation

/// Cleans imported cell text.
///
/// Chinese characters are removed from every value on the way in, not just from
/// the one column that is dropped outright. Removing characters mid-string leaves
/// orphaned spacing and punctuation behind, so tidying afterwards is part of the
/// same operation rather than an afterthought.
nonisolated enum TextSanitizer {
    /// Unicode blocks removed entirely, covering Han characters and CJK punctuation.
    private static let removableRanges: [ClosedRange<UInt32>] = [
        0x2E80...0x2EFF,    // CJK radicals supplement
        0x2F00...0x2FDF,    // Kangxi radicals
        0x3000...0x303F,    // CJK symbols and punctuation
        0x3040...0x30FF,    // Hiragana and katakana
        0x3100...0x312F,    // Bopomofo
        0x3130...0x318F,    // Hangul compatibility jamo
        0x3190...0x319F,    // Kanbun
        0x31C0...0x31EF,    // CJK strokes
        0x3200...0x32FF,    // Enclosed CJK letters and months
        0x3300...0x33FF,    // CJK compatibility
        0x3400...0x4DBF,    // CJK unified ideographs extension A
        0x4E00...0x9FFF,    // CJK unified ideographs
        0xF900...0xFAFF,    // CJK compatibility ideographs
        0xFE30...0xFE4F,    // CJK compatibility forms
        0x20000...0x2A6DF,  // CJK unified ideographs extension B
        0x2A700...0x2EBEF,  // Extensions C through F
        0x2F800...0x2FA1F,  // CJK compatibility ideographs supplement
    ]

    /// True when the text contains any character this sanitiser would remove.
    static func containsRemovableScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            removableRanges.contains { $0.contains(scalar.value) }
        }
    }

    /// Strips Chinese characters and normalises whitespace and stray punctuation.
    static func clean(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)

        for scalar in text.unicodeScalars {
            let value = scalar.value

            // Full-width Latin is legible once narrowed, so it is folded rather
            // than discarded; only the ideographic space becomes a plain space.
            if value >= 0xFF01 && value <= 0xFF5E {
                if let folded = Unicode.Scalar(value - 0xFEE0) {
                    result.unicodeScalars.append(folded)
                }
                continue
            }
            if value == 0x3000 {
                result.append(" ")
                continue
            }
            if removableRanges.contains(where: { $0.contains(value) }) {
                // Removed characters leave a space so neighbouring words do not fuse.
                result.append(" ")
                continue
            }
            result.unicodeScalars.append(scalar)
        }

        return tidy(result)
    }

    /// Collapses whitespace and trims punctuation left dangling by removals.
    static func tidy(_ text: String) -> String {
        // Non-breaking and other exotic spaces are normalised first so the
        // collapse below catches them.
        var value = text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")

        value = value
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        // A removal in the middle of "Sydney, 中国, NSW" leaves ", ," behind.
        while value.contains(" ,") { value = value.replacingOccurrences(of: " ,", with: ",") }
        while value.contains(",,") { value = value.replacingOccurrences(of: ",,", with: ",") }

        let danglers = CharacterSet(charactersIn: " ,;:-–—/\\|")
        return value.trimmingCharacters(in: danglers)
    }

    /// Normalises a value for comparison, ignoring case, spacing and punctuation.
    ///
    /// Used to decide whether two fields are really the same value, such as a
    /// state column that merely repeats its city.
    static func comparisonKey(_ text: String) -> String {
        clean(text)
            .lowercased()
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }
}
