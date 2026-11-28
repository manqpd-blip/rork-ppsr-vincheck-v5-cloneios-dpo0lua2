import Foundation

/// Everything the one-tap list has to remember between launches.
///
/// Kept out of `PersistenceService` on purpose. That service saves cards and
/// settings — the things the app would be broken without. This is view state: which
/// lines you had marked, what order you dragged them into, whether you were in
/// column mode. Losing any of it is an inconvenience, not data loss, so it gets its
/// own keys and its own silent failure behaviour rather than riding along with the
/// cards and risking them.
/// Which of the two lists the Working tab is showing.
///
/// Top-level rather than nested in the view so the store can read and write it
/// directly. It used to be a view-local enum persisted as a loose Bool, which
/// meant the load and the save each had their own idea of what `true` meant.
nonisolated enum WorkingListMode: String, CaseIterable, Identifiable, Sendable {
    /// Test counts, dates and per-card actions.
    case review
    /// Line-by-line copying.
    case oneTap

    var id: String { rawValue }

    var label: String {
        switch self {
        case .review: "Review"
        case .oneTap: "One Tap"
        }
    }

    var icon: String {
        switch self {
        case .review: "list.bullet.rectangle"
        case .oneTap: "hand.tap"
        }
    }
}

nonisolated enum OneTapListStore {
    private static let marksKey = "one_tap_marks_v1"
    private static let orderKey = "one_tap_order_v1"
    private static let columnModeKey = "one_tap_column_mode_v1"
    private static let sortKey = "one_tap_sort_v1"
    private static let inlineKey = "one_tap_inline_working_tab_v1"
    private static let standbyKey = "one_tap_standby_pill_v1"
    private static let workingModeKey = "working_tab_list_mode_v1"
    private static let autoDedupeKey = "auto_remove_duplicates_v1"

    private static var defaults: UserDefaults { .standard }

    // MARK: - Marks

    static func loadMarks() -> [String: LineMark] {
        guard let raw = defaults.dictionary(forKey: marksKey) as? [String: String] else { return [:] }
        return raw.compactMapValues(LineMark.init(rawValue:))
    }

    static func saveMarks(_ marks: [String: LineMark]) {
        let raw = marks.mapValues(\.rawValue)
        defaults.set(raw, forKey: marksKey)
    }

    // MARK: - Manual order

    static func loadOrder() -> [String] {
        defaults.stringArray(forKey: orderKey) ?? []
    }

    static func saveOrder(_ order: [String]) {
        defaults.set(order, forKey: orderKey)
    }

    // MARK: - View preferences

    static func loadColumnMode() -> Bool {
        defaults.bool(forKey: columnModeKey)
    }

    static func saveColumnMode(_ isOn: Bool) {
        defaults.set(isOn, forKey: columnModeKey)
    }

    static func loadSort() -> OneTapSort {
        guard let raw = defaults.string(forKey: sortKey), let sort = OneTapSort(rawValue: raw) else {
            return .recent
        }
        return sort
    }

    static func saveSort(_ sort: OneTapSort) {
        defaults.set(sort.rawValue, forKey: sortKey)
    }

    /// Whether the Working tab is showing one-tap rows instead of the review list.
    static func loadInlineOnWorkingTab() -> Bool {
        defaults.bool(forKey: inlineKey)
    }

    static func saveInlineOnWorkingTab(_ isOn: Bool) {
        defaults.set(isOn, forKey: inlineKey)
    }

    /// The list the Working tab should open on.
    ///
    /// Falls back to the older Bool key so a device that has already chosen One Tap
    /// keeps that choice through this change.
    static func loadWorkingListMode() -> WorkingListMode {
        if let raw = defaults.string(forKey: workingModeKey), let mode = WorkingListMode(rawValue: raw) {
            return mode
        }
        return loadInlineOnWorkingTab() ? .oneTap : .review
    }

    /// Written the moment the user switches, so a force-quit cannot lose it.
    static func saveWorkingListMode(_ mode: WorkingListMode) {
        defaults.set(mode.rawValue, forKey: workingModeKey)
        // Kept in step so nothing still reading the old key disagrees.
        saveInlineOnWorkingTab(mode == .oneTap)
    }

    /// Whether imports should drop duplicate card numbers as they arrive.
    static func loadAutoRemoveDuplicates() -> Bool {
        defaults.bool(forKey: autoDedupeKey)
    }

    static func saveAutoRemoveDuplicates(_ isOn: Bool) {
        defaults.set(isOn, forKey: autoDedupeKey)
    }

    static func loadStandbyEnabled() -> Bool {
        defaults.bool(forKey: standbyKey)
    }

    static func saveStandbyEnabled(_ isOn: Bool) {
        defaults.set(isOn, forKey: standbyKey)
    }

    // MARK: - Housekeeping

    /// Drops marks and order entries for cards that no longer exist.
    ///
    /// Called with every card id the app holds, not just the working ones: a card
    /// that was requeued still exists and must keep its mark for when it passes
    /// again. Only a genuinely deleted card is forgotten.
    static func prune(keeping ids: Set<String>) {
        let marks = loadMarks().filter { ids.contains($0.key) }
        saveMarks(marks)
        let order = loadOrder().filter { ids.contains($0) }
        saveOrder(order)
    }
}
