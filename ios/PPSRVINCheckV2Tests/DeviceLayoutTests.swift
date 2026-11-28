import Foundation
import Testing
@testable import PPSRVINCheckV2

/// Covers the pieces the iPad layout added that have behaviour rather than looks:
/// the keyboard stepping rule shared by the card lists and the photo contact
/// sheet, and the list-order preference that feeds it.
struct DeviceLayoutTests {

    // MARK: - Stepping

    private let order = ["a", "b", "c", "d"]

    @Test func stepMovesForwardsAndBackwards() {
        #expect(ListStep.next(from: "a", in: order, delta: 1) == "b")
        #expect(ListStep.next(from: "c", in: order, delta: 1) == "d")
        #expect(ListStep.next(from: "c", in: order, delta: -1) == "b")
    }

    /// The first press with nothing open must land somewhere rather than doing
    /// nothing, which would read as a dead shortcut.
    @Test func stepWithNothingSelectedStartsAtTheTop() {
        #expect(ListStep.next(from: nil, in: order, delta: 1) == "a")
        #expect(ListStep.next(from: nil, in: order, delta: -1) == "a")
    }

    /// Clamped, never wrapped: silently jumping from the last item back to the
    /// first is how a reviewer loses track of what they have already seen.
    @Test func stepStopsAtBothEnds() {
        #expect(ListStep.next(from: "d", in: order, delta: 1) == nil)
        #expect(ListStep.next(from: "a", in: order, delta: -1) == nil)
    }

    @Test func stepOnAnEmptyListGoesNowhere() {
        #expect(ListStep.next(from: nil, in: [], delta: 1) == nil)
        #expect(ListStep.next(from: "a", in: [], delta: 1) == nil)
    }

    /// A card that has just been deleted or filtered out is no longer in the
    /// order. Stepping from it must recover rather than strand the pane.
    @Test func stepFromAnIdThatIsNoLongerVisibleRecovers() {
        #expect(ListStep.next(from: "gone", in: order, delta: 1) == "a")
    }

    @Test func stepOnASingleItemListGoesNowhere() {
        #expect(ListStep.next(from: "only", in: ["only"], delta: 1) == nil)
        #expect(ListStep.next(from: "only", in: ["only"], delta: -1) == nil)
    }

    // MARK: - Visible order preference

    /// Two lists exist in the hierarchy at once while a tab change animates. The
    /// reduce keeps the populated one, so the shortcut never goes dead mid-swap.
    @Test func orderPreferenceKeepsThePopulatedList() {
        var value = VisibleCardOrderKey.defaultValue
        VisibleCardOrderKey.reduce(value: &value) { ["a", "b"] }
        #expect(value == ["a", "b"])

        VisibleCardOrderKey.reduce(value: &value) { [] }
        #expect(value == ["a", "b"])

        VisibleCardOrderKey.reduce(value: &value) { ["c"] }
        #expect(value == ["c"])
    }

    @Test func orderPreferenceStartsEmpty() {
        #expect(VisibleCardOrderKey.defaultValue.isEmpty)
    }

    // MARK: - Window sizing

    /// The fallback exists for a one-press action running with no window at all.
    /// It must be a plausible phone, never zero — a WebView built at zero size
    /// lays a page out at zero width and every field rect comes back nonsense.
    @Test func fallbackWindowSizeIsAPlausiblePhone() {
        let fallback = DeviceLayout.fallbackWindowSize
        #expect(fallback.width > 300)
        #expect(fallback.height > fallback.width)
    }

    /// Whatever the environment, the size handed to a WebView is usable.
    @Test func windowSizeIsNeverDegenerate() async {
        let size = await MainActor.run { DeviceLayout.windowSize }
        #expect(size.width > 1)
        #expect(size.height > 1)
    }
}
