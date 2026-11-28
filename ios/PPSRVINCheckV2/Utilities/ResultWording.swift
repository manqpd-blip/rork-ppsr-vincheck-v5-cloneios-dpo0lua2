import Foundation

/// What the register's page said about a paid search.
nonisolated enum ResultVerdict: String, Sendable, Equatable {
    /// The page stated the search succeeded.
    case pass
    /// The page stated the search or its payment did not succeed.
    case fail
    /// The page stated neither, so nothing may be concluded from it.
    case unread
}

/// One statement the page made, and the wording that settled it.
nonisolated struct ResultReading: Sendable, Equatable {
    let verdict: ResultVerdict
    /// The wording that decided it, for the log line. Nil when unread.
    let phrase: String?
    /// The statement the wording was found in, trimmed. Nil when unread.
    let statement: String?

    static let unread = ResultReading(verdict: .unread, phrase: nil, statement: nil)
}

/// The single source of truth for the wording that settles a paid search.
///
/// This table used to exist in three places that disagreed with each other: the
/// page classifier, the web session's capture framing, and a pair of inline
/// `contains` calls in the engine. One page could therefore be a settled fail to
/// one of them and unreadable to another. Everything now reads from here.
///
/// Two rules make a match trustworthy:
///
/// 1. **Word boundaries.** `institution` must not match inside `institutional`.
///    A trailing plural is allowed, because a decline notice may be phrased
///    either way.
/// 2. **Statements, not mentions.** Callers match against the page's own result
///    statements — visible, innermost elements outside navigation, headers,
///    footers and links — never against the whole page's text. A bank name in a
///    footer is a mention; it is not the page's verdict.
nonisolated enum ResultWording {
    // MARK: - Wording

    /// Wording that settles a pass.
    static let passPhrases: [String] = ["vehicle searched"]

    /// Wording that settles a fail.
    static let failPhrases: [String] = [
        "institution", "declined", "unsuccessful", "payment failed",
    ]

    /// Wording that frames a result without settling it.
    ///
    /// Never used to decide a verdict — only to aim the verdict photograph at
    /// the part of the page carrying the outcome.
    static let contextPhrases: [String] = ["thank you", "your report", "receipt"]

    /// Every phrase worth locating on a result page.
    static let allOutcomePhrases: [String] = passPhrases + failPhrases + contextPhrases

    /// `allOutcomePhrases` as a JavaScript array literal.
    static var outcomePhrasesJSArray: String {
        "[" + allOutcomePhrases.map { "'\($0)'" }.joined(separator: ",") + "]"
    }

    // MARK: - Matching

    /// Whether `phrase` appears in `text` as a whole word rather than inside a
    /// longer one. Case-insensitive; a single trailing `s` is accepted.
    static func containsPhrase(_ phrase: String, in text: String) -> Bool {
        let haystack = text.lowercased()
        let needle = phrase.lowercased()
        guard !needle.isEmpty else { return false }

        var searchStart = haystack.startIndex
        while let found = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            let leadingOK: Bool
            if found.lowerBound == haystack.startIndex {
                leadingOK = true
            } else {
                let before = haystack[haystack.index(before: found.lowerBound)]
                leadingOK = !before.isLetter && !before.isNumber
            }

            if leadingOK, Self.endsCleanly(haystack, after: found.upperBound) {
                return true
            }
            searchStart = haystack.index(after: found.lowerBound)
            if searchStart >= haystack.endIndex { break }
        }
        return false
    }

    /// Whether a match ending at `index` stops at a word boundary, allowing one
    /// trailing plural `s`.
    private static func endsCleanly(_ text: String, after index: String.Index) -> Bool {
        guard index < text.endIndex else { return true }
        let next = text[index]
        if !next.isLetter && !next.isNumber { return true }
        guard next == "s" else { return false }
        let afterS = text.index(after: index)
        guard afterS < text.endIndex else { return true }
        let following = text[afterS]
        return !following.isLetter && !following.isNumber
    }

    /// The first phrase from `phrases` present in `text` as a whole word.
    static func firstPhrase(in phrases: [String], from text: String) -> String? {
        phrases.first { containsPhrase($0, in: text) }
    }

    // MARK: - Verdict

    /// Reads a verdict from the page's own result statements.
    ///
    /// Fail wording wins over pass wording when a page carries both: a page
    /// that states a decline has not delivered a search, whatever else is on it.
    static func read(statements: [String]) -> ResultReading {
        for statement in statements {
            if let phrase = firstPhrase(in: failPhrases, from: statement) {
                return ResultReading(verdict: .fail, phrase: phrase, statement: statement)
            }
        }
        for statement in statements {
            if let phrase = firstPhrase(in: passPhrases, from: statement) {
                return ResultReading(verdict: .pass, phrase: phrase, statement: statement)
            }
        }
        return .unread
    }
}
