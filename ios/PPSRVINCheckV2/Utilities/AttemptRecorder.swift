import Foundation

/// Records one attempt's phase offsets, in milliseconds since the attempt began.
///
/// A reference type on purpose: the engine passes it into the check arm of the
/// task group and reads it back after the race settles, so every phase mark
/// lands in one place whatever the outcome.
@MainActor
final class AttemptRecorder {
    private let start: ContinuousClock.Instant = ContinuousClock.now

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

    /// The phase that was running when the budget ran out, if known.
    var timeoutPhase: String?

    /// A URL's query and fragment can carry card data the page echoed back —
    /// the timeline keeps where the attempt ended, not the parameters it showed.
    private static func scrubbedFinalURL(_ raw: String) -> String {
        guard !raw.isEmpty, var components = URLComponents(string: raw) else { return raw }
        components.query = nil
        components.fragment = nil
        return components.string ?? raw
    }

    func elapsedMs() -> Int {
        let elapsed = start.duration(to: .now)
        let parts = elapsed.components
        return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
    }

    /// The finished timeline, with everything the caller knows about the attempt.
    func build(
        outcome: CheckOutcome,
        category: ResponseCategory,
        certainty: SubmitCertainty,
        mainStatusCode: Int?,
        redirectCount: Int,
        finalURL: String,
        pageLoadRetries: Int,
        laneIndex: Int
    ) -> AttemptTimeline {
        AttemptTimeline(
            routeAuthorizationMs: routeAuthorizationMs,
            requestStartMs: requestStartMs,
            firstResponseMs: firstResponseMs,
            firstContentMs: firstContentMs,
            navigationFinishMs: navigationFinishMs,
            formReadyMs: formReadyMs,
            fieldsVerifiedMs: fieldsVerifiedMs,
            submitStartMs: submitStartMs,
            responseMovementMs: responseMovementMs,
            verdictVisibleMs: verdictVisibleMs,
            captureCompleteMs: captureCompleteMs,
            totalMs: elapsedMs(),
            mainStatusCode: mainStatusCode,
            redirectCount: redirectCount,
            finalURL: Self.scrubbedFinalURL(finalURL),
            routeGeneration: NetworkController.shared.routeGeneration,
            pageLoadRetries: pageLoadRetries,
            submitCertainty: certainty,
            laneIndex: laneIndex,
            category: category,
            outcome: outcome.rawValue,
            timeoutPhase: timeoutPhase
        )
    }
}
