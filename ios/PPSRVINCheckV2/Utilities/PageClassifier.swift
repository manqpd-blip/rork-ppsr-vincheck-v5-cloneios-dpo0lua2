import Foundation

/// The raw signals one finished page load produced, for classification.
nonisolated struct PageSignals: Sendable, Equatable {
    /// Main-frame response code only — subframe responses are excluded upstream.
    let statusCode: Int?
    let title: String
    let visibleText: String
    /// Host of the final URL, lowercased.
    let host: String
    /// Host the check expected to be on, lowercased.
    let expectedHost: String
    /// How many of the known fields are present, visible and enabled.
    let fieldCount: Int
    /// The page's own result statements: visible, innermost elements outside
    /// navigation, headers, footers and links.
    ///
    /// A verdict is read from these and never from `visibleText`, so a bank
    /// name in a footer cannot mark a good card dead. Empty when the caller
    /// asked for a structural answer only.
    var outcomeStatements: [String] = []
    /// False when the page could not be asked how many fields it has.
    ///
    /// `fieldCount` is then zero because nothing answered, not because the form
    /// is missing — a distinction that decides whether the app concludes the
    /// site has changed.
    var didReadFields: Bool = true
}

/// What one finished page load turned out to be.
nonisolated struct PageClassification: Sendable, Equatable {
    let category: ResponseCategory
    /// One line for the log, without sensitive content.
    let reason: String
}

/// Classifies a loaded page from observable signals only.
///
/// Pure logic with no WebKit in it, so every fixture the engine can meet is
/// exercised in tests. The engine feeds it the main response code, the visible
/// text and the field count, and follows the category it returns: form pages
/// proceed, connection failures retry, and everything else stops with an
/// explicit outcome instead of being reloaded until the budget runs out.
nonisolated enum PageClassifier {
    // MARK: - Wording tables

    static let maintenancePhrases = [
        "under maintenance", "down for maintenance", "temporarily unavailable",
        "service unavailable", "scheduled maintenance",
    ]

    static let challengePhrases = [
        "captcha", "verify you are human", "unusual traffic",
        "are you a robot", "complete the security check",
    ]

    static let consentPhrases = [
        "cookie consent", "accept all cookies", "manage consent",
        "we use cookies", "before you continue",
    ]

    static let forbiddenPhrases = [
        "access denied", "access to this page has been blocked",
        "you have been blocked", "403 forbidden", "request rejected",
    ]

    static let rateLimitPhrases = [
        "too many requests", "rate limit", "you have exceeded",
        "slow down", "try again later",
    ]

    // Pass and fail wording lives in `ResultWording`, which every part of the
    // app reads from. It is deliberately not duplicated here.

    // MARK: - Classification

    /// - Parameter allowResult: True when a pass/fail wording check should run.
    ///   The engine classifies a fresh load with results allowed too — an early
    ///   "vehicle searched" can only mean a leftover page — but passes `false`
    ///   where it wants a structural answer only.
    /// - Parameter requiredFields: How many known fields make a whole form on
    ///   this page. Six on PPSR; a gateway whose page carries one field fewer
    ///   sets five, so its complete page is recognised as the form rather than
    ///   held as "partially rendered" forever.
    static func classify(
        _ signals: PageSignals,
        allowResult: Bool = true,
        requiredFields: Int = 6
    ) -> PageClassification {
        let text = signals.visibleText.lowercased()
        let status = signals.statusCode

        // A redirect that left the expected site is its own failure: the flow
        // cannot continue inside the app, and following it anywhere else is a
        // decision for the user.
        if !signals.host.isEmpty,
           signals.host != signals.expectedHost,
           signals.fieldCount == 0 {
            return PageClassification(
                category: .redirectBlocked,
                reason: "The site moved to \(signals.host) and the form is not there — recorded as requiring user action"
            )
        }

        if let status {
            if status == 429 {
                return PageClassification(category: .rateLimited, reason: "HTTP 429 — the server is rate-limiting requests")
            }
            if status == 403 {
                return PageClassification(category: .forbiddenAccess, reason: "HTTP 403 — the server refused the request")
            }
            if status == 503 {
                return PageClassification(category: .maintenance, reason: "HTTP 503 — the service is unavailable or under maintenance")
            }
            if status >= 500 {
                return PageClassification(category: .serverError, reason: "HTTP \(status) — the server reported an error")
            }
        }

        if let hit = Self.firstPhrase(in: maintenancePhrases, from: text) {
            return PageClassification(category: .maintenance, reason: "The page says \"\(hit)\"")
        }
        if let hit = Self.firstPhrase(in: challengePhrases, from: text) {
            return PageClassification(category: .challengeRequired, reason: "A challenge is shown (\"\(hit)\") — a human is required")
        }
        if let hit = Self.firstPhrase(in: forbiddenPhrases, from: text) {
            return PageClassification(category: .forbiddenAccess, reason: "The page says \"\(hit)\"")
        }
        if let hit = Self.firstPhrase(in: rateLimitPhrases, from: text) {
            return PageClassification(category: .rateLimited, reason: "The page says \"\(hit)\"")
        }
        if let hit = Self.firstPhrase(in: consentPhrases, from: text) {
            return PageClassification(category: .consentRequired, reason: "A consent screen is shown (\"\(hit)\") — a human is required")
        }

        if allowResult {
            let reading = ResultWording.read(statements: signals.outcomeStatements)
            switch reading.verdict {
            case .pass:
                return PageClassification(
                    category: .resultPass,
                    reason: "The page states \"\(reading.phrase ?? "")\" — a pass"
                )
            case .fail:
                return PageClassification(
                    category: .resultFail,
                    reason: "The page states \"\(reading.phrase ?? "")\" — a fail"
                )
            case .unread:
                break
            }
        }

        if signals.fieldCount >= requiredFields {
            return PageClassification(category: .formPage, reason: "All \(requiredFields) fields present")
        }
        if signals.fieldCount > 0 {
            return PageClassification(
                category: .formPage,
                reason: "\(signals.fieldCount)/\(requiredFields) fields present — a partially rendered form"
            )
        }
        if !text.isEmpty {
            // "No fields" only means the form changed if the page was actually
            // asked. An unanswered check is unknown, and must not be enough to
            // declare the site rebuilt or to lower the user's shields.
            guard signals.didReadFields else {
                return PageClassification(
                    category: .unknown,
                    reason: "The page could not be asked about its fields — nothing concluded from it"
                )
            }
            return PageClassification(
                category: .changedForm,
                reason: "The page rendered but no known fields are on it — the form has likely changed"
            )
        }
        return PageClassification(category: .unknown, reason: "The page shows nothing recognisable")
    }

    private static func firstPhrase(in phrases: [String], from text: String) -> String? {
        phrases.first { text.contains($0) }
    }
}
