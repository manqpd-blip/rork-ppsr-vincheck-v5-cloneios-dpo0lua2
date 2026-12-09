import Foundation

/// The pace a sequential tokenisation run keeps.
///
/// Two rhythms live here, because both are about the same thing: the payment
/// service throttles bursts, and a run that hammers it punishes every card
/// behind the throttle.
///
/// - Between cards, a polite and progressive delay: it starts at a base and
///   grows a little with every card processed, so a long run gets slower —
///   never faster — as it goes, and never exceeds a cap that keeps it useful.
/// - After a rate limit, an exponential backoff: the same card is tried again
///   only after a wait that doubles each time, and when the waits run out the
///   run stops and says so rather than hammering a service that has already
///   answered.
///
/// Every wait carries ±25% jitter so a whole fleet of runs never breathe in
/// unison.
nonisolated struct TokenisationPacing: Sendable {
    /// The delay between the first and second card, in milliseconds.
    /// Raised so long runs stay under Pay Advantage burst limits.
    var baseDelayMs: Int = 2_000
    /// How much longer each subsequent inter-card wait grows, in milliseconds.
    var growthMs: Int = 450
    /// The longest inter-card wait, in milliseconds.
    var maxDelayMs: Int = 8_000
    /// How long to wait before retrying a rate-limited card, in milliseconds:
    /// roughly doubling, with a longer schedule so a burst cools off fully.
    var rateLimitBackoffMs: [Int] = [8_000, 16_000, 32_000, 60_000, 90_000]

    /// How many cards the current run has paced past. Reset by `beginRun`.
    private(set) var cardsSeen = 0

    /// Marks a run as started, so its pacing begins from the base again.
    mutating func beginRun() {
        cardsSeen = 0
    }

    /// The wait before the next card, in milliseconds, and counts that one
    /// more card has gone by.
    mutating func nextInterCardDelayMs() -> Int {
        let straight = min(baseDelayMs + growthMs * cardsSeen, maxDelayMs)
        cardsSeen += 1
        return Self.jittered(straight, cap: maxDelayMs)
    }

    /// The wait before retrying a rate-limited card, in milliseconds, after
    /// `attempts` waits have already been served — or nil when the schedule
    /// is exhausted and the run should stop instead of asking again.
    func backoffDelayMs(afterAttempts attempts: Int) -> Int? {
        guard attempts < rateLimitBackoffMs.count else { return nil }
        return Self.jittered(rateLimitBackoffMs[attempts], cap: 60_000)
    }

    /// Applies ±25% jitter, clamped to `cap`.
    private static func jittered(_ milliseconds: Int, cap: Int) -> Int {
        let jittered = Double(milliseconds) * Double.random(in: 0.75...1.25)
        return min(Int(jittered.rounded()), cap)
    }
}
