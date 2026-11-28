import Foundation

nonisolated struct CardTestResult: Identifiable, Sendable {
    let id: UUID
    let timestamp: Date
    let success: Bool
    let vin: String
    let duration: TimeInterval
    let errorMessage: String?

    /// True when the attempt ended without a verdict and the card went back into
    /// the queue (timeout, cancellation, connection failure, unclear response).
    ///
    /// Requeued attempts used to be recorded nowhere at all, so a card that had
    /// burned six paid searches looked untouched. They are kept now, but must be
    /// counted separately: a requeue says nothing about whether the card works.
    let requeued: Bool

    /// Which route actually carried this attempt.
    ///
    /// Optional because attempts recorded before the app tracked this exist in
    /// everyone's stored history, and an absent stamp is honest about not
    /// knowing rather than guessing the mode that happens to be set now.
    let route: RouteStamp?

    /// Scrubbed phase timings for this attempt, when recorded.
    ///
    /// Optional for the same reason as `route`: attempts stored before the
    /// timeline existed have none, and that is the truth.
    let timeline: AttemptTimeline?

    /// The outcome's raw value, for the run summary's category counts.
    let outcome: String?

    init(
        success: Bool,
        vin: String,
        duration: TimeInterval,
        errorMessage: String? = nil,
        requeued: Bool = false,
        route: RouteStamp? = nil,
        timeline: AttemptTimeline? = nil,
        outcome: String? = nil,
        timestamp: Date? = nil
    ) {
        self.id = UUID()
        self.timestamp = timestamp ?? Date()
        self.success = success
        self.vin = vin
        self.duration = duration
        self.errorMessage = errorMessage
        self.requeued = requeued
        self.route = route
        self.timeline = timeline
        self.outcome = outcome
    }

    /// True when this attempt actually settled whether the card works.
    var isConclusive: Bool {
        !requeued
    }

    var formattedDuration: String {
        String(format: "%.1fs", duration)
    }

    var formattedDate: String {
        timestamp.formatted(DateFormatting.mediumDateTime)
    }

    var formattedTime: String {
        timestamp.formatted(DateFormatting.clockTime)
    }

    /// True when this attempt did not go out on the route that was picked.
    var tookFallback: Bool {
        guard let route else { return false }
        return !route.isPreferred
    }

    /// The one-line technical summary, for the attempt detail row.
    var technicalSummary: String? {
        timeline?.technicalLine
    }
}
