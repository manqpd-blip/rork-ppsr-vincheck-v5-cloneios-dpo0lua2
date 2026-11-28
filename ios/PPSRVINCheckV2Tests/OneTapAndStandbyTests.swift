//
//  Split from PPSRVINCheckV2Tests.swift so the test macros in each
//  suite expand and compile in parallel rather than one file at a time.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

@MainActor
struct OneTapListTests {
    private func line(
        _ id: String,
        _ text: String,
        brand: CardBrand = .visa,
        passedAt: Date? = nil
    ) -> CardLine {
        CardLine(id: id, text: text, brand: brand, lastPassedAt: passedAt)
    }

    /// A model with no remembered marks or manual order.
    private func freshModel() -> OneTapListModel {
        OneTapListStore.prune(keeping: [])
        let model = OneTapListModel()
        model.sort = .recent
        model.search = ""
        model.filter = nil
        return model
    }

    private var sample: [CardLine] {
        [
            line("c", "4111111111111113|09|27|123", brand: .visa, passedAt: Date(timeIntervalSince1970: 300)),
            line("a", "3782822463100051|01|28|1234", brand: .amex, passedAt: Date(timeIntervalSince1970: 100)),
            line("b", "5500005555555559|12|26|999", brand: .mastercard, passedAt: Date(timeIntervalSince1970: 200)),
        ]
    }

    @Test func batchCopyIsNumberedInScreenOrderWithWholeLines() {
        let model = freshModel()
        let text = model.numberedText(for: sample)
        #expect(text == """
        1. 4111111111111113|09|27|123
        2. 3782822463100051|01|28|1234
        3. 5500005555555559|12|26|999
        """)
    }

    /// An export is the list, not a view of it.
    @Test func exportIgnoresSearchAndFilter() {
        let model = freshModel()
        model.apply(.flag, to: ["a"])
        model.filter = .flag
        model.search = "3782"

        #expect(model.visibleLines(from: sample).count == 1)
        // The full list is what an export is handed, regardless of the two above.
        #expect(model.exportText(for: sample).components(separatedBy: "\n").count == 3)
        #expect(!model.exportText(for: sample).contains(". "))
    }

    @Test func recentOrderIsExportOrderUntilSomethingIsDragged() {
        let model = freshModel()
        #expect(model.lines(from: []).isEmpty)

        // With no manual order, Recent must not reshuffle anything.
        let ordered = model.sortedLines(sample)
        #expect(ordered.map(\.id) == ["c", "a", "b"])
    }

    @Test func draggingIsRememberedAndNewLinesJoinTheEnd() {
        let model = freshModel()
        model.move(from: IndexSet(integer: 2), to: 0, in: sample)
        #expect(model.manualOrder == ["b", "c", "a"])

        // A card that passes after the drag has no rank, so it lands last rather
        // than jumping to the front of a hand-made order.
        let withNewcomer = sample + [line("d", "4000000000000002|03|29|321")]
        #expect(model.sortedLines(withNewcomer).map(\.id) == ["b", "c", "a", "d"])
    }

    @Test func reorderingIsRefusedWhenLinesAreHidden() {
        let model = freshModel()
        #expect(model.canReorder)

        model.search = "4111"
        #expect(!model.canReorder)
        model.search = ""

        model.apply(.check, to: ["a"])
        model.filter = .check
        #expect(!model.canReorder)
        model.filter = nil

        model.sort = .alphabetical
        #expect(!model.canReorder)
        model.sort = .recent

        model.isSelecting = true
        #expect(!model.canReorder)
    }

    /// The handles used to stay up over a searched or filtered list and refuse every
    /// drag, which looked like the feature was broken rather than unavailable.
    @Test func theDragHandlesGoAwayTheMomentADragWouldDoNothing() {
        let model = freshModel()
        model.isReordering = true
        #expect(model.isReordering)

        model.search = "4111"
        #expect(!model.isReordering)

        // Whole list again, so the mode the user turned on is back.
        model.search = ""
        #expect(model.isReordering)

        model.sort = .brand
        #expect(!model.isReordering)
        model.sort = .recent

        model.filter = .check
        #expect(!model.isReordering)
        model.filter = nil

        // Turning it off has to stick even though a drag would be allowed.
        model.isReordering = false
        #expect(model.canReorder)
        #expect(!model.isReordering)
    }

    /// A card that is requeued leaves the list but not the app, and it keeps the
    /// place it was dragged to for when it passes again.
    @Test func aRequeuedCardKeepsItsDraggedPlace() {
        let model = freshModel()
        // Dragged to the front of the list, where the user wants it.
        model.move(from: IndexSet(integer: 1), to: 3, in: sample)
        #expect(model.manualOrder == ["c", "b", "a"])

        // "c" is requeued, so only two lines are left to drag. Rearranging those two
        // must not forget where "c" sat.
        let working = sample.filter { $0.id != "c" }
        model.move(from: IndexSet(integer: 0), to: 2, in: model.sortedLines(working))
        #expect(model.manualOrder == ["c", "a", "b"])

        // It passes again: back to the front it was dragged to. Dropping absent cards
        // from the order would have landed it last, behind everything else.
        #expect(model.sortedLines(sample).map(\.id) == ["c", "a", "b"])
    }

    @Test func anAbsentLineFollowsTheLineItSatBehind() {
        // "gone" is anchored to "a"; dragging "a" to the end takes it along.
        let merged = OneTapListModel.mergedOrder(
            visible: ["b", "a"],
            previous: ["a", "gone", "b"]
        )
        #expect(merged == ["b", "a", "gone"])

        // With nothing visible ahead of it, it stays at the front.
        #expect(OneTapListModel.mergedOrder(visible: ["a"], previous: ["gone", "a"]) == ["gone", "a"])
    }

    /// A step that changes nothing must not land on the undo stack, or Undo starts
    /// offering to undo something the user cannot see the effect of.
    @Test func aMarkChangeThatChangesNothingIsNotAStep() {
        let model = freshModel()
        model.apply(nil, to: ["a", "b"])
        #expect(!model.canUndo)

        model.apply(.good, to: ["a"])
        #expect(model.canUndo)

        // Same mark over the same line: nothing to record.
        model.apply(.good, to: ["a"])
        model.undo()
        #expect(model.mark(for: "a") == nil)
        #expect(!model.canUndo)
    }

    /// A deleted card is forgotten in memory as well as on disk, or the next save
    /// would write its mark straight back.
    @Test func pruningForgetsDeletedCardsInMemoryToo() {
        let model = freshModel()
        model.apply(.flag, to: ["a"])
        model.move(from: IndexSet(integer: 2), to: 0, in: sample)

        model.prune(keeping: ["b", "c"])
        #expect(model.mark(for: "a") == nil)
        #expect(model.manualOrder == ["b", "c"])

        let reopened = OneTapListModel()
        #expect(reopened.mark(for: "a") == nil)
        OneTapListStore.prune(keeping: [])
    }

    /// A drag that arrived while the list was filtered would silently reshuffle
    /// lines the user could not see, so it must not be recorded at all.
    @Test func aRefusedDragChangesNothing() {
        let model = freshModel()
        model.sort = .brand
        model.move(from: IndexSet(integer: 0), to: 2, in: sample)
        #expect(model.manualOrder.isEmpty)
    }

    @Test func theOtherOrdersSortWhatTheyClaimTo() {
        let model = freshModel()

        model.sort = .alphabetical
        #expect(model.sortedLines(sample).map(\.id) == ["a", "c", "b"])

        model.sort = .newestPass
        #expect(model.sortedLines(sample).map(\.id) == ["c", "b", "a"])

        model.sort = .brand
        #expect(model.sortedLines(sample).map(\.id) == ["a", "b", "c"])
    }

    @Test func swipingTheSameMarkTwiceClearsIt() {
        let model = freshModel()
        model.toggle(.good, on: "a")
        #expect(model.mark(for: "a") == .good)

        model.toggle(.good, on: "a")
        #expect(model.mark(for: "a") == nil)

        // A different mark replaces rather than clears.
        model.toggle(.flag, on: "a")
        model.toggle(.check, on: "a")
        #expect(model.mark(for: "a") == .check)
    }

    @Test func marksSurviveANewModelBeingBuilt() {
        let model = freshModel()
        model.apply(.highlight, to: ["b"])

        // Stands in for a relaunch: a fresh model reads the same stored marks.
        let reopened = OneTapListModel()
        #expect(reopened.mark(for: "b") == .highlight)
        OneTapListStore.prune(keeping: [])
    }

    @Test func theFilterClearsItselfWhenItsLastLineIsGone() {
        let model = freshModel()
        model.apply(.flag, to: ["a"])
        model.filter = .flag
        #expect(model.markCounts(in: sample)[.flag] == 1)

        // The flagged card stops being a working card, so the filter has nothing
        // left to show and would otherwise strand an empty list.
        let remaining = sample.filter { $0.id != "a" }
        model.reconcile(with: remaining)
        #expect(model.filter == nil)
    }

    @Test func selectionForgetsLinesThatLeaveTheList() {
        let model = freshModel()
        model.isSelecting = true
        model.toggleSelection("a")
        model.toggleSelection("b")

        model.reconcile(with: sample.filter { $0.id == "b" })
        #expect(model.selection == ["b"])

        // Losing the last selected line ends select mode rather than leaving an
        // action bar hovering over nothing.
        model.reconcile(with: [])
        #expect(model.selection.isEmpty)
        #expect(!model.isSelecting)
    }

    @Test func selectedLinesComeBackInScreenOrder() {
        let model = freshModel()
        model.selection = ["b", "c"]
        // Set order is meaningless, so the numbering has to come from the rows.
        #expect(model.selectedLines(in: sample).map(\.id) == ["c", "b"])
    }

    @Test func undoCoversMarksAndManualOrderTogether() {
        let model = freshModel()
        #expect(!model.canUndo)

        model.apply(.good, to: ["a"])
        model.move(from: IndexSet(integer: 2), to: 0, in: sample)
        #expect(model.canUndo)

        model.undo()
        #expect(model.manualOrder.isEmpty)
        #expect(model.mark(for: "a") == .good)

        model.undo()
        #expect(model.mark(for: "a") == nil)
        #expect(!model.canUndo)

        model.redo()
        #expect(model.mark(for: "a") == .good)
        OneTapListStore.prune(keeping: [])
    }
}

// MARK: - The standby pill

/// The pill is opt-in and cannot update itself once the app is closed, so its
/// wording has to admit which of the two it is doing.
struct StandbyActivityStateTests {
    private func state(count: Int, line: String, isLive: Bool) -> StandbyActivityAttributes.ContentState {
        StandbyActivityAttributes.ContentState(
            workingCount: count,
            newestLine: line,
            isLive: isLive,
            updatedAt: Date()
        )
    }

    @Test func countsReadNaturallyAtOne() {
        #expect(state(count: 1, line: "x", isLive: true).headline == "1 card ready to copy")
        #expect(state(count: 4, line: "x", isLive: true).headline == "4 cards ready to copy")
    }

    @Test func aParkedPillDoesNotPretendToBeCurrent() {
        #expect(state(count: 4, line: "x", isLive: true).subheadline == "Tap to open the one tap list")
        // Closed app: this figure is the last one known, and says so.
        #expect(state(count: 4, line: "x", isLive: false).subheadline == "Last seen when you left the app")
    }

    @Test func anEmptyLineIsNotDrawn() {
        #expect(!state(count: 2, line: "", isLive: true).hasLine)
        #expect(state(count: 2, line: "4111111111111111|09|27|123", isLive: true).hasLine)
    }

    /// Two switches govern this pill and they live in different places, so a refusal
    /// has to name the one that has to change rather than accepting the tap.
    @Test func aRefusalNamesTheSwitchThatHasToChange() {
        #expect(StandbyPillAvailability.blockedReason(
            appSwitchOn: false,
            systemAllows: true,
            workingCount: 3
        ) == "Turn on Live Activities in this app's Settings")

        #expect(StandbyPillAvailability.blockedReason(
            appSwitchOn: true,
            systemAllows: false,
            workingCount: 3
        ) == "Live Activities are off in iOS Settings")

        #expect(StandbyPillAvailability.blockedReason(
            appSwitchOn: true,
            systemAllows: true,
            workingCount: 0
        ) == "Nothing to show until a card passes")

        // Everything in place: no reason to give.
        #expect(StandbyPillAvailability.blockedReason(
            appSwitchOn: true,
            systemAllows: true,
            workingCount: 1
        ) == nil)
    }

    @Test func theStandbyLinkIsToldApartFromTheRunLinks() throws {
        let list = try #require(RunDeepLink.oneTapList)
        #expect(RunDeepLink.isOneTapList(list))
        #expect(!RunDeepLink.isActiveRun(list))
        #expect(!RunDeepLink.isLastRun(list))

        let run = try #require(RunDeepLink.activeRun)
        #expect(!RunDeepLink.isOneTapList(run))
    }

    /// The ring is three arcs rather than one bar, so the shares have to add up to
    /// the batch — not to the number completed.
    @Test func theRingSplitsTheBatchIntoItsThreeOutcomes() {
        let state = RunActivityAttributes.ContentState(
            completed: 10,
            total: 20,
            passed: 6,
            dead: 3,
            requeued: 1,
            phase: .running,
            settledAt: nil
        )
        let arcs = state.arcFractions
        #expect(arcs.passed == 0.3)
        #expect(arcs.dead == 0.15)
        #expect(arcs.requeued == 0.05)
        // The three together can never exceed the whole ring.
        #expect(arcs.passed + arcs.dead + arcs.requeued <= 1)

        // An empty queue must not divide by zero.
        let empty = RunActivityAttributes.ContentState(
            completed: 0, total: 0, passed: 0, dead: 0, requeued: 0, phase: .running, settledAt: nil
        )
        #expect(empty.arcFractions == (0, 0, 0))
    }

    @Test func thePhaseWordFitsWhereTheHeadlineWouldNot() {
        func word(_ phase: RunActivityAttributes.Phase, completed: Int = 5, total: Int = 10) -> String {
            RunActivityAttributes.ContentState(
                completed: completed, total: total, passed: completed, dead: 0, requeued: 0,
                phase: phase, settledAt: nil
            ).phaseWord
        }
        #expect(word(.running) == "Running")
        #expect(word(.paused) == "Paused")
        #expect(word(.stopping) == "Stopping")
        #expect(word(.wounddown) == "Wound down")
        #expect(word(.finished) == "Stopped")
        #expect(word(.finished, completed: 10, total: 10) == "Finished")
    }
}

// MARK: - Card ages

/// Seconds and minutes ticking in a list of cards is noise, and a live-counting
/// column redraws every row for nothing. Only whole hours are shown.
