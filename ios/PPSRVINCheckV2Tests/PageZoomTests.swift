import Foundation
import Testing
@testable import PPSRVINCheckV2

struct PageZoomTests {
    @Test func everyPromisedStepExists() {
        #expect(PageZoomChoice.allCases == [
            .autoFit,
            .percent(50),
            .percent(75),
            .percent(100),
            .percent(125),
            .percent(150),
            .percent(175),
            .percent(200),
        ])
    }

    @Test func storageRoundTrips() {
        #expect(PageZoomChoice.parse(nil) == .autoFit)
        #expect(PageZoomChoice.parse("auto") == .autoFit)
        #expect(PageZoomChoice.parse("150") == .percent(150))
        #expect(PageZoomChoice.parse("999") == .autoFit)
        #expect(PageZoomChoice.percent(125).storageValue == "125")
        #expect(PageZoomChoice.autoFit.storageValue == "auto")
    }

    @Test func fixedMagnificationMapsPercentToScale() {
        #expect(PageZoomChoice.autoFit.fixedMagnification == nil)
        #expect(PageZoomChoice.percent(50).fixedMagnification == 0.5)
        #expect(PageZoomChoice.percent(200).fixedMagnification == 2)
        #expect(PageZoomChoice.percent(100).fixedMagnification == 1)
    }

    @Test func autoFitShrinksAPageThatOverflowsTheViewport() {
        let scale = PageZoomChoice.autoFitMagnification(
            contentWidth: 800,
            contentHeight: 1600,
            viewportWidth: 400,
            viewportHeight: 800
        )
        #expect(scale == 0.5)
    }

    @Test func autoFitIsClampedToThePromisedRange() {
        let tooSmall = PageZoomChoice.autoFitMagnification(
            contentWidth: 4000,
            contentHeight: 8000,
            viewportWidth: 400,
            viewportHeight: 800
        )
        #expect(tooSmall == 0.5)

        let tooLarge = PageZoomChoice.autoFitMagnification(
            contentWidth: 100,
            contentHeight: 100,
            viewportWidth: 400,
            viewportHeight: 800
        )
        #expect(tooLarge == 2)
    }

    @Test func autoFitLabelsIncludeTheResolvedPercent() {
        #expect(PageZoomChoice.displayLabel(for: 0.75, isAutoFit: true) == "Auto-fit · 75%")
        #expect(PageZoomChoice.displayLabel(for: 1.5, isAutoFit: false) == "150%")
    }
}
