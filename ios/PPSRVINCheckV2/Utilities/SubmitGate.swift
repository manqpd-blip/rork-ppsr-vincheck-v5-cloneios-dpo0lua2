import Foundation

/// Evidence about what a submit press did, gathered after the press.
///
/// Everything here is observable from the page and the WebView: whether the
/// click command returned, whether a navigation started, whether the page's
/// text or address changed, whether validation wording appeared, whether
/// verdict wording appeared, and whether the WebView had work in flight.
nonisolated struct SubmitEvidence: Sendable, Equatable {
    /// True when the click command ran and reported which element it pressed.
    var clickReturned: Bool
    /// True when a provisional navigation started at or after the press.
    var navigationStarted: Bool
    /// True when the page's address or text changed since the press.
    var pageChanged: Bool
    /// True when field-level validation wording appeared.
    var showsValidation: Bool
    /// True when wording that settles the check appeared.
    var statesOutcome: Bool
    /// True when the WebView reported loading at any sample after the press.
    var isLoading: Bool

    static let none = SubmitEvidence(
        clickReturned: false,
        navigationStarted: false,
        pageChanged: false,
        showsValidation: false,
        statesOutcome: false,
        isLoading: false
    )

    /// True when the page has responded to the press in any way.
    var pageResponded: Bool { showsValidation || statesOutcome }
}

/// The one decision a paid submit may never get wrong: press again, or not.
///
/// The rule, as chosen: an automatic second press is allowed only when the app
/// can prove that no request, navigation, page transition, validation response,
/// or result mutation began. If the click command's answer disappeared because
/// a navigation started, the press is "possibly sent" — watched for a result,
/// never repeated.
nonisolated enum SubmitGate {

    /// Whether the evidence proves nothing began, so a second press is safe.
    static func mayPressAgain(_ evidence: SubmitEvidence) -> Bool {
        evidence.clickReturned
            && !evidence.navigationStarted
            && !evidence.pageChanged
            && !evidence.pageResponded
            && !evidence.isLoading
    }

    /// Whether the press may have started a request the app cannot observe.
    ///
    /// The classic case: the click command started a navigation and its answer
    /// was lost, so the app can neither confirm nor deny that the request left.
    static func isPossiblySent(_ evidence: SubmitEvidence) -> Bool {
        !evidence.clickReturned && evidence.navigationStarted
    }

    /// The certainty label for one attempt's history.
    static func certainty(_ evidence: SubmitEvidence) -> SubmitCertainty {
        if evidence.pageResponded {
            return .sent
        }
        if isPossiblySent(evidence) || evidence.navigationStarted {
            return .possiblySent
        }
        if evidence.clickReturned {
            return .notSent
        }
        return .unknown
    }
}
