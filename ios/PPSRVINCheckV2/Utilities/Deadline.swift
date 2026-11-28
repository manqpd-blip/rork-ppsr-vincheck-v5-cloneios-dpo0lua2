import Foundation

/// A single wall-clock budget shared by every phase of one check.
///
/// The engine used to give each phase its own fixed timeout — three page-load
/// attempts at 30s each, plus healing waits, plus a 10s navigation wait — while
/// the caller separately enforced a 30s limit on the whole check. The phase
/// budgets summed to well over 90s, so any check that needed even one page-load
/// retry was guaranteed to be killed before it could reach the submit button.
/// Those cards were requeued forever and could never succeed.
///
/// Passing one deadline down means a phase can only ever ask for time that is
/// genuinely left, and `reserving:` lets an early phase leave room for the ones
/// that still have to run.
nonisolated struct Deadline: Sendable {
    private let expiry: ContinuousClock.Instant

    init(seconds: TimeInterval) {
        expiry = ContinuousClock.now.advanced(by: .seconds(seconds))
    }

    var hasExpired: Bool {
        ContinuousClock.now >= expiry
    }

    /// Seconds left before the deadline, clamped at zero.
    var remainingSeconds: TimeInterval {
        let remaining = ContinuousClock.now.duration(to: expiry)
        guard remaining > .zero else { return 0 }
        let parts = remaining.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    /// How long a single phase may take.
    ///
    /// - Parameters:
    ///   - limit: The most this phase should ever use, even with a large budget.
    ///   - reserving: Time to leave for the phases that come after this one.
    /// - Returns: A non-negative allowance. Zero means there is no time left and
    ///   the caller should stop rather than start work it cannot finish.
    func allowance(limit: TimeInterval, reserving reserve: TimeInterval = 0) -> TimeInterval {
        let usable = remainingSeconds - reserve
        guard usable > 0 else { return 0 }
        return Swift.min(limit, usable)
    }

    /// True when enough time remains to be worth starting another attempt.
    func hasRoom(for required: TimeInterval) -> Bool {
        remainingSeconds > required
    }
}
