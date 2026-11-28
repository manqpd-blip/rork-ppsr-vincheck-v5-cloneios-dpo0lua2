import Foundation

/// How the upcoming queue is ordered before a run takes it.
nonisolated enum QueueSort: String, CaseIterable, Sendable, Identifiable {
    case oldestFirst
    case newestFirst
    case expirySoonest
    case byBank
    case byBin
    case manual

    var id: String { rawValue }

    var label: String {
        switch self {
        case .oldestFirst: "Oldest first"
        case .newestFirst: "Newest first"
        case .expirySoonest: "Expiring soon"
        case .byBank: "By bank"
        case .byBin: "By BIN"
        case .manual: "My order"
        }
    }

    var icon: String {
        switch self {
        case .oldestFirst: "clock.arrow.circlepath"
        case .newestFirst: "arrow.down.to.line"
        case .expirySoonest: "calendar.badge.clock"
        case .byBank: "building.columns.fill"
        case .byBin: "number"
        case .manual: "hand.draw.fill"
        }
    }

    /// One plain sentence for under the chip that is selected.
    var detail: String {
        switch self {
        case .oldestFirst: "The order the cards arrived."
        case .newestFirst: "The last import goes next."
        case .expirySoonest: "Cards closest to expiring go first."
        case .byBank: "Grouped by bank, oldest first."
        case .byBin: "Grouped by BIN, oldest first."
        case .manual: "Drag cards into the order they run."
        }
    }
}

/// Where the queue's chosen order is remembered between launches.
///
/// `UserDefaults` rather than the App Group: nothing outside the app runs the
/// queue, and the widget explicitly should not draw from an order it cannot see.
nonisolated enum QueueOrderStore {
    private static let sortKey = "queue_sort_v1"
    private static let manualKey = "queue_manual_order_v1"
    private static let skippedKey = "queue_skipped_v1"

    /// The stored order, or newest-first for an install that has never picked one.
    ///
    /// Newest-first is the default because an import is the moment the queue is
    /// looked at, and the cards just imported are the ones being waited on. A
    /// user who has chosen an order has it written here and keeps it.
    static func loadSort() -> QueueSort {
        guard let raw = UserDefaults.standard.string(forKey: sortKey) else { return .newestFirst }
        return QueueSort(rawValue: raw) ?? .newestFirst
    }

    static func saveSort(_ sort: QueueSort) {
        UserDefaults.standard.set(sort.rawValue, forKey: sortKey)
    }

    static func loadManualOrder() -> [String] {
        UserDefaults.standard.stringArray(forKey: manualKey) ?? []
    }

    static func saveManualOrder(_ ids: [String]) {
        UserDefaults.standard.set(ids, forKey: manualKey)
    }

    static func loadSkipped() -> [String] {
        UserDefaults.standard.stringArray(forKey: skippedKey) ?? []
    }

    static func saveSkipped(_ ids: [String]) {
        UserDefaults.standard.set(ids, forKey: skippedKey)
    }
}
