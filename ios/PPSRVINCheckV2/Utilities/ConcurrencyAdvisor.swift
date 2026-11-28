import Foundation

/// A measured suggestion for how many checks to run at once.
///
/// The user's concurrency setting is a ceiling, never overridden. This is the
/// active recommendation shown beside it, derived from the device's memory,
/// the last run's median attempt time, and any server pressure the run just
/// saw — the same evidence the pacer uses, so the two can never disagree.
nonisolated enum ConcurrencyAdvisor {

    /// - Parameters:
    ///   - memoryBytes: `ProcessInfo.processInfo.physicalMemory`.
    ///   - medianSeconds: The last run's median attempt duration, when known.
    ///   - cooldownActive: Whether the pacer is currently holding the queue.
    ///   - ceiling: The user's configured maximum.
    /// - Returns: 1...ceiling.
    static func recommendation(
        memoryBytes: UInt64,
        medianSeconds: TimeInterval?,
        cooldownActive: Bool,
        ceiling: Int
    ) -> Int {
        let ceiling = max(1, ceiling)

        // Memory first: WebKit lanes are the dominant cost per slot.
        var base: Int
        let gb = Double(memoryBytes) / 1_000_000_000
        switch gb {
        case ..<3: base = 2
        case ..<6: base = 3
        default: base = 4
        }

        // A slow site is best met with fewer, faster-finishing lanes than with
        // more lanes competing for the same slow responses.
        if let medianSeconds, medianSeconds >= 45 {
            base -= 1
        }

        // Server pressure: keep the queue intact, do not widen the tap.
        if cooldownActive {
            base = 1
        }

        return min(ceiling, max(1, base))
    }
}
