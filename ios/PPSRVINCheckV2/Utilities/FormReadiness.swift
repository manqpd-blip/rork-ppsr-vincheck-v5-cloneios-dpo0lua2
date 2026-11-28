import Foundation

/// Pure decision logic for waiting on a form to appear.
///
/// The session polls the page and feeds each reading here; this decides what a
/// reading means without any WebKit in it, so the complete and partial render
/// cases are exercised directly in tests.
nonisolated enum FormReadinessPolicy {

    /// True when a page of this category cannot become the form by waiting —
    /// no amount of polling will turn a challenge into fields.
    static func blocksProceeding(_ category: ResponseCategory) -> Bool {
        switch category {
        case .maintenance, .challengeRequired, .consentRequired, .rateLimited,
             .forbiddenAccess, .serverError, .redirectBlocked:
            return true
        case .formPage, .resultPass, .resultFail, .resultUnreadable, .changedForm, .unknown:
            return false
        }
    }

    /// How long a page that has rendered, shows text, and offers no fields at
    /// all must stay exactly that way before the wait gives up on it.
    ///
    /// A notification page cannot become the form by being watched. Six seconds
    /// is long enough that a form arriving in pieces is never cut off, and short
    /// enough that the row does not sit frozen for the best part of a minute.
    static let emptyPageGrace: TimeInterval = 6

    /// What one reading means for the wait.
    ///
    /// - Parameters:
    ///   - found: Fields present, visible and enabled.
    ///   - category: What the page currently classifies as.
    ///   - hasTimeLeft: Whether the check's budget still allows waiting.
    ///   - emptyRenderedFor: How long the page has continuously read as
    ///     rendered-with-text-and-no-fields, or nil when it has not.
    ///   - requiredFields: How many known fields make a whole form on this
    ///     page. Six on PPSR; a gateway whose page carries one field fewer
    ///     (the hull number travels in its address, not a box) sets five, and
    ///     a complete page there is ready rather than eternally waiting.
    static func state(
        found: Int,
        category: ResponseCategory,
        hasTimeLeft: Bool,
        emptyRenderedFor: TimeInterval? = nil,
        requiredFields: Int = 6
    ) -> FormReadinessState {
        if found >= requiredFields { return .ready }
        if blocksProceeding(category) { return .blocked(category: category) }
        if !hasTimeLeft { return .timedOut(found: found) }

        // A page with text and zero fields is the notification case. Only give
        // up once it has held still for the grace period: a form that renders
        // in pieces passes through this state on its way to being drawn, and a
        // page whose text is still changing is a page still doing something.
        if found == 0,
           category == .changedForm,
           let held = emptyRenderedFor,
           held >= emptyPageGrace {
            return .gaveUpEmpty(heldFor: held)
        }

        return .waiting(found: found)
    }
}

/// Tracks how long the page has held the rendered-but-empty reading.
///
/// Pure and time-injected so the grace period is exercised directly in tests
/// rather than by sleeping. Any change in the page's text restarts the clock,
/// because text that is still moving means scripts are still running.
nonisolated struct EmptyPageWatch: Sendable {
    private var since: Date?
    private var fingerprint: String?

    init() {}

    /// Feeds one reading in and reports how long this page has been sitting
    /// rendered-with-text-and-no-fields, or nil when it is not in that state.
    mutating func note(
        found: Int,
        category: ResponseCategory,
        pageText: String,
        now: Date
    ) -> TimeInterval? {
        guard found == 0, category == .changedForm else {
            since = nil
            fingerprint = nil
            return nil
        }
        let mark = String(pageText.prefix(400))
        if fingerprint != mark {
            fingerprint = mark
            since = now
            return 0
        }
        guard let since else {
            self.since = now
            return 0
        }
        return now.timeIntervalSince(since)
    }
}

/// Where the form-readiness wait ended.
nonisolated enum FormReadinessState: Equatable, Sendable {
    /// All of the page's known fields are present, visible and enabled.
    case ready
    /// The page cannot become the form — a challenge, maintenance, or similar.
    case blocked(category: ResponseCategory)
    /// The budget ran out with fields still missing.
    case timedOut(found: Int)
    /// The page rendered, showed text, and held zero fields for the grace
    /// period. Filed exactly as a timeout is — only the waiting is shorter.
    case gaveUpEmpty(heldFor: TimeInterval)
    /// Still rendering; keep watching.
    case waiting(found: Int)
}
