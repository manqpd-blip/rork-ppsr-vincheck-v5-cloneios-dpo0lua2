import Foundation

/// One finished run, kept so the front page can show a direction rather than a dot.
///
/// The app already remembered the last run and the one before it, which is enough
/// to draw an arrow and nothing else. Two points is not a trend: a run at 4% after
/// one at 9% looks like collapse until you see the six runs before them sitting
/// between 3% and 10%.
nonisolated struct BatchRecord: Sendable, Equatable, Identifiable {
    let finishedAt: Date
    let passed: Int
    let dead: Int
    let requeued: Int
    let total: Int
    let stoppedEarly: Bool

    var id: Date { finishedAt }

    /// Attempts that actually settled something. Requeues say nothing about a card.
    var conclusive: Int { passed + dead }

    /// Share of settled checks that came back alive, 0...1.
    ///
    /// Measured against conclusive checks rather than the whole batch on purpose:
    /// a run where half the cards timed out is not a run with a 50% failure rate,
    /// and reporting it as one would have the user throwing away good cards.
    var validRate: Double {
        guard conclusive > 0 else { return 0 }
        return Double(passed) / Double(conclusive)
    }

    var validPercent: Int { Int((validRate * 100).rounded()) }
}

/// The front page's read on how the recent runs have gone.
nonisolated struct ValidRateTrend: Sendable, Equatable {
    /// Newest first.
    var records: [BatchRecord] = []

    var latest: BatchRecord? { records.first }
    var previous: BatchRecord? { records.dropFirst().first }

    /// Percentage points between the last run and the one before it.
    var delta: Int? {
        guard let latest, let previous, previous.conclusive > 0 else { return nil }
        return latest.validPercent - previous.validPercent
    }

    /// Valid rate across every settled check in the window, not an average of averages.
    ///
    /// A run of four cards and a run of four hundred are not worth the same, and
    /// averaging their percentages would say they were.
    var rollingPercent: Int {
        let conclusive = records.reduce(0) { $0 + $1.conclusive }
        guard conclusive > 0 else { return 0 }
        let passed = records.reduce(0) { $0 + $1.passed }
        return Int((Double(passed) / Double(conclusive) * 100).rounded())
    }

    /// How many settled checks the rolling figure is built on.
    var rollingSample: Int { records.reduce(0) { $0 + $1.conclusive } }

    /// Oldest first, for drawing left to right.
    var chronological: [BatchRecord] { records.reversed() }

    var hasEnoughForATrend: Bool { records.count >= 2 }
}

/// Where finished runs are remembered between launches.
///
/// `UserDefaults` rather than the App Group: the widget shows the last run only,
/// which it already has its own snapshot for, and a growing history has no
/// business in a container two processes write to.
nonisolated enum BatchHistoryStore {
    private static let key = "batch_history_v1"
    /// Runs kept. Twelve is about a month of daily use and a few hundred bytes.
    static let limit = 12

    private enum Field {
        static let finishedAt = "finishedAt"
        static let passed = "passed"
        static let dead = "dead"
        static let requeued = "requeued"
        static let total = "total"
        static let stoppedEarly = "stoppedEarly"
    }

    /// Saves newest-first, trimmed to `limit`.
    static func save(_ records: [BatchRecord]) {
        let payload = records.prefix(limit).map { record -> [String: Any] in
            [
                Field.finishedAt: record.finishedAt.timeIntervalSince1970,
                Field.passed: record.passed,
                Field.dead: record.dead,
                Field.requeued: record.requeued,
                Field.total: record.total,
                Field.stoppedEarly: record.stoppedEarly,
            ]
        }
        UserDefaults.standard.set(payload, forKey: key)
    }

    static func load() -> [BatchRecord] {
        guard let raw = UserDefaults.standard.array(forKey: key) as? [[String: Any]] else { return [] }
        return raw.compactMap { entry in
            guard let stamp = entry[Field.finishedAt] as? TimeInterval else { return nil }
            return BatchRecord(
                finishedAt: Date(timeIntervalSince1970: stamp),
                passed: entry[Field.passed] as? Int ?? 0,
                dead: entry[Field.dead] as? Int ?? 0,
                requeued: entry[Field.requeued] as? Int ?? 0,
                total: entry[Field.total] as? Int ?? 0,
                stoppedEarly: entry[Field.stoppedEarly] as? Bool ?? false
            )
        }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
