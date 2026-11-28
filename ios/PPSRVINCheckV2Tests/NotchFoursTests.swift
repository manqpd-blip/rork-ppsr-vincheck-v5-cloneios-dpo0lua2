//
//  The fours rule, walked across every look and every surface.
//
//  This exists because the same fault has now been reported three times: a card
//  number appearing somewhere as an unbroken run of digits. Each time it was fixed
//  in the one place it was noticed, and each time another look was still doing it.
//  A rule that is enforced look-by-look is a rule that gets forgotten by whoever
//  adds the nineteenth one.
//
//  So these do not check a fit. They enumerate `NotchCardFit.allCases` and every
//  `NotchSlot`, pull the real plans out of the real planner, and insist that any
//  run of more than four digits anywhere in the output is broken into fours. A new
//  look that forgets is caught by a test nobody had to remember to write.
//
//  IMPORTANT, and unchanged since the last time it was said: nothing in this
//  target is compiled by the build machine, which builds the app scheme alone.
//  That was proved by planting a deliberate type error in a test file and watching
//  the build pass. Everything here is reviewed code, not a passing check.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

// MARK: - Reading a plan back

/// Pulls every string a plan would draw out of it, whatever shape it is in.
///
/// The point of going through the piece cases rather than testing each fit's
/// return value by hand: a look that starts returning a `brickPair` where it used
/// to return a `stack` keeps being checked, instead of quietly falling out of
/// coverage the day its shape changed.
private func drawnText(in plan: NotchSliverPlan) -> [String] {
    drawnText(in: plan.leading) + drawnText(in: plan.trailing)
}

private func drawnText(in piece: NotchSliverPiece) -> [String] {
    switch piece {
    case .text(let value):
        return [value]
    case .stack(let lines):
        return lines.map(\.text)
    case .brickPair(let digits, let codes):
        return (digits + codes).map(\.text)
    case .glyph, .countdown, .none:
        return []
    }
}

/// The longest unbroken run of digits in a string.
///
/// The whole assertion, reduced to one number. Five means a group of four ran into
/// the next one; four or fewer means every group is separated by something.
private func longestDigitRun(_ text: String) -> Int {
    var longest = 0
    var current = 0
    for character in text {
        if character.isNumber {
            current += 1
            longest = max(longest, current)
        } else {
            current = 0
        }
    }
    return longest
}

// MARK: - The rule itself

struct DigitRunTests {
    @Test func theRunCounterSeesAnUnbrokenNumber() {
        #expect(longestDigitRun("4242424242424242") == 16)
    }

    @Test func theRunCounterAcceptsAGroupedNumber() {
        #expect(longestDigitRun("4242 4242 4242 4242") == 4)
    }

    /// Amex included: strict fours, so the last group is three and never longer.
    @Test func theRunCounterAcceptsAGroupedAmex() {
        #expect(longestDigitRun("3782 8224 6310 005") == 4)
    }

    /// An expiry is `MM/YY`, so it never trips the rule on its own.
    @Test func shortFieldsNeverTripTheRule() {
        #expect(longestDigitRun("09/29") <= 4)
        #expect(longestDigitRun("1234") <= 4)
    }
}

// MARK: - Every look

struct EveryLookGroupsInFoursTests {
    private static let visa = "4242424242424242"
    private static let amex = "378282246310005"

    /// A book with billing detail, so the looks that read one are tested on what
    /// they actually draw rather than on their empty-book fallback.
    private static let book: [NotchCardNote] = [
        NotchCardNote(
            number: visa,
            expiry: "09/29",
            code: "123",
            brand: "Visa",
            name: "SARAH MCALLISTER",
            bank: "ING BANK",
            addressLine: "1247 Beaumont Crescent",
            locality: "Brunswick VIC 3056",
            country: "Australia",
            isWorking: true
        ),
        NotchCardNote(
            number: "5412751234567890",
            expiry: "04/28",
            code: "455",
            brand: "Mastercard",
            isWorking: true
        ),
        NotchCardNote(number: "4111111111111111", expiry: "11/27", code: "091", brand: "Visa"),
        NotchCardNote(number: "6011000990139424", expiry: "02/30", code: "318", brand: "Discover"),
        NotchCardNote(number: "5555555555554444", expiry: "07/26", code: "720", brand: "Mastercard"),
        NotchCardNote(number: "3566002020360505", expiry: "12/29", code: "884", brand: "JCB"),
    ]

    /// Every look, every frame of its cycle, on both card lengths.
    ///
    /// Frames matter: the moving looks show a different slice each tick, and a look
    /// that groups correctly on frame zero and not on frame three is still broken —
    /// that is exactly the shape the `segments` fault had.
    @Test func noLookEverDrawsMoreThanFourDigitsTogether() {
        for fit in NotchCardFit.allCases {
            for number in [Self.visa, Self.amex] {
                for frame in 0..<8 {
                    let plan = NotchCardFitPlanner.plan(
                        fit: fit,
                        number: number,
                        expiry: "09/29",
                        code: number == Self.amex ? "1234" : "123",
                        frame: frame,
                        book: fit.readsCardBook ? Self.book : []
                    )
                    for text in drawnText(in: plan) {
                        #expect(
                            longestDigitRun(text) <= CardDigits.groupSize,
                            "\(fit.label) drew \"\(text)\" at frame \(frame)"
                        )
                    }
                }
            }
        }
    }

    /// The same, with every effect switched on at once.
    ///
    /// Motion swaps a look's own layout for a different one mid-cycle, and markers
    /// rebuild a stack from scratch. Both are places where a grouped string could be
    /// reassembled ungrouped without any single look looking wrong.
    @Test func theEffectsCannotUngroupALook() {
        let loud = NotchCardStyling(
            labels: true,
            motion: true,
            markers: true,
            autoOpen: true,
            scale: 1.4,
            panelScale: 1.2
        )
        for fit in NotchCardFit.allCases {
            for frame in 0..<8 {
                let plan = NotchCardFitPlanner.plan(
                    fit: fit,
                    number: Self.visa,
                    expiry: "09/29",
                    code: "123",
                    frame: frame,
                    styling: loud,
                    book: fit.readsCardBook ? Self.book : []
                )
                for text in drawnText(in: plan) {
                    #expect(
                        longestDigitRun(text) <= CardDigits.groupSize,
                        "\(fit.label) with every effect on drew \"\(text)\""
                    )
                }
            }
        }
    }

    /// The looks that read the card book, drawn with an empty one.
    ///
    /// Their fallback builds a card note from the payload rather than the book, and
    /// a fallback is exactly the path that gets written once and never looked at.
    @Test func theBookLooksGroupWithNoBookToRead() {
        for fit in NotchCardFit.allCases where fit.readsCardBook {
            let plan = NotchCardFitPlanner.plan(
                fit: fit,
                number: Self.visa,
                expiry: "09/29",
                code: "123",
                frame: 0,
                book: []
            )
            for text in drawnText(in: plan) {
                #expect(
                    longestDigitRun(text) <= CardDigits.groupSize,
                    "\(fit.label) with an empty book drew \"\(text)\""
                )
            }
        }
    }
}

// MARK: - Every surface

struct EverySurfaceGroupsInFoursTests {
    private static func state(_ number: String) -> CopiedCardActivityAttributes.ContentState {
        CopiedCardActivityAttributes.ContentState(
            number: number,
            expiry: "09/29",
            code: "123",
            brand: "Visa",
            copiedAt: .now,
            expiresAt: .now.addingTimeInterval(300)
        )
    }

    /// The Lock Screen, both halves of the opened island, and the two slivers.
    ///
    /// `number(for:)` is the one seam every surface asks for its digits through, so
    /// walking the slots is genuinely walking the surfaces.
    @Test func everySlotAsksForAGroupedNumber() {
        for number in ["4242424242424242", "378282246310005"] {
            let content = Self.state(number)
            for slot in NotchSlot.allCases {
                #expect(
                    longestDigitRun(content.number(for: slot)) <= CardDigits.groupSize,
                    "\(slot) drew \(content.number(for: slot))"
                )
            }
        }
    }

    /// The circle beside the island steps four characters at a time, never more.
    @Test func theLensNeverShowsMoreThanOneGroup() {
        let content = Self.state("4242424242424242")
        for frame in 0..<10 {
            let step = NotchCardFitPlanner.lensStep(
                number: content.number,
                expiry: content.expiry,
                code: content.code,
                frame: frame
            )
            #expect(
                longestDigitRun(step.text) <= CardDigits.groupSize,
                "the lens drew \(step.text) at frame \(frame)"
            )
        }
    }

    /// The scrolling looks read from one long line; that line is grouped too.
    @Test func theScrollingLineIsGrouped() {
        let line = NotchCardFitPlanner.fullLine(
            number: "4242424242424242",
            expiry: "09/29",
            code: "123"
        )
        #expect(longestDigitRun(line) <= CardDigits.groupSize)
    }
}

// MARK: - What must never be grouped

struct GroupingStaysOnScreenTests {
    /// Spacing is a display decision and must never reach a form or the clipboard.
    ///
    /// The other half of the rule, and the more expensive half to get wrong: a space
    /// travelling into a checkout field is a failed search that costs money.
    @Test func plainStripsWhateverGroupingAdded() {
        let grouped = CardDigits.grouped("4242424242424242")
        #expect(grouped.contains(" "))
        #expect(CardDigits.plain(grouped) == "4242424242424242")
    }

    /// A card note keeps its identity ungrouped even though it draws grouped.
    @Test func aNoteIsIdentifiedByItsBareDigits() {
        let note = NotchCardNote(number: "4242 4242 4242 4242", expiry: "09/29", code: "123")
        #expect(note.number == "4242424242424242")
        #expect(note.plainNumber == "4242424242424242")
        #expect(note.displayNumber == "4242 4242 4242 4242")
    }

    /// Grouping an already-grouped number changes nothing.
    @Test func groupingIsSafeToApplyTwice() {
        let once = CardDigits.grouped("4242424242424242")
        #expect(CardDigits.grouped(once) == once)
    }
}

// MARK: - The slicing helpers

struct SliceHelperTests {
    /// The fault this was written for: `segments` used to cut on the raw string.
    ///
    /// Handed an already-grouped number it sliced every four *characters*, which
    /// straddles the spaces and produces groups that are not the card at all.
    @Test func segmentsStripsBeforeItSlices() {
        let fromBare = NotchCardFitPlanner.segments(
            number: "4111111111111111",
            expiry: "09/29",
            code: "123"
        )
        let fromGrouped = NotchCardFitPlanner.segments(
            number: "4111 1111 1111 1111",
            expiry: "09/29",
            code: "123"
        )
        #expect(fromBare == fromGrouped)
        #expect(fromBare.first == "4111")
        #expect(fromBare.contains("09/29"))
        #expect(fromBare.contains("123"))
    }

    /// Halving splits between groups, never through the middle of one.
    @Test func halvesCutsOnAGap() {
        let (left, right) = NotchCardFitPlanner.halves("4242424242424242")
        #expect(left == "4242 4242")
        #expect(right == "4242 4242")
    }

    /// Amex has an odd number of groups; the extra one goes left.
    @Test func anOddNumberOfGroupsLeansLeft() {
        let (left, right) = NotchCardFitPlanner.halves("378282246310005")
        #expect(left == "3782 8224")
        #expect(right == "6310 005")
        #expect(longestDigitRun(left) <= 4)
        #expect(longestDigitRun(right) <= 4)
    }

    /// Quarters is the definition every other helper is built on.
    @Test func quartersIsStrictFours() {
        #expect(NotchCardFitPlanner.quarters(number: "378282246310005") == ["3782", "8224", "6310", "005"])
    }
}
