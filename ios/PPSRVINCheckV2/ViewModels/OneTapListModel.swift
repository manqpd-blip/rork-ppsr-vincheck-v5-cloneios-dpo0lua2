import Foundation
import SwiftUI
import UIKit

/// The state behind the one-tap list: marks, order, search, selection and the
/// short-lived copy feedback.
///
/// Deliberately holds no reference to `AutomationViewModel`. The lines themselves
/// are derived from whatever cards it is handed, so this object can never disagree
/// with the card store about what is working — it has no opinion of its own to
/// disagree with. Anything that changes a card (retest, requeue) is left to the view
/// model where the rest of that logic already lives.
@Observable
@MainActor
final class OneTapListModel {
    /// How long a copied row stays lit.
    static let flashDuration: Duration = .milliseconds(1_200)

    /// How long a confirmation toast stays up.
    static let toastDuration: Duration = .milliseconds(2_200)

    /// Steps of marking and reordering that can be taken back.
    private static let historyLimit = 50

    var search: String = ""
    var isSelecting: Bool = false
    var selection: Set<String> = []

    /// Whether the user has asked for reorder mode.
    ///
    /// Held as a request rather than a fact, because whether the handles belong on
    /// screen is not up to the request alone — see `isReordering`.
    private var reorderingRequested: Bool = false

    /// True when the drag handles are up.
    ///
    /// Derived from the request *and* whether a drag could do anything, so typing in
    /// the search box or changing the sort takes the handles away rather than leaving
    /// them there refusing every drag, and clearing the search gives them back.
    var isReordering: Bool {
        get { reorderingRequested && canReorder }
        set { reorderingRequested = newValue }
    }

    var sort: OneTapSort {
        didSet {
            guard sort != oldValue else { return }
            OneTapListStore.saveSort(sort)
        }
    }

    var columnMode: Bool {
        didSet {
            guard columnMode != oldValue else { return }
            OneTapListStore.saveColumnMode(columnMode)
        }
    }

    /// A filtered list is a partial view; `canReorder` refuses drags inside one.
    var filter: LineMark?

    private(set) var marks: [String: LineMark]
    private(set) var manualOrder: [String]

    /// The row currently lit by a copy, if any.
    private(set) var flashedLineID: String?

    /// The cell currently lit, or `nil` when the whole row is lit.
    private(set) var flashedColumn: CardLineColumn?

    private(set) var toast: String?

    /// Bumped on every copy so views can hang haptics off it.
    private(set) var copyCount: Int = 0

    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var flashTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    /// Marks and manual order together, so undo restores a consistent pair.
    private struct Snapshot {
        let marks: [String: LineMark]
        let order: [String]
    }

    init() {
        self.marks = OneTapListStore.loadMarks()
        self.manualOrder = OneTapListStore.loadOrder()
        self.sort = OneTapListStore.loadSort()
        self.columnMode = OneTapListStore.loadColumnMode()
    }

    // MARK: - Deriving the list

    /// Every working card as a line, in the current sort order.
    ///
    /// This is the whole list: search and filter are applied separately, because an
    /// export has to ignore both.
    func lines(from cards: [TestCard]) -> [CardLine] {
        sortedLines(cards.map(CardLine.init(card:)))
    }

    /// The lines actually on screen, after the filter and the search box.
    func visibleLines(from lines: [CardLine]) -> [CardLine] {
        var result = lines
        if let filter {
            result = result.filter { marks[$0.id] == filter }
        }
        let query = search.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            result = result.filter { $0.text.localizedStandardContains(query) }
        }
        return result
    }

    /// The current order applied to lines that have already been built.
    ///
    /// Kept separate from `lines(from:)` so the ordering rules can be checked
    /// without standing up cards, and so the sort runs in exactly one place.
    func sortedLines(_ lines: [CardLine]) -> [CardLine] {
        // Export order is the baseline every other order tie-breaks against, so a
        // sort can never shuffle two otherwise-equal lines on each redraw.
        let exportIndex = Dictionary(
            lines.enumerated().map { ($1.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        switch sort {
        case .recent:
            let ranks = Dictionary(
                manualOrder.enumerated().map { ($1, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            // Anything dragged keeps its place; anything that passed since the drag
            // has no rank and joins the end, which is where the newest belongs.
            return lines.sorted { lhs, rhs in
                let left = ranks[lhs.id]
                let right = ranks[rhs.id]
                switch (left, right) {
                case let (l?, r?): return l == r ? exportIndex[lhs.id, default: 0] < exportIndex[rhs.id, default: 0] : l < r
                case (nil, _?): return false
                case (_?, nil): return true
                case (nil, nil): return exportIndex[lhs.id, default: 0] < exportIndex[rhs.id, default: 0]
                }
            }
        case .alphabetical:
            return lines.sorted { $0.text.localizedStandardCompare($1.text) == .orderedAscending }
        case .newestPass:
            return lines.sorted { lhs, rhs in
                switch (lhs.lastPassedAt, rhs.lastPassedAt) {
                case let (l?, r?): return l == r ? exportIndex[lhs.id, default: 0] < exportIndex[rhs.id, default: 0] : l > r
                case (nil, _?): return false
                case (_?, nil): return true
                case (nil, nil): return exportIndex[lhs.id, default: 0] < exportIndex[rhs.id, default: 0]
                }
            }
        case .brand:
            return lines.sorted { lhs, rhs in
                if lhs.brand != rhs.brand {
                    return lhs.brand.rawValue.localizedStandardCompare(rhs.brand.rawValue) == .orderedAscending
                }
                return lhs.text.localizedStandardCompare(rhs.text) == .orderedAscending
            }
        }
    }

    // MARK: - Marks

    func mark(for id: String) -> LineMark? {
        marks[id]
    }

    /// How many lines currently carry each mark, for the filter bar's counts.
    func markCounts(in lines: [CardLine]) -> [LineMark: Int] {
        var counts: [LineMark: Int] = [:]
        for line in lines {
            guard let mark = marks[line.id] else { continue }
            counts[mark, default: 0] += 1
        }
        return counts
    }

    /// Sets a mark outright, or clears it when `mark` is `nil`.
    ///
    /// A call that would change nothing — clearing an unmarked line, or marking a
    /// selection that already carries that mark — is dropped rather than recorded, so
    /// Undo never offers to undo a step the user cannot see the effect of.
    func apply(_ mark: LineMark?, to ids: [String]) {
        let changing = ids.filter { marks[$0] != mark }
        guard !changing.isEmpty else { return }
        recordHistory()
        for id in changing {
            if let mark {
                marks[id] = mark
            } else {
                marks.removeValue(forKey: id)
            }
        }
        OneTapListStore.saveMarks(marks)
    }

    /// Swiping the same mark twice clears it, so a swipe is always reversible by
    /// repeating it rather than hunting for a separate clear action.
    func toggle(_ mark: LineMark, on id: String) {
        apply(marks[id] == mark ? nil : mark, to: [id])
    }

    /// Forgets marks and order entries for cards that no longer exist at all.
    ///
    /// Takes every card id the app holds, not just the working ones: a requeued card
    /// still exists and keeps both its mark and its place for when it passes again.
    /// Only a genuinely deleted card is forgotten — and it is forgotten here, in
    /// memory, as well as on disk, or the next save would write it straight back.
    func prune(keeping ids: Set<String>) {
        let keptMarks = marks.filter { ids.contains($0.key) }
        let keptOrder = manualOrder.filter { ids.contains($0) }
        guard keptMarks.count != marks.count || keptOrder.count != manualOrder.count else { return }
        marks = keptMarks
        manualOrder = keptOrder
        OneTapListStore.saveMarks(marks)
        OneTapListStore.saveOrder(manualOrder)
    }

    /// Forgets a filter whose last line has gone, and selection for lines that left.
    ///
    /// Called when the set of lines changes rather than while drawing, because
    /// mutating state mid-render is how a SwiftUI view starts fighting itself.
    func reconcile(with lines: [CardLine]) {
        let ids = Set(lines.map(\.id))
        if !selection.isEmpty {
            selection = selection.intersection(ids)
            if selection.isEmpty, isSelecting { isSelecting = false }
        }
        if let filter, !lines.contains(where: { marks[$0.id] == filter }) {
            self.filter = nil
        }
    }

    // MARK: - Manual order

    /// True only when a drag would move something the user can actually see.
    var canReorder: Bool {
        sort == .recent && filter == nil && search.trimmingCharacters(in: .whitespaces).isEmpty && !isSelecting
    }

    func move(from offsets: IndexSet, to destination: Int, in lines: [CardLine]) {
        guard canReorder else { return }
        recordHistory()
        var ids = lines.map(\.id)
        ids.move(fromOffsets: offsets, toOffset: destination)
        manualOrder = Self.mergedOrder(visible: ids, previous: manualOrder)
        OneTapListStore.saveOrder(manualOrder)
    }

    /// Folds a freshly dragged order back into the order already remembered.
    ///
    /// A card that is requeued leaves this list but not the app, and it keeps the
    /// place it was dragged to for when it passes again. Writing the visible ids over
    /// the whole order used to forget every absent card, so one drag anywhere sent
    /// every requeued card to the end of the list on its way back.
    ///
    /// Absent entries are anchored to the visible line they sat behind, so they
    /// follow that line wherever it is dragged to.
    nonisolated static func mergedOrder(visible: [String], previous: [String]) -> [String] {
        let present = Set(visible)
        var followers: [String: [String]] = [:]
        var leading: [String] = []
        var anchor: String?

        for id in previous {
            if present.contains(id) {
                anchor = id
            } else if let anchor {
                followers[anchor, default: []].append(id)
            } else {
                // Nothing visible ahead of it, so it stays at the front.
                leading.append(id)
            }
        }

        var result = leading
        for id in visible {
            result.append(id)
            if let trailing = followers[id] {
                result.append(contentsOf: trailing)
            }
        }
        return result
    }

    /// Drops the manual order and returns to plain export order.
    func resetOrder() {
        guard !manualOrder.isEmpty else { return }
        recordHistory()
        manualOrder = []
        OneTapListStore.saveOrder(manualOrder)
        showToast("Back to export order")
    }

    // MARK: - Copying

    func copyLine(_ line: CardLine) {
        write(line.text)
        flash(lineID: line.id, column: nil)
    }

    func copyColumn(_ column: CardLineColumn, of line: CardLine) {
        guard let value = line.columns?.value(for: column) else {
            copyLine(line)
            return
        }
        write(value)
        flash(lineID: line.id, column: column)
    }

    /// A held cell copies the whole line, and says so — a silent difference between
    /// tap and hold would leave the user unsure which of the two landed.
    func copyWholeLine(from line: CardLine) {
        write(line.text)
        flash(lineID: line.id, column: nil)
        showToast("Copied whole line")
    }

    /// Numbered text, in the order the rows appear on screen.
    ///
    /// Separate from the copy action so the numbering can be pinned down by a test
    /// without going anywhere near the system pasteboard.
    func numberedText(for lines: [CardLine]) -> String {
        lines.enumerated()
            .map { "\($0.offset + 1). \($0.element.text)" }
            .joined(separator: "\n")
    }

    /// Numbered copy, in the order the rows appear on screen.
    func copyNumbered(_ lines: [CardLine]) {
        guard !lines.isEmpty else { return }
        write(numberedText(for: lines))
        showToast("Copied \(lines.count) numbered line\(lines.count == 1 ? "" : "s")")
    }

    /// Plain copy with no numbering, used by Copy All and Copy Entire List.
    func copyPlain(_ lines: [CardLine], label: String) {
        guard !lines.isEmpty else { return }
        write(exportText(for: lines))
        showToast("\(label) · \(lines.count) line\(lines.count == 1 ? "" : "s")")
    }

    /// The text an export writes: complete lines, never the split cells.
    func exportText(for lines: [CardLine]) -> String {
        lines.map(\.text).joined(separator: "\n")
    }

    private func write(_ text: String) {
        UIPasteboard.general.string = text
        copyCount += 1
        // The one chokepoint for every copy this list makes, which is why the
        // routing decision is safe to leave here: a whole line raises the pill, a
        // bulk copy or a single cell takes it down. The controller works that out
        // from the text itself rather than from which button was pressed.
        CopiedCardActivityController.shared.copied(text)
    }

    // MARK: - Feedback

    private func flash(lineID: String, column: CardLineColumn?) {
        flashTask?.cancel()
        flashedLineID = lineID
        flashedColumn = column
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: Self.flashDuration)
            guard !Task.isCancelled else { return }
            self?.flashedLineID = nil
            self?.flashedColumn = nil
        }
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: Self.toastDuration)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: - Selection

    func toggleSelection(_ id: String) {
        if selection.contains(id) {
            selection.remove(id)
        } else {
            selection.insert(id)
        }
    }

    func endSelecting() {
        isSelecting = false
        selection.removeAll()
    }

    /// Selected lines in the order they appear on screen, not set order.
    func selectedLines(in lines: [CardLine]) -> [CardLine] {
        lines.filter { selection.contains($0.id) }
    }

    // MARK: - History

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    private func recordHistory() {
        undoStack.append(Snapshot(marks: marks, order: manualOrder))
        if undoStack.count > Self.historyLimit {
            undoStack.removeFirst(undoStack.count - Self.historyLimit)
        }
        redoStack.removeAll()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(Snapshot(marks: marks, order: manualOrder))
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(Snapshot(marks: marks, order: manualOrder))
        restore(next)
    }

    private func restore(_ snapshot: Snapshot) {
        marks = snapshot.marks
        manualOrder = snapshot.order
        OneTapListStore.saveMarks(marks)
        OneTapListStore.saveOrder(manualOrder)
    }
}
