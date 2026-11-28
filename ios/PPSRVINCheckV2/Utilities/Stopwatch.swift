import Foundation

/// Monotonic elapsed-time measurement.
///
/// `Date()` is wall-clock time: it can jump forwards or backwards whenever the
/// system clock is adjusted (NTP sync, timezone/DST change, manual change).
/// Subtracting two `Date`s across a network request can therefore report a
/// nonsensical — even negative — latency. `ContinuousClock` only ever moves
/// forward, so every duration surfaced to the user is measured with it.
nonisolated struct Stopwatch: Sendable {
    private let start: ContinuousClock.Instant

    init() {
        start = ContinuousClock.now
    }

    /// Time elapsed since this stopwatch was created.
    var elapsed: Duration {
        ContinuousClock.now - start
    }

    /// Time elapsed in whole milliseconds, never negative.
    var elapsedMs: Int {
        Self.milliseconds(from: elapsed)
    }

    /// Time elapsed in fractional seconds, suitable for comparing against a
    /// `TimeInterval` timeout budget.
    var elapsedSeconds: Double { elapsed.inSeconds }

    /// Converts a `Duration` to whole milliseconds, clamped at zero.
    static func milliseconds(from duration: Duration) -> Int {
        let parts = duration.components
        let millis = parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000
        return millis > 0 ? Int(millis) : 0
    }
}

extension Duration {
    /// This duration in fractional seconds, for comparing against a
    /// `TimeInterval` budget without losing the part under a second.
    var inSeconds: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
