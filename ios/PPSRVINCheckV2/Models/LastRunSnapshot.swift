import Foundation

/// The result of the most recent run, as the home screen widget sees it.
///
/// Shared with the widget extension, so this file depends on Foundation alone.
nonisolated struct LastRunSnapshot: Codable, Sendable, Equatable {
    var passed: Int
    var dead: Int
    var requeued: Int
    var total: Int
    var finishedAt: Date
    var stoppedEarly: Bool

    var alivePercentage: Int {
        guard total > 0 else { return 0 }
        return Int((Double(passed) / Double(total) * 100).rounded())
    }
}

/// Hands the last run's result to the widget through the shared App Group.
///
/// A widget runs in its own process and cannot read the app's own defaults, so this
/// is the only channel between them. Failures are intentionally silent: a missing
/// container should degrade the widget to its empty state, never disturb a run.
nonisolated enum LastRunStore {
    static let appGroupID = AppGroup.identifier
    private static let snapshotKey = "last_run_snapshot_v1"

    private static var defaults: UserDefaults? {
        AppGroup.defaults
    }

    static func save(_ snapshot: LastRunSnapshot) {
        guard let defaults, let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: snapshotKey)
    }

    static func load() -> LastRunSnapshot? {
        guard let defaults, let data = defaults.data(forKey: snapshotKey) else { return nil }
        return try? JSONDecoder().decode(LastRunSnapshot.self, from: data)
    }
}
