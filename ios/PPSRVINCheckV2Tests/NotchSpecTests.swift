//  The size contract for the notch, and the copied-card pill built against it.
//
//  The point of these: a budget written in a document is checked once, by the
//  person who wrote it, on the day it was written. A budget with tests around it
//  is checked on every build, and the things that break it say so by name.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

// MARK: - The spec itself

struct NotchSpecTests {
    /// No slot may claim more room than the surface it is drawn on.
    @Test func everySlotStaysUnderItsSurfaceCeiling() {
        for slot in NotchSlot.allCases {
            let budget = NotchSpec.budget(for: slot)
            #expect(budget.characters > 0, "\(slot) has no character budget")
            #expect(budget.lines > 0, "\(slot) has no line budget")
            #expect(budget.smallestFont >= 7, "\(slot) sets type too small to read")
            #expect(budget.minimumScale > 0 && budget.minimumScale <= 1, "\(slot) has an impossible scale floor")
            #expect(budget.height <= NotchMetrics.lockScreenCeiling, "\(slot) is taller than anything the system draws")
        }
    }

    /// The whole expanded island, top row plus bottom strip, under the ceiling.
    ///
    /// This is the one that actually bites: the top regions and the bottom strip
    /// are budgeted separately but stack into a single 150pt box, so it is
    /// possible for both to look reasonable alone and clip together.
    @Test func expandedRegionsStackUnderTheWorkingCeiling() {
        let top = max(
            NotchSpec.budget(for: .expandedLeading).height,
            NotchSpec.budget(for: .expandedTrailing).height
        )
        let bottom = NotchSpec.budget(for: .expandedBottom).height
        #expect(top + bottom <= NotchMetrics.expandedCeiling)
    }

    /// Ten points of headroom under the smaller of the two published figures.
    @Test func workingCeilingLeavesHeadroom() {
        #expect(NotchMetrics.expandedCeiling < NotchMetrics.expandedSystemCeiling)
    }

    /// The slivers are the ones people overestimate. Pin them down.
    @Test func tightSlotsAreGenuinelyTight() {
        #expect(NotchSpec.budget(for: .compactLeading).characters <= 7)
        #expect(NotchSpec.budget(for: .compactTrailing).characters <= 7)
        #expect(NotchSpec.budget(for: .minimal).characters <= 2)

        for slot in NotchSlot.allCases where slot.isTight {
            #expect(NotchSpec.budget(for: slot).lines == 1, "\(slot) must never wrap")
        }
    }

    /// The two slivers have to fit either side of the cutout.
    @Test func sliverWidthsFitAroundTheCutout() {
        let both = NotchMetrics.compactSliverWidth * 2
        #expect(both + NotchMetrics.cutoutWidth <= NotchMetrics.collapsedWidth)
    }

    @Test func clampCutsToTheBudgetAndMarksIt() {
        let long = String(repeating: "9", count: 40)
        let clamped = NotchSpec.clamp(long, to: .minimal)
        #expect(clamped.count <= NotchSpec.budget(for: .minimal).totalCharacters)
        #expect(clamped.hasSuffix("\u{2026}"))
    }

    @Test func clampLeavesShortTextAlone() {
        #expect(NotchSpec.clamp("07", to: .minimal) == "07")
        #expect(NotchSpec.fits("07", in: .minimal))
        #expect(!NotchSpec.fits("4242 4242 4242 4242", in: .compactTrailing))
    }

    // MARK: - Existing pills, checked against the spec

    /// What the run and standby pills actually put in a sliver.
    ///
    /// A batch of 150 pads to three characters, not two — the padding is a
    /// minimum, so this has to hold for figures well past the everyday ones.
    @Test func paddedCountsFitTheSlivers() {
        for count in [0, 1, 9, 40, 150, 9999] {
            let padded = TerminalDigits.pad(count)
            #expect(NotchSpec.fits(padded, in: .compactTrailing), "\(padded) overflows a sliver")
        }
    }

    /// The last four digits fit a sliver comfortably, which is why two of the
    /// eight fits fall back to them.
    @Test func lastFourFitsTheSlivers() {
        let state = CopiedCardStub.visa
        #expect(NotchSpec.fits(state.lastFour, in: .compactTrailing))
        #expect(state.lastFour.count == 4)
    }

    /// A whole card line only ever goes in the bottom strip, which is the one
    /// region that spans the island.
    @Test func aGroupedCardNeedsTheBottomStrip() {
        let grouped = CopiedCardStub.visa.groupedNumber
        #expect(NotchSpec.fits(grouped, in: .expandedBottom))
        #expect(!NotchSpec.fits(grouped, in: .compactLeading))
    }
}

// MARK: - Reading a copied line

struct CopiedCardLineTests {
    @Test func readsThePipeFormatTheAppWrites() throws {
        let parts = try #require(CopiedCardLine.parts(in: "4242424242424242|09|29|123"))
        #expect(parts.number == "4242424242424242")
        #expect(parts.expiry == "09/29")
        #expect(parts.code == "123")
        #expect(parts.brand == "VISA")
    }

    @Test func readsACombinedExpiry() throws {
        let parts = try #require(CopiedCardLine.parts(in: "4242424242424242|0929|123"))
        #expect(parts.expiry == "09/29")
    }

    @Test func padsASingleDigitMonth() throws {
        let parts = try #require(CopiedCardLine.parts(in: "4242424242424242|9|29|123"))
        #expect(parts.expiry == "09/29")
    }

    /// The distinction the whole feature rests on: one card raises the pill, a
    /// bulk export takes it down. Nothing else has to know where the text came
    /// from, because a bulk export cannot be mistaken for a single line.
    @Test func refusesABulkExport() {
        let bulk = """
        4242424242424242|09|29|123
        4111111111111111|01|30|456
        """
        #expect(CopiedCardLine.parts(in: bulk) == nil)
    }

    @Test func refusesThingsThatAreNotCards() {
        #expect(CopiedCardLine.parts(in: "") == nil)
        #expect(CopiedCardLine.parts(in: "   ") == nil)
        #expect(CopiedCardLine.parts(in: "12:04:11 [INFO] Copied 7 working cards") == nil)
        // A single cell copied on its own is not a card either.
        #expect(CopiedCardLine.parts(in: "123") == nil)
        #expect(CopiedCardLine.parts(in: "4242424242424242") == nil)
        // Too short to be a card number.
        #expect(CopiedCardLine.parts(in: "424242|09|29|123") == nil)
        // A month that does not exist.
        #expect(CopiedCardLine.parts(in: "4242424242424242|13|29|123") == nil)
        // A security code of the wrong length.
        #expect(CopiedCardLine.parts(in: "4242424242424242|09|29|12") == nil)
    }

    @Test func acceptsAmexWithItsFourDigitCode() throws {
        let parts = try #require(CopiedCardLine.parts(in: "378282246310005|09|29|1234"))
        #expect(parts.brand == "AMEX")
        #expect(parts.code == "1234")
    }
}

// MARK: - What each surface shows

struct CopiedCardContentTests {
    /// The rule the pill is now built around: no surface hides anything.
    ///
    /// Written as a test rather than left to a comment because the behaviour it
    /// guards is the *removal* of code. A masking helper quietly reintroduced
    /// somewhere would otherwise pass every other test in this file.
    @Test func everySlotIncludingTheLockScreenShowsTheWholeCard() {
        let state = CopiedCardStub.visa
        for slot in NotchSlot.allCases {
            let shown = state.number(for: slot)
            #expect(shown == state.groupedNumber, "\(slot) did not show the whole number")
            #expect(shown.filter(\.isNumber) == state.number, "\(slot) dropped digits")
            #expect(!shown.contains("\u{2022}"), "\(slot) still carries a mask character")
            #expect(state.code(for: slot) == state.code, "\(slot) hid the security code")
        }
    }

    @Test func theLockScreenShowsTheSecurityCodeInFull() {
        let state = CopiedCardStub.visa
        #expect(state.code(for: .lockScreen) == "123")
    }

    @Test func groupsSixteenDigitsInFours() {
        #expect(CopiedCardStub.visa.groupedNumber == "4242 4242 4242 4242")
    }

    /// Amex is printed 4-6-5 and has to be grouped the way it is printed, not
    /// forced into fours it never had.
    @Test func groupsAmexTheWayItIsPrinted() {
        #expect(CopiedCardStub.amex.groupedNumber == "3782 822463 10005")
    }

    @Test func groupingKeepsEveryDigit() {
        for state in [CopiedCardStub.visa, CopiedCardStub.amex] {
            let regrouped = state.groupedNumber.filter(\.isNumber)
            #expect(regrouped == state.number)
        }
    }

    /// VoiceOver says the card too. The last surface that showed something to
    /// the eye and withheld it from the ear.
    @Test func theSpokenLabelSaysTheWholeCard() {
        for state in [CopiedCardStub.visa, CopiedCardStub.amex] {
            let spoken = NotchSpeech.copiedCard(state)
            #expect(spoken.contains(state.brand.capitalized))
            #expect(spoken.filter(\.isNumber).contains(state.number), "spoken label dropped digits: \(spoken)")
            #expect(spoken.contains(state.code), "spoken label withheld the security code")
            #expect(!spoken.contains("\u{2022}"))
        }
    }

    /// Grouped, not run together: a synthesiser handed sixteen unbroken digits
    /// announces a quadrillion, which nobody can type along with.
    @Test func spokenDigitsArePausedIntoGroups() {
        #expect(NotchSpeech.spokenDigits("4242 4242 4242 4242") == "4242, 4242, 4242, 4242")
        #expect(NotchSpeech.spokenDigits("09/27") == "09, 27")
        #expect(NotchSpeech.spokenDigits("123") == "123")
        #expect(NotchSpeech.spokenDigits("no digits here").isEmpty)
    }

    @Test func headlineNamesTheBrand() {
        #expect(CopiedCardStub.visa.headline == "Visa copied")
    }
}

// MARK: - The five minutes

struct CopiedCardActivityTests {
    @Test func expiresFiveMinutesAfterTheCopy() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let state = try #require(CopiedCardActivity.content(for: "4242424242424242|09|29|123", now: now))
        #expect(state.copiedAt == now)
        #expect(state.expiresAt.timeIntervalSince(now) == CopiedCardActivity.lifetime)
        #expect(CopiedCardActivity.lifetime == 300)
    }

    @Test func refusesToBuildStateForAnythingButOneCard() {
        #expect(CopiedCardActivity.content(for: "not a card") == nil)
        #expect(CopiedCardActivity.content(for: "4242424242424242|09|29|123\n4111111111111111|01|30|456") == nil)
    }

    /// The state carries a change marker, or the system would refuse to redraw a
    /// pill whose figures happen to match the one already up.
    @Test func stateCarriesARedrawToken() throws {
        let state = try #require(CopiedCardActivity.content(for: "4242424242424242|09|29|123"))
        #expect(state.revision != nil)
    }
}

// MARK: - Stubs

/// Public test cards. `4242…` is Stripe's, `3782…` is the standard Amex test
/// number — both belong to nobody and work nowhere.
private enum CopiedCardStub {
    static let visa = CopiedCardActivityAttributes.ContentState(
        number: "4242424242424242",
        expiry: "09/29",
        code: "123",
        brand: "VISA",
        copiedAt: Date(timeIntervalSince1970: 1_700_000_000),
        expiresAt: Date(timeIntervalSince1970: 1_700_000_300)
    )

    static let amex = CopiedCardActivityAttributes.ContentState(
        number: "378282246310005",
        expiry: "09/29",
        code: "1234",
        brand: "AMEX",
        copiedAt: Date(timeIntervalSince1970: 1_700_000_000),
        expiresAt: Date(timeIntervalSince1970: 1_700_000_300)
    )
}

// MARK: - The eight ways a card is fitted to the slivers

/// The arithmetic behind the fits, checked on every build.
///
/// The whole feature rests on one sum — a sliver is about 46 usable points and a
/// monospaced digit advances at roughly 0.6 of its type size — and an option that
/// gets it wrong is not a slightly-too-big option, it is one the system silently
/// clips. Eyeballing eight of them once is not a check.
struct NotchCardFitTests {
    private let number = "4242424242424242"
    private let amex = "378282246310005"
    private let expiry = "09/29"
    private let code = "123"

    private func plan(_ fit: NotchCardFit, frame: Int = 0, number: String? = nil, code: String? = nil) -> NotchSliverPlan {
        NotchCardFitPlanner.plan(
            fit: fit,
            number: number ?? self.number,
            expiry: expiry,
            code: code ?? self.code,
            frame: frame,
            book: Self.book
        )
    }

    /// Six cards, so the two micro looks are measured with a full book behind them.
    ///
    /// An empty book makes them fall back to one card, which is the easy case — and
    /// the hard case is the one that has to fit.
    private static let book: [NotchCardNote] = [
        NotchCardNote(
            number: "4242424242424242",
            expiry: "09/29",
            code: "123",
            brand: "Visa",
            name: "SARAH MCALLISTER",
            bank: "ING BANK (AUSTRALIA), LTD.",
            addressLine: "1247 Beaumont Crescent",
            locality: "Brunswick VIC  3056",
            country: "Australia"
        ),
        NotchCardNote(number: "5412751234567890", expiry: "04/28", code: "455", brand: "Mastercard"),
        NotchCardNote(number: "4111111111111111", expiry: "11/27", code: "091", brand: "Visa"),
        NotchCardNote(number: "6011000990139424", expiry: "02/30", code: "318", brand: "Discover"),
        NotchCardNote(number: "5555555555554444", expiry: "07/26", code: "720", brand: "Mastercard"),
        NotchCardNote(number: "3566002020360505", expiry: "12/29", code: "884", brand: "JCB"),
    ]

    /// Text in a sliver has to fit the sliver. Every fit, both sides, both cards.
    @Test func everyFitFitsTheSliverItIsDrawnIn() {
        for fit in NotchCardFit.allCases {
            for frame in 0..<8 {
                for card in [(number, code), (amex, "1234")] {
                    let plan = plan(fit, frame: frame, number: card.0, code: card.1)
                    for piece in [plan.leading, plan.trailing] {
                        switch piece {
                        case .text(let value):
                            let width = CGFloat(value.count) * plan.fontSize * NotchCardFitPlanner.digitAdvance
                            #expect(
                                width <= NotchCardFitPlanner.usableSliver + 0.5,
                                "\(fit) frame \(frame) needs \(width)pt for \"\(value)\""
                            )
                        case .stack(let lines):
                            for line in lines {
                                let width = CGFloat(line.text.count) * line.size * NotchCardFitPlanner.digitAdvance
                                #expect(
                                    width <= NotchCardFitPlanner.usableSliver + 0.5,
                                    "\(fit) needs \(width)pt across for \"\(line.text)\""
                                )
                            }
                            let height = lines.reduce(CGFloat.zero) {
                                $0 + $1.size * NotchCardFitPlanner.lineAdvance
                            }
                            #expect(
                                height <= NotchCardFitPlanner.usableSliverHeight + 0.5,
                                "\(fit) needs \(height)pt down, and the island is \(NotchMetrics.compactHeight)pt"
                            )
                        case .brickPair(let digits, let codes):
                            // Two columns side by side, so the widths add rather
                            // than each being measured against the whole sliver.
                            let advance = NotchCardFitPlanner.digitAdvance
                            let digitWidth = digits
                                .map { CGFloat($0.text.count) * $0.size * advance }
                                .max() ?? 0
                            let codeWidth = codes
                                .map { CGFloat($0.text.count) * $0.size * advance }
                                .max() ?? 0
                            let gap = codes.isEmpty ? 0 : NotchCardFitPlanner.brickColumnGap
                            #expect(
                                digitWidth + gap + codeWidth <= NotchCardFitPlanner.usableSliver + 0.5,
                                "\(fit) needs \(digitWidth + gap + codeWidth)pt across for its block and codes"
                            )

                            let digitHeight = digits.reduce(CGFloat.zero) {
                                $0 + $1.size * NotchCardFitPlanner.lineAdvance
                            }
                            let codeHeight = codes.reduce(CGFloat.zero) {
                                $0 + $1.size * NotchCardFitPlanner.lineAdvance
                                    * NotchCardFitPlanner.brickCodeRowSpan
                            }
                            #expect(
                                max(digitHeight, codeHeight) <= NotchCardFitPlanner.usableSliverHeight + 0.5,
                                "\(fit) needs \(max(digitHeight, codeHeight))pt down for its columns"
                            )
                        case .glyph, .countdown, .none:
                            continue
                        }
                    }
                }
            }
        }
    }

    /// Nothing may be set so small it is decoration rather than information.
    ///
    /// Measured against each look's own floor rather than one number for all of
    /// them. This used to demand five and a half points of everything, which the
    /// four book-reading looks go below on purpose: they exist to put six cards, or
    /// a whole billing address, into a strip that holds neither at five points, and
    /// `smallestPoint` is where that exception is written down.
    @Test func noFitGoesBelowItsOwnFloor() {
        for fit in NotchCardFit.allCases {
            let floor = fit.smallestPoint
            let plan = plan(fit)
            #expect(plan.fontSize >= floor, "\(fit) is set at \(plan.fontSize)pt")
            for piece in [plan.leading, plan.trailing] {
                switch piece {
                case .stack(let lines):
                    for line in lines {
                        #expect(line.size >= floor, "\(fit) sets \"\(line.text)\" at \(line.size)pt")
                    }
                case .brickPair(let digits, let codes):
                    for line in digits + codes {
                        #expect(line.size >= floor, "\(fit) sets \"\(line.text)\" at \(line.size)pt")
                    }
                case .glyph, .text, .countdown, .none:
                    continue
                }
            }
        }
    }

    /// The two slivers of Crawl have to read as one continuous string.
    ///
    /// This is the entire difference between Crawl and Twin scroll, and it is the
    /// sort of thing that survives a refactor looking correct while quietly
    /// reading as two unrelated scrollers. So it is asserted rather than trusted:
    /// the leading sliver's window followed by the trailing sliver's window must
    /// equal fourteen consecutive characters of the card.
    @Test func crawlReadsStraightAcrossTheCamera() {
        let line = NotchCardFitPlanner.fullLine(number: number, expiry: expiry, code: code)
        for frame in 0..<12 {
            let plan = plan(.crawl, frame: frame)
            guard case .text(let leading) = plan.leading,
                  case .text(let trailing) = plan.trailing else {
                Issue.record("Crawl must draw text in both slivers")
                return
            }
            let expected = NotchCardFitPlanner.window(line, offset: frame, width: 14)
            #expect(leading + trailing == expected, "frame \(frame) broke the run")
        }
    }

    /// Swap has to actually show everything across its two frames.
    ///
    /// A fit that claims the whole card while alternating is only telling the
    /// truth if the two halves between them cover the card. Nothing else checks
    /// this \u{2014} the stacked test below only walks the stacked fits.
    @Test func swapCoversTheWholeCardAcrossItsTwoFrames() {
        var shown = ""
        for frame in 0..<2 {
            let plan = plan(.swap, frame: frame)
            for piece in [plan.leading, plan.trailing] {
                guard case .text(let value) = piece else { continue }
                shown += value
            }
        }
        let digits = shown.filter(\.isNumber)
        let expected = (number + expiry.filter(\.isNumber) + code).count
        #expect(digits.count == expected, "Swap shows \(digits.count) of \(expected) digits")
    }

    /// Brick is the only fit that names its fields, so the names have to be there.
    @Test func brickLabelsTheTwoFieldsNobodyCanGuess() {
        let plan = plan(.brick)
        var lines: [String] = []
        for piece in [plan.leading, plan.trailing] {
            guard case .stack(let stack) = piece else { continue }
            lines += stack.map(\.text)
        }
        #expect(lines.contains("EXP"))
        #expect(lines.contains("CVV"))
    }

    /// Every character the stacked fits promise has to actually be on screen.
    ///
    /// The whole point of the new fits is that nothing is withheld, so this walks
    /// what each one claims rather than trusting the flag on the enum.
    @Test func theStackedFitsShowWhatTheyClaimTo() {
        let digits = number + expiry.filter(\.isNumber) + code
        for fit in NotchCardFit.allCases where fit.isStacked {
            let plan = plan(fit)
            var shown = ""
            for piece in [plan.leading, plan.trailing] {
                guard case .stack(let lines) = piece else { continue }
                shown += lines.map(\.text).joined()
            }
            let shownDigits = shown.filter(\.isNumber)
            if fit.showsWholeCard {
                #expect(
                    shownDigits.count == digits.count,
                    "\(fit) claims the whole card but shows \(shownDigits.count) of \(digits.count) digits"
                )
            } else {
                #expect(!shownDigits.isEmpty, "\(fit) shows nothing at all")
            }
        }
    }

    /// Stacked fits have to be bigger than the dense fits they trade against.
    ///
    /// The claim made in the picker is that using the sliver's height buys size.
    /// If Grouped were not appreciably larger than the micro list, the claim is
    /// marketing.
    @Test func usingTheHeightActuallyBuysSize() {
        let grouped = plan(.grouped)
        let micro = plan(.microList)
        #expect(grouped.fontSize > micro.fontSize * 1.4)

        guard case .stack(let lines) = plan(.focus).trailing, let quad = lines.first else {
            Issue.record("Focus should stack its quarter")
            return
        }
        #expect(quad.size >= 15, "Focus is meant to be the largest, and is \(quad.size)pt")
    }

    /// Two-up exists to make the expiry and the code the big things.
    @Test func twoUpSetsTheShortFieldsLargerThanTheNumber() {
        guard case .stack(let leading) = plan(.twoUp).leading, leading.count == 2 else {
            Issue.record("Two-up should stack two lines")
            return
        }
        #expect(leading[1].size > leading[0].size)
        #expect(leading[1].text == expiry)
        #expect(leading[1].isKey)
    }

    /// Twin scroll is only worth having if the two sides differ.
    @Test func twinScrollRunsTheTwoSlaversOutOfStep() {
        for frame in 0..<6 {
            let plan = plan(.twinScroll, frame: frame)
            #expect(plan.leading != plan.trailing, "frame \(frame) shows the same thing twice")
        }
    }

    /// Focus has to say which quarter it is on, or 4242 is indistinguishable.
    @Test func focusMarksItsPositionWithDots() {
        for index in 0..<4 {
            guard case .stack(let marker) = plan(.focus, frame: index).leading,
                  let dots = marker.first?.text else {
                Issue.record("Focus should stack a marker")
                return
            }
            #expect(dots.count == 4)
            #expect(dots.filter { $0 == "\u{25CF}" }.count == 1)
            #expect(Array(dots)[index] == "\u{25CF}")
        }
    }

    /// The micro list's promise is six cards, three a side, two lines each.
    @Test func microListCarriesSixCardsThreeASide() {
        let plan = plan(.microList)
        guard case .stack(let leading) = plan.leading, case .stack(let trailing) = plan.trailing else {
            Issue.record("Micro list should stack both slivers")
            return
        }
        #expect(leading.count == 6, "three cards of two lines, and got \(leading.count)")
        #expect(trailing.count == 6)

        // The copied card is pinned to the first slot, ungrouped.
        #expect(leading[0].text == number)
        #expect(leading[1].text == "\(expiry) \(code)")

        // Every line carries a card index, and each card's two lines share one —
        // that shared index is the whole separation mechanism at this size.
        let indices = (leading + trailing).map(\.tintIndex)
        #expect(indices.allSatisfy { $0 != nil })
        #expect(leading[0].tintIndex == leading[1].tintIndex)
        #expect(leading[0].tintIndex != leading[2].tintIndex)
        #expect(Set(indices.compactMap { $0 }).count == 6, "six cards should be six colours")
    }

    /// The dossier exists to show the address. If it does not, it is just Stacked.
    @Test func microDossierPutsTheAddressOnTheTrailingSliver() {
        let plan = plan(.microDossier)
        guard case .stack(let leading) = plan.leading, case .stack(let trailing) = plan.trailing else {
            Issue.record("Micro dossier should stack both slivers")
            return
        }
        #expect(leading.first?.text == number)
        #expect(leading.contains { $0.text.contains("MCALLISTER") })
        #expect(leading.contains { $0.text.contains("ING BANK") })

        let address = trailing.map(\.text).joined(separator: " ")
        #expect(address.contains("Beaumont"))
        #expect(address.contains("Brunswick"))
    }

    /// A card with nothing but numbers must not draw an empty sliver.
    @Test func microDossierSaysSoWhenThereIsNoAddress() {
        let plan = NotchCardFitPlanner.plan(
            fit: .microDossier,
            number: "5555555555554444",
            expiry: "07/26",
            code: "720",
            frame: 0,
            book: Self.book
        )
        guard case .stack(let trailing) = plan.trailing else {
            Issue.record("Micro dossier should stack the trailing sliver")
            return
        }
        #expect(!trailing.isEmpty)
        #expect(trailing.map(\.text).joined(separator: " ").lowercased().contains("no address"))
    }

    @Test func splitCarriesEveryDigitOfTheNumber() {
        let plan = plan(.split)
        guard case .text(let leading) = plan.leading, case .text(let trailing) = plan.trailing else {
            Issue.record("Split should put text in both slivers")
            return
        }
        // Grouped now, and split on the gap between groups rather than by counting
        // characters. The digits are unchanged; the spaces are the fix.
        #expect(leading == "4242 4242")
        #expect(trailing == "4242 4242")
        #expect(CardDigits.plain(leading + trailing) == number)
    }

    /// The fours rule has to reach the collapsed island, not just the big surfaces.
    ///
    /// The bug this whole change started from: the slivers halved the *bare* digits
    /// by character count, so nothing on the closed island was ever grouped and an
    /// Amex was cut through the middle of its third group.
    @Test func everyHalvedFitSplitsBetweenGroupsRatherThanThroughOne() {
        for fit in [NotchCardFit.settle, .stacked, .split, .swap, .twoUp] {
            for card in [(number, code, "4242 4242", "4242 4242"), (amex, "1234", "3782 8224", "6310 005")] {
                let (first, second) = NotchCardFitPlanner.halves(card.0)
                #expect(first == card.2, "\(fit) leading half of \(card.0) was \(first)")
                #expect(second == card.3, "\(fit) trailing half of \(card.0) was \(second)")
                // Nothing may end or begin mid-group.
                #expect(!first.hasSuffix(" "))
                #expect(!second.hasPrefix(" "))
                #expect(CardDigits.plain(first + second) == CardDigits.plain(card.0))
            }
        }
    }

    /// The scrolling looks read from the grouped line too.
    @Test func theScrollingFitsReadFromTheGroupedNumber() {
        let line = NotchCardFitPlanner.fullLine(number: amex, expiry: expiry, code: "1234")
        #expect(line == "3782 8224 6310 005 09/29 1234")
    }

    @Test func codesShowsExactlyTheExpiryAndTheCode() {
        let plan = plan(.codes)
        #expect(plan.leading == .text(expiry))
        #expect(plan.trailing == .text(code))
    }

    /// Flip has to reach every part of the card, or it is hiding some of it by
    /// another name.
    @Test func flipEventuallyShowsEveryPartOfTheCard() {
        let segments = NotchCardFitPlanner.segments(number: number, expiry: expiry, code: code)
        var seen: Set<String> = []
        for frame in 0..<segments.count {
            guard case .text(let value) = plan(.flip, frame: frame).trailing else { continue }
            seen.insert(value)
        }
        #expect(seen.count == segments.count)
        #expect(seen.contains(expiry))
        #expect(seen.contains(code))
        #expect(seen.contains("4242"))
    }

    /// The ticker must loop rather than run off the end into empty slivers.
    @Test func theTickerWrapsRatherThanRunningOut() {
        let line = NotchCardFitPlanner.fullLine(number: number, expiry: expiry, code: code)
        let width = 7
        for frame in [0, 5, line.count - 1, line.count + 3, line.count * 4] {
            let window = NotchCardFitPlanner.window(line, offset: frame, width: width)
            #expect(window.count == width, "frame \(frame) produced \(window.count) characters")
        }
    }

    /// Quads names which quarter it is on, or the user cannot tell 4242 from 4242.
    @Test func quadsMarksWhichQuarterItIsShowing() {
        let quarters = NotchCardFitPlanner.quarters(number: number)
        #expect(quarters.count == 4)
        for index in 0..<quarters.count {
            let plan = plan(.quads, frame: index)
            #expect(plan.leading == .text("\(index + 1)/4"))
            #expect(plan.trailing == .text(quarters[index]))
        }
    }

    /// Amex is fifteen digits, so its last group is five and its code is four.
    @Test func amexIsFittedOnItsOwnTerms() {
        let quadsPlan = plan(.quads, frame: 3, number: amex, code: "1234")
        #expect(quadsPlan.trailing == .text("005"))

        let codes = plan(.codes, number: amex, code: "1234")
        #expect(codes.trailing == .text("1234"))
    }

    /// An empty card must not produce a pill full of blank boxes.
    @Test func anEmptyCardFallsBackToTheCountdown() {
        let plan = NotchCardFitPlanner.plan(fit: .microList, number: "", expiry: "", code: "", frame: 0)
        #expect(plan.leading == .glyph)
        #expect(plan.trailing == .countdown)
    }

    /// A micro look with no book behind it falls back to the copied card alone.
    ///
    /// The book is emptied when the app locks and is not written at all until one of
    /// these looks is chosen, so "no book" is a real state rather than a hypothetical.
    @Test func theMicroLooksSurviveAnEmptyBook() {
        for fit in [NotchCardFit.microList, .microDossier] {
            let plan = NotchCardFitPlanner.plan(
                fit: fit,
                number: number,
                expiry: expiry,
                code: code,
                frame: 0,
                book: []
            )
            guard case .stack(let leading) = plan.leading else {
                Issue.record("\(fit) should still stack with no book")
                return
            }
            #expect(leading.first?.text == number)
            #expect(plan.fontSize >= fit.smallestPoint)
        }
    }

    /// The two dense looks are allowed below the general floor, and nothing else is.
    @Test func onlyTheMicroLooksMayGoBelowFivePoints() {
        for fit in NotchCardFit.allCases {
            let floor = fit.smallestPoint
            if fit.readsCardBook {
                #expect(floor == 4, "\(fit) should be allowed down to 4pt")
            } else {
                #expect(floor == NotchCardStyling.smallestPoint, "\(fit) should keep the 5pt floor")
            }
        }
    }

    /// A device that had chosen the retired Micro must not lose every other setting.
    @Test func theRetiredMicroDecodesAsMicroList() throws {
        let decoded = try JSONDecoder().decode(NotchCardFit.self, from: Data("\"micro\"".utf8))
        #expect(decoded == .microList)

        // And an unknown name lands on the default rather than throwing, which is
        // what would take `NotchPreferences` down with it.
        let unknown = try JSONDecoder().decode(NotchCardFit.self, from: Data("\"whatever\"".utf8))
        #expect(unknown == NotchPreferences.default.cardFit)
    }

    /// A combination saved before the second slider existed must still decode.
    @Test func stylingSavedWithoutAPanelScaleStillDecodes() throws {
        let legacy = Data("""
        {"labels":true,"motion":false,"markers":false,"autoOpen":true,"scale":1.2}
        """.utf8)
        let decoded = try JSONDecoder().decode(NotchCardStyling.self, from: legacy)
        #expect(decoded.labels)
        #expect(decoded.autoOpen)
        #expect(abs(decoded.scale - 1.2) < 0.001)
        #expect(abs(decoded.panelScale - 1) < 0.001, "the missing slider should default to its own size")
    }

    /// The second slider has to actually move the big surfaces, and only upwards.
    @Test func thePanelScaleMovesTheBigSurfaces() {
        var styling = NotchCardStyling.plain
        #expect(styling.panelPoint(19) == 19)

        styling.panelScale = 1.4
        #expect(styling.panelPoint(19) > 19)

        // Edge-touching is the floor on the big surfaces too, so asking for less
        // than it lands back on it rather than going under.
        styling.panelScale = 0.65
        #expect(styling.panelPoint(19) == 19)

        // Clamped at both ends whatever is asked for.
        styling.panelScale = 99
        #expect(styling.panelPoint(30) <= NotchCardStyling.largestPanelPoint)
        styling.panelScale = -5
        #expect(styling.panelPoint(8) >= NotchCardStyling.smallestPanelPoint)
    }

    /// The number on a big surface is measured against that surface, not guessed.
    ///
    /// It was a flat nineteen points on all three, which on the Lock Screen is about
    /// two thirds of the room the digits have — on the one surface whose whole job is
    /// letting somebody read a card back without unlocking the phone.
    @Test func theBigSurfacesSizeTheNumberToTheRoomTheyHave() {
        let grouped = CardDigits.grouped(number)

        for slot in [NotchSlot.lockScreen, .expandedBottom] {
            let width = NotchMetrics.cardNumberWidth(for: slot)
            let point = NotchCardFitPlanner.panelSize(forCharacters: grouped.count, width: width)
            let drawn = CGFloat(grouped.count) * point * NotchCardFitPlanner.digitAdvance

            #expect(drawn <= width + 0.5, "\(slot) draws \(drawn)pt into \(width)pt")

            // Sizes round down to the half point, so the most a maximised line can
            // leave unused is what half a point of type is worth across it.
            let rounding = CGFloat(grouped.count) * 0.5 * NotchCardFitPlanner.digitAdvance
            #expect(
                drawn >= width - rounding,
                "\(slot) leaves \(width - drawn)pt unused, and rounding only explains \(rounding)pt"
            )
        }

        // The Lock Screen is the surface this rule was brought in for: it is the
        // one whose whole job is letting a card be read without unlocking the
        // phone, and it was drawing at a flat nineteen points.
        let lockScreen = NotchCardFitPlanner.panelSize(
            forCharacters: grouped.count,
            width: NotchMetrics.cardNumberWidth(for: .lockScreen)
        )
        #expect(lockScreen > 19, "the Lock Screen should now beat the old fixed nineteen points")

        // The opened island is genuinely narrower once the two code chips are
        // standing beside the number, so it lands under the old constant — which is
        // the rule working rather than a regression. What matters is that it is the
        // measurement, not a guess.
        let island = NotchCardFitPlanner.panelSize(
            forCharacters: grouped.count,
            width: NotchMetrics.cardNumberWidth(for: .expandedBottom)
        )
        #expect(island < lockScreen)
        #expect(island > 12, "the island should still be comfortably readable")
    }

    /// The moving fits are named once, and every one of them has a cadence.
    ///
    /// The picker counts these rather than hard-coding "three of them move", so a
    /// new fit cannot make that sentence a lie without failing here first.
    @Test func onlyTheMovingFitsCarryAFrameInterval() {
        let moving = NotchCardFit.allCases.filter(\.isAnimated)
        #expect(moving.count == 10)
        #expect(Set(moving) == Set([
            .ticker, .flip, .quads, .twinScroll, .focus, .crawl, .swap,
            .pairs, .eights, .pingPong
        ]))
        for fit in NotchCardFit.allCases {
            #expect((fit.frameInterval > 0) == fit.isAnimated, "\(fit) disagrees with itself")
        }
    }

    /// A fit that stacks must actually stack, and one that does not must not.
    @Test func theStackedFlagMatchesWhatIsDrawn() {
        for fit in NotchCardFit.allCases {
            let plan = plan(fit)
            let draws = [plan.leading, plan.trailing].contains { piece in
                if case .stack = piece { return true }
                return false
            }
            #expect(draws == fit.isStacked, "\(fit) says isStacked is \(fit.isStacked)")
        }
    }

    /// Every fit has to say what it is and what it costs — the picker shows both.
    @Test func everyFitExplainsItself() {
        for fit in NotchCardFit.allCases {
            #expect(!fit.label.isEmpty)
            #expect(fit.detail.count > 40, "\(fit) needs a real explanation")
            #expect(!fit.icon.isEmpty)
        }
        // The count is a canary rather than a fact worth knowing: the Settings row
        // and the picker both derive it now, and this is what tells whoever adds
        // the twenty-fifth look that there are sentences counting them.
        #expect(NotchCardFit.allCases.count == 24)
        #expect(NotchPreferences.default.cardFit == .settle)
    }

    /// The default must be one that shows the whole card, not the last four.
    ///
    /// The entire reason this round exists: copying a card and getting a brand mark
    /// and four digits is the behaviour being replaced.
    @Test func theDefaultShowsTheWholeCardCollapsed() {
        #expect(NotchPreferences.default.cardFit.showsWholeCard)
        #expect(!NotchPreferences.default.cardFit.isAnimated)
    }
}
