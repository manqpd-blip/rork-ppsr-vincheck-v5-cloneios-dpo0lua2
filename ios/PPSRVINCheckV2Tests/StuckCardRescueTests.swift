//
//  The rescue for a card that stops responding on the last step, and the two
//  display rules that go with this round: numbers in fours, and layered notch
//  effects.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

/// A reading of a page that is doing nothing at all.
private func quiet(
    text: Int = 400,
    digest: Int = 99,
    loading: Bool = false,
    outcome: Bool = false,
    error: Bool = false
) -> PageActivity {
    PageActivity(
        url: "https://ppsr.example/search",
        textLength: text,
        textDigest: digest,
        isLoading: loading,
        statesOutcome: outcome,
        showsFieldError: error
    )
}

/// The decision behind the stuck-card rescue.
///
/// Worth testing directly rather than through the engine because the whole value
/// of the feature is in *when* it acts: pressing again too eagerly spends a search,
/// and giving up too eagerly loses a card's place in the queue. Neither mistake is
/// visible in a screenshot.
struct StallWatchTests {
    private let policy = StallPolicy.default

    private func watch(allowsSendToBack: Bool = true, policy: StallPolicy? = nil) -> StallWatch {
        StallWatch(policy: policy ?? self.policy, allowsSendToBack: allowsSendToBack)
    }

    /// The first reading is never a stall: there is nothing to compare it against.
    @Test func theFirstReadingCountsAsMovement() {
        var watch = watch()
        #expect(watch.observe(quiet(), at: 0) == .moving)
    }

    /// Before the mark, a page that keeps changing is simply moving.
    @Test func aChangingPageReadsAsMovingUntilTheMark() {
        var watch = watch()
        for step in 0..<10 {
            let verdict = watch.observe(quiet(text: 400 + step, digest: step), at: Double(step))
            #expect(verdict == .moving, "step \(step) treated a changing page as stalled")
        }
        #expect(!watch.didPressAgain)
    }

    /// At the mark it is pressed again even if the page is still redrawing itself.
    ///
    /// The deliberate override. A page cannot be asked whether it is rendering a
    /// result or rewriting a spinner — both look like text changing — so ten seconds
    /// without an *answer* is the line, not ten seconds without movement. The only
    /// thing that buys immunity is having actually said something.
    @Test func aChangingPageIsStillPressedAgainAtTheMark() {
        var watch = watch()
        for step in 0..<10 {
            _ = watch.observe(quiet(text: 400 + step, digest: step), at: Double(step))
        }
        #expect(watch.observe(quiet(text: 500, digest: 77), at: 10) == .pressAgain)
    }

    /// Giving up is the strict half: a page still changing keeps its place.
    ///
    /// This is where movement genuinely protects a card, because losing its place
    /// in the queue costs more than a second keystroke does.
    @Test func aChangingPageIsNeverSentToTheBack() {
        var watch = watch()
        _ = watch.observe(quiet(), at: 0)
        #expect(watch.observe(quiet(), at: 10) == .pressAgain)
        for step in 11..<60 {
            let verdict = watch.observe(quiet(text: 400 + step, digest: step), at: Double(step))
            #expect(verdict != .sendToBack, "gave up at \(step)s on a page that was still changing")
        }
    }

    /// Ten quiet seconds and the submit is pressed once more.
    @Test func silenceEarnsOneSecondPress() {
        var watch = watch()
        _ = watch.observe(quiet(), at: 0)
        #expect(watch.observe(quiet(), at: 5) == .waiting(idle: 5))
        #expect(watch.observe(quiet(), at: 9.5) == .waiting(idle: 9.5))
        #expect(watch.observe(quiet(), at: 10) == .pressAgain)
        #expect(watch.didPressAgain)
    }

    /// A request still in flight at the mark holds the press back.
    ///
    /// The fix. WebKit having something open means an answer may be a second
    /// away, and pressing over the top of it abandons a search the user has
    /// already paid for and starts a second one.
    @Test func aRequestStillInFlightAtTheMarkDelaysThePress() {
        var watch = watch()
        _ = watch.observe(quiet(loading: true), at: 0)
        for step in stride(from: 1.0, through: 9.0, by: 1.0) {
            _ = watch.observe(quiet(loading: true), at: step)
        }
        #expect(watch.observe(quiet(loading: true), at: 10) != .pressAgain)
        #expect(!watch.didPressAgain)
    }

    /// The moment the request settles, the overdue press happens.
    @Test func thePressLandsAsSoonAsTheRequestSettles() {
        var watch = watch()
        _ = watch.observe(quiet(loading: true), at: 0)
        #expect(watch.observe(quiet(loading: true), at: 10) != .pressAgain)
        #expect(watch.observe(quiet(), at: 11) == .pressAgain)
    }

    /// The patience is bounded, because the original case still has to be caught.
    ///
    /// A page holding a connection open behind a spinner that never resolves
    /// looks busy forever, and waiting for it to look idle is how a card used to
    /// burn its entire budget. After a further `requeueAfter` the press happens
    /// whatever WebKit claims.
    @Test func aConnectionHeldOpenForeverIsStillPressedEventually() {
        var watch = watch()
        _ = watch.observe(quiet(loading: true), at: 0)
        for step in stride(from: 1.0, through: 15.0, by: 1.0) {
            #expect(watch.observe(quiet(loading: true), at: step) != .pressAgain, "pressed early at \(step)s")
        }
        // resubmitAfter 10 + requeueAfter 6.
        #expect(watch.observe(quiet(loading: true), at: 16) == .pressAgain)
    }

    /// A page that has answered is read, not pressed. Twice over.
    @Test func aPageThatHasAnsweredIsNeverPressedAgain() {
        var settled = watch()
        _ = settled.observe(quiet(), at: 0)
        #expect(settled.observe(quiet(outcome: true), at: 30) == .answered)
        #expect(!settled.didPressAgain)

        var complained = watch()
        _ = complained.observe(quiet(), at: 0)
        #expect(complained.observe(quiet(error: true), at: 30) == .answered)
        #expect(!complained.didPressAgain)
    }

    /// Six more seconds of genuine silence and the card goes to the back.
    @Test func continuedSilenceAfterTheSecondPressGivesUp() {
        var watch = watch()
        _ = watch.observe(quiet(), at: 0)
        #expect(watch.observe(quiet(), at: 10) == .pressAgain)
        #expect(watch.observe(quiet(), at: 13) == .waiting(idle: 3))
        #expect(watch.observe(quiet(), at: 16) == .sendToBack)
    }

    /// The second stage is stricter: traffic to the server buys more time.
    ///
    /// Deliberately different from the first stage. Pressing again costs a
    /// keystroke; giving up costs the card its place in the queue, so it only
    /// happens when the page is genuinely inert.
    @Test func trafficAfterTheSecondPressPreventsGivingUp() {
        var watch = watch()
        _ = watch.observe(quiet(), at: 0)
        #expect(watch.observe(quiet(), at: 10) == .pressAgain)
        // Still loading at each poll, so the quiet clock keeps being reset.
        for step in stride(from: 11.0, through: 30.0, by: 1.0) {
            let verdict = watch.observe(quiet(loading: true), at: step)
            #expect(verdict != .sendToBack, "gave up at \(step)s while the page was still loading")
        }
    }

    /// An answer landing after the second press is still an answer.
    @Test func anAnswerAfterTheSecondPressIsKept() {
        var watch = watch()
        _ = watch.observe(quiet(), at: 0)
        #expect(watch.observe(quiet(), at: 10) == .pressAgain)
        #expect(watch.observe(quiet(outcome: true), at: 14) == .answered)
    }

    /// A card already rescued once in this run gets the press but not the queue.
    @Test func aCardRescuedOnceIsNotSentToTheBackTwice() {
        var watch = watch(allowsSendToBack: false)
        _ = watch.observe(quiet(), at: 0)
        #expect(watch.observe(quiet(), at: 10) == .pressAgain)
        for step in stride(from: 11.0, through: 60.0, by: 1.0) {
            #expect(watch.observe(quiet(), at: step) != .sendToBack, "sent to the back at \(step)s")
        }
    }

    /// Switched off means switched off — no press, no requeue, just the timeout.
    @Test func theRescueCanBeTurnedOffEntirely() {
        var watch = watch(policy: StallPolicy(isEnabled: false, resubmitAfter: 10, requeueAfter: 6))
        _ = watch.observe(quiet(), at: 0)
        for step in stride(from: 1.0, through: 60.0, by: 1.0) {
            let verdict = watch.observe(quiet(), at: step)
            #expect(verdict != .pressAgain && verdict != .sendToBack, "acted at \(step)s while off")
        }
        #expect(!watch.didPressAgain)
    }

    /// The user's own waits are honoured, not just the defaults.
    @Test func theWaitsComeFromTheSettings() {
        var watch = watch(policy: StallPolicy(isEnabled: true, resubmitAfter: 6, requeueAfter: 4))
        _ = watch.observe(quiet(), at: 0)
        #expect(watch.observe(quiet(), at: 5) == .waiting(idle: 5))
        #expect(watch.observe(quiet(), at: 6) == .pressAgain)
        #expect(watch.observe(quiet(), at: 10) == .sendToBack)
    }

    /// A page that only moves its address counts as moving.
    @Test func aNavigationCountsAsMovement() {
        var watch = watch()
        _ = watch.observe(quiet(), at: 0)
        let moved = PageActivity(
            url: "https://ppsr.example/result",
            textLength: 400,
            textDigest: 99,
            isLoading: false,
            statesOutcome: false,
            showsFieldError: false
        )
        #expect(watch.observe(moved, at: 4) == .moving)
        // The quiet clock restarted, so the press comes off the submit's own clock.
        #expect(watch.observe(quiet(), at: 10) == .pressAgain)
    }

    /// The settings values offered have to include the documented defaults.
    @Test func theOfferedWaitsIncludeTheDefaults() {
        #expect(StallPolicy.resubmitChoices.contains(StallPolicy.default.resubmitAfter))
        #expect(StallPolicy.requeueChoices.contains(StallPolicy.default.requeueAfter))
        #expect(StallPolicy.default.isEnabled)
        #expect(StallPolicy.default.resubmitAfter == 10)
        #expect(StallPolicy.default.requeueAfter == 6)
    }
}

/// What a stalled attempt is allowed to do to the figures on screen.
struct StalledOutcomeTests {
    /// A stall is not a verdict, and must not be counted as one.
    @Test func aStallIsNeitherConclusiveNorFinal() {
        #expect(!CheckOutcome.stalled.isConclusive)
        #expect(CheckOutcome.stalled.isRetriedInSameRun)
        for outcome in [CheckOutcome.pass, .failInstitution, .resultUnreadable, .timeout, .connectionFailure, .cancelled] {
            #expect(!outcome.isRetriedInSameRun, "\(outcome) should be final for its run")
        }
    }

    /// A stall feels different from a requeue, because it means something different.
    @Test func aStallHasItsOwnPulse() {
        #expect(RunPulse.kind(for: .stalled) == .sentToBack)
        #expect(RunPulse.kind(for: .resultUnreadable) == .requeue)
        #expect(RunPulse.kind(for: .pass) == .pass)
    }

    /// The rescue is on for a fresh install, and it does not raise the timeout.
    @MainActor
    @Test func theDefaultsAreTheOnesTheFeatureWasDesignedAround() {
        #expect(AutomationEngine.defaultTimeout == 60)
        #expect(AutomationEngine.defaultTimeout >= AutomationEngine.minimumViableTimeout)
        #expect(NotchPreferences.default.cardStyling.isPlain)
    }

    /// The pill's note takes over the second line so a pause explains itself.
    @Test func aNoteReplacesTheOrdinarySecondLine() {
        var state = RunActivityAttributes.ContentState(
            completed: 12,
            total: 100,
            passed: 9,
            dead: 3,
            requeued: 0,
            phase: .running,
            settledAt: nil,
            revision: 1
        )
        #expect(state.subheadline == "88 to go")

        state.note = "Pressing submit again"
        #expect(state.subheadline == "Pressing submit again")

        // A note carrying digits would be spoken aloud by VoiceOver.
        let noteHasDigits = state.subheadline.contains { $0.isNumber }
        #expect(!noteHasDigits)

        state.note = nil
        #expect(state.subheadline == "88 to go")
    }
}

/// Grouping in fours on screen, and nowhere else.
struct CardDigitsTests {
    @Test func sixteenDigitsReadInFours() {
        #expect(CardDigits.grouped("4242424242424242") == "4242 4242 4242 4242")
    }

    /// Strict fours, including Amex. This is the deliberate part.
    ///
    /// Amex is printed 4-6-5, and this app used to reproduce that in some places
    /// and fours in others — so the same card read differently on the card page,
    /// in the list and on the notch. One shape everywhere is easier to read back
    /// than a shape that changes.
    @Test func amexIsGroupedInFoursLikeEverythingElse() {
        #expect(CardDigits.grouped("378282246310005") == "3782 8224 6310 005")
    }

    @Test func groupingIsIdempotentAndIgnoresRubbish() {
        #expect(CardDigits.grouped("4242 4242 4242 4242") == "4242 4242 4242 4242")
        #expect(CardDigits.grouped("4242-4242-4242-4242") == "4242 4242 4242 4242")
        #expect(CardDigits.grouped("424") == "424")
        #expect(CardDigits.grouped("") == "")
    }

    /// Nothing that leaves the app may carry a space.
    @Test func theDigitsThatTravelAreNeverSpaced() {
        #expect(CardDigits.plain("4242 4242 4242 4242") == "4242424242424242")
        #expect(CardDigits.lastFour("4242 4242 4242 4242") == "4242")
        #expect(CardDigits.sameNumber("4242 4242 4242 4242", "4242424242424242"))
    }

    /// A card's own export line and the number it types into a form stay clean.
    @Test func aCardShowsGroupedAndExportsPlain() {
        let card = TestCard(number: "4242424242424242", expiryMonth: "09", expiryYear: "29", cvv: "123")
        #expect(card.displayNumber == "4242 4242 4242 4242")
        #expect(card.number == "4242424242424242")
        #expect(card.pipeFormat == "4242424242424242|09|29|123")
        #expect(!card.pipeFormat.contains(" "))
    }

    /// A number pasted back in from the screen has to find its own card.
    @Test func searchingIgnoresTheSpacesItPutThere() {
        #expect(CardDigits.normalisedSearch("4242 4242") == "42424242")
        #expect(CardDigits.normalisedSearch("4242-4242") == "42424242")
        // A bank name keeps its space; only all-digit terms are squeezed.
        #expect(CardDigits.normalisedSearch("St George") == "St George")
        #expect(CardDigits.normalisedSearch("  ANZ ") == "ANZ")
    }

    @Test func aFilterMatchesAGroupedNumberTypedByHand() {
        var facets = CardFilterFacets()
        facets.haystack = "4242424242424242 Visa 424242"
        var filter = CardFilterState()
        filter.search = "4242 4242 4242"
        #expect(filter.matches(facets))
    }

    /// The pill carries digits only and groups them for the eye, in fours.
    @Test func theCopiedCardPillGroupsInFoursToo() {
        let state = CopiedCardActivityAttributes.ContentState(
            number: "378282246310005",
            expiry: "09/29",
            code: "1234",
            brand: "Amex",
            copiedAt: Date(),
            expiresAt: Date().addingTimeInterval(300),
            revision: 0,
            frame: 0
        )
        #expect(state.groupedNumber == "3782 8224 6310 005")
        #expect(state.lastFour == "0005")
    }
}

/// Layering effects on a look, and the size the user sets by hand.
struct NotchCombinationTests {
    private let number = "4242424242424242"
    private let expiry = "09/29"
    private let code = "123"

    private func plan(
        _ fit: NotchCardFit,
        frame: Int = 0,
        styling: NotchCardStyling = .plain
    ) -> NotchSliverPlan {
        NotchCardFitPlanner.plan(
            fit: fit,
            number: number,
            expiry: expiry,
            code: code,
            frame: frame,
            styling: styling
        )
    }

    private func lines(_ plan: NotchSliverPlan) -> [String] {
        var out: [String] = []
        for piece in [plan.leading, plan.trailing] {
            switch piece {
            case .stack(let stack): out += stack.map(\.text)
            case .text(let value): out.append(value)
            case .brickPair(let digits, let codes): out += (digits + codes).map(\.text)
            case .glyph, .countdown, .none: continue
            }
        }
        return out
    }

    /// Plain has to mean plain: no names, no marker, nothing moving.
    @Test func noEffectsAddsNothingToALook() {
        for fit in NotchCardFit.allCases where !fit.forcesLabels {
            let drawn = lines(plan(fit))
            #expect(!drawn.contains("EXP"), "\(fit) named a field with no effects on")
            #expect(!drawn.contains("CVV"), "\(fit) named a field with no effects on")
        }
        for fit in NotchCardFit.allCases where !fit.marksItsOwnCycle {
            let drawn = lines(plan(fit))
            #expect(
                !drawn.contains { $0.contains("\u{25CB}") },
                "\(fit) drew a progress marker with no effects on"
            )
        }
        // And nothing gains a cadence it did not already have.
        for fit in NotchCardFit.allCases {
            #expect(NotchCardFitPlanner.frameInterval(fit: fit, styling: .plain) == fit.frameInterval)
        }
    }

    /// Labels name the two fields nobody can guess, on every look that offers it.
    @Test func labelsNameTheFieldsOnEveryLookThatOffersThem() {
        var styling = NotchCardStyling.plain
        styling.labels = true
        let offering = NotchCardFit.allCases.filter(\.supportsLabels)
        #expect(!offering.isEmpty)

        for fit in offering {
            let drawn = lines(plan(fit, styling: styling))
            #expect(drawn.contains("EXP"), "\(fit) offers labels but did not name the expiry")
            #expect(drawn.contains("CVV"), "\(fit) offers labels but did not name the code")
        }
    }

    /// A look that cannot honour labels says why, rather than offering a dead switch.
    @Test func aLookThatCannotBeLabelledExplainsItself() {
        for fit in NotchCardFit.allCases where !fit.supportsLabels {
            #expect(fit.labelsUnavailableReason.count > 20, "\(fit) has no reason worth reading")
            var styling = NotchCardStyling.plain
            styling.labels = true
            #expect(
                styling.applied(to: fit).labels == fit.forcesLabels,
                "\(fit) accepted labels it cannot draw"
            )
        }
    }

    /// Brick is labelled whether or not the effect is on — it is what Brick is.
    @Test func brickKeepsItsNamesWithNoEffectsSwitchedOn() {
        let drawn = lines(plan(.brick))
        #expect(drawn.contains("EXP"))
        #expect(drawn.contains("CVV"))
    }

    /// A look that already shows everything cannot be made to cycle.
    @Test func motionIsRefusedWhereItHasNothingToShow() {
        var styling = NotchCardStyling.plain
        styling.motion = true
        for fit in NotchCardFit.allCases where !fit.supportsMotion {
            #expect(
                NotchCardFitPlanner.frameInterval(fit: fit, styling: styling) == fit.frameInterval,
                "\(fit) grew a cadence it cannot use"
            )
        }
    }

    /// Motion on a look that omits something cycles to the part it omits.
    @Test func motionCyclesToWhatTheLookLeavesOut() {
        var styling = NotchCardStyling.plain
        styling.motion = true

        // Grouped shows the number and nothing else, so the second page is the
        // expiry and the code.
        let pages = NotchCardFitPlanner.motionPages(fit: .grouped, styling: styling)
        #expect(pages == [.own, .codes])

        let second = plan(.grouped, frame: 1, styling: styling)
        #expect(lines(second).contains(expiry))
        #expect(lines(second).contains(code))

        // And it moves, which means something has to drive it.
        #expect(NotchCardFitPlanner.frameInterval(fit: .grouped, styling: styling) > 0)
    }

    /// Motion has to reach every part of the card it claims to cycle through.
    @Test func aCyclingLookEventuallyShowsTheWholeCard() {
        var styling = NotchCardStyling.plain
        styling.motion = true
        let pages = NotchCardFitPlanner.motionPages(fit: .lastFour, styling: styling)
        #expect(pages.count == 3)

        var seen = ""
        for frame in 0..<pages.count {
            seen += lines(plan(.lastFour, frame: frame, styling: styling)).joined()
        }
        let digits = seen.filter(\.isNumber)
        for group in NotchCardFitPlanner.quarters(number: number) {
            #expect(digits.contains(group), "cycling never showed \(group)")
        }
        #expect(digits.contains(code))
    }

    /// Markers only appear where something is actually cycling.
    @Test func markersNeedSomethingToMark() {
        var styling = NotchCardStyling.plain
        styling.markers = true
        // Nothing cycling: the marker is refused rather than drawn as decoration.
        #expect(!styling.applied(to: .grouped).markers)
        #expect(plan(.grouped, styling: styling) == plan(.grouped))

        styling.motion = true
        #expect(styling.applied(to: .grouped).markers)
    }

    /// A marker must not push the content it is describing off the sliver.
    @Test func addingAMarkerReSizesTheStackRatherThanOverflowingIt() {
        var styling = NotchCardStyling.plain
        styling.motion = true
        styling.markers = true
        for frame in 0..<6 {
            let marked = plan(.grouped, frame: frame, styling: styling)
            #expect(!NotchCardFitPlanner.overflows(marked), "frame \(frame) overflowed with a marker")
        }
    }

    /// The two looks that draw their own marker are left alone.
    @Test func aLookThatAlreadyMarksItselfIsNotMarkedTwice() {
        var styling = NotchCardStyling.plain
        styling.markers = true
        styling.motion = true
        for fit in [NotchCardFit.focus, .quads] {
            #expect(!styling.applied(to: fit).markers, "\(fit) was marked twice")
        }
    }

    /// The looks that open themselves report auto-open however it was left.
    @Test func theSelfOpeningLooksAlwaysReportAutoOpen() {
        #expect(NotchCardStyling.plain.applied(to: .settle).autoOpen)
        #expect(NotchCardStyling.plain.applied(to: .expand).autoOpen)
        #expect(!NotchCardStyling.plain.applied(to: .grouped).autoOpen)

        var styling = NotchCardStyling.plain
        styling.autoOpen = true
        #expect(styling.applied(to: .grouped).autoOpen)
    }

    /// The size control moves the type upwards, and cannot be talked past its limits.
    ///
    /// Rewritten around the rule rather than adjusted for it. This used to check
    /// that dragging the control left made the type smaller, which is exactly what
    /// is no longer allowed to happen: edge-touching is the floor, so the only
    /// direction left is up.
    @Test func theSizeControlActuallyChangesTheTypeSize() {
        var larger = NotchCardStyling.plain
        larger.scale = 1.4
        #expect(plan(.grouped, styling: larger).fontSize > plan(.grouped).fontSize)

        var absurd = NotchCardStyling.plain
        absurd.scale = 99
        let clamped = plan(.microList, styling: absurd)
        #expect(clamped.fontSize <= NotchCardStyling.largestPoint)

        // Anything under edge-touching lands back on edge-touching. Asked for by
        // three separate routes, because a stored payload from the build before
        // this one carries 0.7 and must not be honoured.
        for asked in [0.7, 0.01, -3.0] {
            var tiny = NotchCardStyling.plain
            tiny.scale = asked
            #expect(
                plan(.grouped, styling: tiny).fontSize == plan(.grouped).fontSize,
                "a scale of \(asked) drew smaller than edge-touching"
            )
            #expect(tiny.clampedScale == 1)
        }
    }

    /// Nothing anywhere may set the slivers below the size that touches the edges.
    ///
    /// The floor of the range is the rule; this is the rule holding for every look
    /// rather than for the one the previous test happened to name.
    @Test func edgeTouchingIsTheFloorForEveryLook() {
        #expect(NotchCardStyling.scaleRange.lowerBound == 1)
        #expect(NotchCardStyling.panelScaleRange.lowerBound == 1)

        var under = NotchCardStyling.plain
        under.scale = NotchCardStyling.scaleRange.lowerBound - 0.3

        for fit in NotchCardFit.allCases {
            let asked = plan(fit, styling: under)
            let touching = plan(fit)
            #expect(
                asked.fontSize >= touching.fontSize,
                "\(fit) drew \(asked.fontSize)pt when edge-touching is \(touching.fontSize)pt"
            )
        }
    }

    /// Overflow is detected rather than drawn, and shrinking to fit resolves it.
    @Test func anOversizedCombinationIsCaughtAndCanBeShrunk() {
        var oversized = NotchCardStyling.plain
        oversized.scale = NotchCardStyling.scaleRange.upperBound
        oversized.labels = true

        // Ladder at the largest size with names added is the worst realistic case.
        let overflowing = plan(.ladder, styling: oversized)
        #expect(NotchCardFitPlanner.overflows(overflowing))

        let fitted = NotchCardFitPlanner.largestFittingScale(
            fit: .ladder,
            number: number,
            expiry: expiry,
            code: code,
            frame: 0,
            styling: oversized
        )
        #expect(fitted <= oversized.scale)

        var shrunk = oversized
        shrunk.scale = fitted
        #expect(!NotchCardFitPlanner.overflows(plan(.ladder, styling: shrunk)))
    }

    /// Every combination the picker can produce at 100% has to fit.
    ///
    /// The size control is allowed to overrule the arithmetic — that is the point
    /// of it — but nothing switched on at the default size may clip.
    @Test func everyEffectCombinationFitsAtTheDefaultSize() {
        let flags = [false, true]
        for fit in NotchCardFit.allCases {
            for labels in flags {
                for motion in flags {
                    for markers in flags {
                        let styling = NotchCardStyling(
                            labels: labels,
                            motion: motion,
                            markers: markers,
                            autoOpen: false,
                            scale: 1,
                            panelScale: 1
                        )
                        for frame in 0..<6 {
                            let candidate = plan(fit, frame: frame, styling: styling)
                            #expect(
                                !NotchCardFitPlanner.overflows(candidate),
                                "\(fit) with labels:\(labels) motion:\(motion) markers:\(markers) clips at frame \(frame)"
                            )
                        }
                    }
                }
            }
        }
    }

    /// A combination saved against one look must not misdraw another.
    @Test func unsupportedEffectsAreResolvedAwayBeforeDrawing() {
        let everything = NotchCardStyling(
            labels: true,
            motion: true,
            markers: true,
            autoOpen: true,
            scale: 1,
            panelScale: 1
        )
        for fit in NotchCardFit.allCases {
            let applied = everything.applied(fit: fit)
            if !fit.supportsMotion { #expect(!applied.motion, "\(fit) accepted motion") }
            if !fit.supportsLabels && !fit.forcesLabels { #expect(!applied.labels, "\(fit) accepted labels") }
            if fit.marksItsOwnCycle { #expect(!applied.markers, "\(fit) accepted a second marker") }
        }
    }

    /// The count shown beside the row has to be the effects actually in force.
    @Test func theActiveCountOnlyCountsWhatIsHonoured() {
        let everything = NotchCardStyling(
            labels: true,
            motion: true,
            markers: true,
            autoOpen: true,
            scale: 1,
            panelScale: 1
        )
        #expect(everything.activeCount == 4)
        // The micro looks already show the whole card and have no line to spare for
        // a name, so no labels, no motion and therefore no markers either. Only
        // auto-open survives.
        #expect(everything.applied(to: .microList).activeCount == 1)
        #expect(everything.applied(to: .microDossier).activeCount == 1)
    }
}

private extension NotchCardStyling {
    /// Reads better in a loop than `applied(to:)` does.
    func applied(fit: NotchCardFit) -> NotchCardStyling {
        applied(to: fit)
    }
}
