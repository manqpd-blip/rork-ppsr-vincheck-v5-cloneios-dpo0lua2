import Foundation

@MainActor
@Observable
final class VINCheck: Identifiable {
    let id: UUID
    let vin: String
    let email: String
    let card: TestCard
    /// The concurrency slot this check's browser lane occupies.
    ///
    /// Callers pass only a placeholder; the engine writes the real slot when it
    /// claims a lane from the pool, so a guessed slot can never put two checks
    /// on the same lane.
    var sessionIndex: Int
    var status: CheckStatus
    var startedAt: Date?
    var completedAt: Date?
    var logs: [LogEntry]
    var errorMessage: String?

    /// Set once the engine has handed a verdict back to its caller.
    ///
    /// A cancelled or timed-out attempt used to keep appending log lines and
    /// moving `status` after the app had already recorded an outcome, which is why
    /// a session marked "requeued" could go on to gain "PASS" lines underneath it.
    /// Late writes are dropped instead.
    var isResolved: Bool = false

    /// Position of this check within its batch, for display.
    ///
    /// Distinct from `sessionIndex`, which is only the concurrency slot the check
    /// happened to occupy and repeats across rows.
    var batchPosition: Int?

    /// Whether a stall on this attempt may send the card to the back of the queue.
    ///
    /// Set by whoever built the run, because the budget is *per card per run* and
    /// only the caller knows what this run has already rescued. False on the second
    /// attempt: the card still gets its automatic second press, but a card that
    /// stalls twice is left for a later run rather than circling this one forever.
    var allowsStallRequeue: Bool = true

    /// Which route actually carried this attempt.
    ///
    /// Written by the web session when it authorizes the page load, so it
    /// records what really happened rather than what the mode said should. The
    /// card's result copies it, which is how a verdict reached over a fallback
    /// stays identifiable afterwards.
    var route: RouteStamp?

    /// The attempt's phase-by-phase timing record.
    ///
    /// Timings, statuses and classifications. It holds no card values simply
    /// because it is a record of *when* things happened rather than of what was
    /// sent — not because anything is being withheld from it.
    var timeline: AttemptTimeline?

    /// What the page was classified as, for the reason behind the outcome.
    var responseCategory: ResponseCategory = .unknown

    /// How certain the app is that the paid submit actually left the device.
    var submitCertainty: SubmitCertainty = .unknown

    /// Which browser lane carried this attempt, 1-based.
    var laneIndex: Int = 0

    /// How many page-load retries this attempt used.
    var pageLoadRetries: Int = 0

    /// The page zoom this attempt used, for the live session row.
    var pageZoomLabel: String?

    /// The browser identity this attempt sent, for the live session row.
    var browserIdentityLabel: String?

    /// The tracking-protection level this attempt ran under.
    var trackingProtectionLabel: String?

    /// The current phase's wording, for the live session row.
    var phaseName: String?

    /// When the phase last changed, so the row can show its elapsed time.
    var phaseChangedAt: Date?

    var expiryMonth: String { card.expiryMonth }
    var expiryYear: String { card.expiryYear }
    var cvv: String { card.cvv }

    init(vin: String, email: String, card: TestCard, sessionIndex: Int) {
        self.id = UUID()
        self.vin = vin
        self.email = email
        self.card = card
        self.sessionIndex = sessionIndex
        self.status = .queued
        self.logs = []
    }

    /// Appends a log line unless this check has already been resolved.
    func appendLog(_ entry: LogEntry) {
        guard !isResolved else { return }
        logs.append(entry)
    }

    /// What to show as the session's number: its place in the run when known,
    /// falling back to the concurrency slot.
    var displayIndex: Int {
        batchPosition ?? sessionIndex
    }

    var duration: TimeInterval? {
        guard let start = startedAt else { return nil }
        let end = completedAt ?? Date()
        return end.timeIntervalSince(start)
    }

    var formattedDuration: String {
        guard let d = duration else { return "—" }
        return String(format: "%.1fs", d)
    }
}
