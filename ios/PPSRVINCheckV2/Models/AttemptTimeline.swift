import Foundation

/// How certain the app is that the paid submit actually reached the server.
///
/// Recorded with every attempt so the history can distinguish "we know nothing
/// was sent" from "we could not prove it either way" — the two states that must
/// never be handled the same, because one is safe to retry and the other is not.
nonisolated enum SubmitCertainty: String, Sendable, CaseIterable {
    /// The press demonstrably did nothing observable, so nothing was sent.
    case notSent
    /// The press may have started a request the app could not observe.
    case possiblySent
    /// The page answered after the press, so the request was received.
    case sent
    /// No press was recorded on this attempt.
    case unknown
}

/// What kind of page the browser ended up on.
///
/// This is the classification the recovery strategy hangs off: only a page-load
/// *connection* failure gets another page-load attempt. Everything here means
/// "stop and say exactly this", because reloading the same page is the one
/// thing guaranteed not to help.
nonisolated enum ResponseCategory: String, Sendable, CaseIterable {
    /// The expected form, or at least some of its fields.
    case formPage
    case resultPass
    case resultFail
    /// A page that settled nothing about the card.
    case resultUnreadable
    case consentRequired
    case maintenance
    case challengeRequired
    case rateLimited
    case forbiddenAccess
    case serverError
    /// A redirect the app will not follow, or one that left the expected site.
    case redirectBlocked
    /// Loaded fine, but the form the app knows is not on the page.
    case changedForm
    case unknown

    /// Categories where another reload of the same page cannot help.
    var stopsPageLoadRetries: Bool {
        switch self {
        case .formPage, .resultPass, .resultFail, .resultUnreadable, .unknown:
            return false
        case .consentRequired, .maintenance, .challengeRequired, .rateLimited,
             .forbiddenAccess, .serverError, .redirectBlocked, .changedForm:
            return true
        }
    }

    /// Whether this category is a server-side refusal worth cooling down for.
    var triggersCooldown: Bool {
        switch self {
        case .rateLimited, .challengeRequired, .forbiddenAccess, .maintenance,
             .consentRequired, .serverError:
            return true
        default:
            return false
        }
    }
}

/// Scrubbed, compact phase timings for one attempt.
///
/// Every field is a duration or a classification — never a value the user
/// typed. Stored with the attempt history so a slow check can be explained
/// afterwards without keeping any sensitive content.
nonisolated struct AttemptTimeline: Equatable, Sendable {
    /// All timings are milliseconds since the attempt started; `nil` when a
    /// phase was never reached.
    var routeAuthorizationMs: Int?
    var requestStartMs: Int?
    var firstResponseMs: Int?
    var firstContentMs: Int?
    var navigationFinishMs: Int?
    var formReadyMs: Int?
    var fieldsVerifiedMs: Int?
    var submitStartMs: Int?
    var responseMovementMs: Int?
    var verdictVisibleMs: Int?
    var captureCompleteMs: Int?
    var totalMs: Int

    var mainStatusCode: Int?
    var redirectCount: Int
    var finalURL: String
    var routeGeneration: UInt64?
    var pageLoadRetries: Int
    var submitCertainty: SubmitCertainty
    var laneIndex: Int
    var category: ResponseCategory
    var outcome: String
    /// The phase that was running when the budget ran out, if any.
    var timeoutPhase: String?

    init(
        routeAuthorizationMs: Int? = nil,
        requestStartMs: Int? = nil,
        firstResponseMs: Int? = nil,
        firstContentMs: Int? = nil,
        navigationFinishMs: Int? = nil,
        formReadyMs: Int? = nil,
        fieldsVerifiedMs: Int? = nil,
        submitStartMs: Int? = nil,
        responseMovementMs: Int? = nil,
        verdictVisibleMs: Int? = nil,
        captureCompleteMs: Int? = nil,
        totalMs: Int,
        mainStatusCode: Int? = nil,
        redirectCount: Int = 0,
        finalURL: String = "",
        routeGeneration: UInt64? = nil,
        pageLoadRetries: Int = 0,
        submitCertainty: SubmitCertainty = .unknown,
        laneIndex: Int = 0,
        category: ResponseCategory = .unknown,
        outcome: String = "",
        timeoutPhase: String? = nil
    ) {
        self.routeAuthorizationMs = routeAuthorizationMs
        self.requestStartMs = requestStartMs
        self.firstResponseMs = firstResponseMs
        self.firstContentMs = firstContentMs
        self.navigationFinishMs = navigationFinishMs
        self.formReadyMs = formReadyMs
        self.fieldsVerifiedMs = fieldsVerifiedMs
        self.submitStartMs = submitStartMs
        self.responseMovementMs = responseMovementMs
        self.verdictVisibleMs = verdictVisibleMs
        self.captureCompleteMs = captureCompleteMs
        self.totalMs = totalMs
        self.mainStatusCode = mainStatusCode
        self.redirectCount = redirectCount
        self.finalURL = finalURL
        self.routeGeneration = routeGeneration
        self.pageLoadRetries = pageLoadRetries
        self.submitCertainty = submitCertainty
        self.laneIndex = laneIndex
        self.category = category
        self.outcome = outcome
        self.timeoutPhase = timeoutPhase
    }

    // MARK: - Storage

    /// Compact dictionary for the attempt history. No values, no numbers, no
    /// page source — only durations, counts and classifications.
    func storageDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "totalMs": totalMs,
            "redirectCount": redirectCount,
            "submitCertainty": submitCertainty.rawValue,
            "laneIndex": laneIndex,
            "category": category.rawValue,
            "outcome": outcome,
        ]
        if let v = routeAuthorizationMs { dict["routeAuthorizationMs"] = v }
        if let v = requestStartMs { dict["requestStartMs"] = v }
        if let v = firstResponseMs { dict["firstResponseMs"] = v }
        if let v = firstContentMs { dict["firstContentMs"] = v }
        if let v = navigationFinishMs { dict["navigationFinishMs"] = v }
        if let v = formReadyMs { dict["formReadyMs"] = v }
        if let v = fieldsVerifiedMs { dict["fieldsVerifiedMs"] = v }
        if let v = submitStartMs { dict["submitStartMs"] = v }
        if let v = responseMovementMs { dict["responseMovementMs"] = v }
        if let v = verdictVisibleMs { dict["verdictVisibleMs"] = v }
        if let v = captureCompleteMs { dict["captureCompleteMs"] = v }
        if let v = mainStatusCode { dict["mainStatusCode"] = v }
        if let v = routeGeneration { dict["routeGeneration"] = v }
        if pageLoadRetries > 0 { dict["pageLoadRetries"] = pageLoadRetries }
        if let v = timeoutPhase { dict["timeoutPhase"] = v }
        if !finalURL.isEmpty { dict["finalURL"] = finalURL }
        return dict
    }

    init?(storageDictionary dict: [String: Any]) {
        guard let totalMs = dict["totalMs"] as? Int else { return nil }
        self.totalMs = totalMs
        self.routeAuthorizationMs = dict["routeAuthorizationMs"] as? Int
        self.requestStartMs = dict["requestStartMs"] as? Int
        self.firstResponseMs = dict["firstResponseMs"] as? Int
        self.firstContentMs = dict["firstContentMs"] as? Int
        self.navigationFinishMs = dict["navigationFinishMs"] as? Int
        self.formReadyMs = dict["formReadyMs"] as? Int
        self.fieldsVerifiedMs = dict["fieldsVerifiedMs"] as? Int
        self.submitStartMs = dict["submitStartMs"] as? Int
        self.responseMovementMs = dict["responseMovementMs"] as? Int
        self.verdictVisibleMs = dict["verdictVisibleMs"] as? Int
        self.captureCompleteMs = dict["captureCompleteMs"] as? Int
        self.mainStatusCode = dict["mainStatusCode"] as? Int
        self.redirectCount = dict["redirectCount"] as? Int ?? 0
        self.finalURL = dict["finalURL"] as? String ?? ""
        self.routeGeneration = dict["routeGeneration"] as? UInt64
        self.pageLoadRetries = dict["pageLoadRetries"] as? Int ?? 0
        self.submitCertainty = (dict["submitCertainty"] as? String)
            .flatMap(SubmitCertainty.init(rawValue:)) ?? .unknown
        self.laneIndex = dict["laneIndex"] as? Int ?? 0
        self.category = (dict["category"] as? String)
            .flatMap(ResponseCategory.init(rawValue:)) ?? .unknown
        self.outcome = dict["outcome"] as? String ?? ""
        self.timeoutPhase = dict["timeoutPhase"] as? String
    }

    // MARK: - Display

    /// Compact human-readable lines for the attempt detail sheet.
    ///
    /// Pure durations and classifications, safe to show anywhere.
    var detailLines: [String] {
        var lines: [String] = []
        if let v = routeAuthorizationMs {
            lines.append("Route authorized · \(Self.ms(v))")
        }
        if let v = firstResponseMs {
            lines.append("First response · \(Self.ms(v))")
        }
        if let v = navigationFinishMs {
            lines.append("Page rendered · \(Self.ms(v))")
        }
        if let v = formReadyMs {
            lines.append("Form ready · \(Self.ms(v))")
        }
        if let v = fieldsVerifiedMs {
            lines.append("Fields verified · \(Self.ms(v))")
        }
        if let v = submitStartMs {
            lines.append("Submit pressed · \(Self.ms(v))")
        }
        if let v = verdictVisibleMs {
            lines.append("Verdict visible · \(Self.ms(v))")
        }
        lines.append("Total · \(Self.ms(totalMs))")
        return lines
    }

    /// The one-line technical summary, for logs and the session sheet.
    var technicalLine: String {
        var parts: [String] = []
        parts.append("HTTP \(mainStatusCode.map(String.init) ?? "—")")
        parts.append("\(redirectCount) redirect\(redirectCount == 1 ? "" : "s")")
        parts.append("lane \(laneIndex)")
        parts.append("category \(category.rawValue)")
        if submitCertainty != .unknown {
            parts.append("submit \(submitCertainty.rawValue)")
        }
        if pageLoadRetries > 0 {
            parts.append("\(pageLoadRetries) load retr\(pageLoadRetries == 1 ? "y" : "ies")")
        }
        return parts.joined(separator: " · ")
    }

    private static func ms(_ milliseconds: Int) -> String {
        String(format: "%.1fs", Double(milliseconds) / 1000)
    }
}
