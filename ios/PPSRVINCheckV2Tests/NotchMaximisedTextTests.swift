import Foundation
import Testing

@testable import PPSRVINCheckV2

/// The size rule, checked rather than trusted.
///
/// The rule is one sentence: **every look draws its text as large as the strip
/// physically allows, so the longest line touches the edge — and that size is the
/// floor, not the target.** It is worth a suite of its own because it is the kind
/// of rule that decays silently. A ceiling typed into one fit, a constant left
/// behind in a clamp, a new look that sizes itself by eye, and the rule is broken
/// in one place out of twenty-four with nothing to say so: the system does not
/// warn when a sliver is under-filled, and it does not warn when one overflows
/// either. It simply draws it wrong.
///
/// So these enumerate. Every look, both card lengths, several frames, every
/// combination of effects — because "it fits" and "it fills" are two different
/// claims and the old suite only ever checked the first.
struct NotchMaximisedTextTests {
    private let number = "4242424242424242"
    private let amex = "378282246310005"
    private let expiry = "09/29"
    private let code = "123"

    private func plan(
        _ fit: NotchCardFit,
        frame: Int = 0,
        number: String? = nil,
        code: String? = nil,
        styling: NotchCardStyling = .plain
    ) -> NotchSliverPlan {
        NotchCardFitPlanner.plan(
            fit: fit,
            number: number ?? self.number,
            expiry: expiry,
            code: code ?? self.code,
            frame: frame,
            styling: styling,
            book: Self.book
        )
    }

    /// Six cards, so the dense looks are measured with a full book behind them.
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
            country: "Australia",
            isWorking: true
        ),
        NotchCardNote(number: "5412751234567890", expiry: "04/28", code: "455", brand: "Mastercard", isWorking: true),
        NotchCardNote(number: "4111111111111111", expiry: "11/27", code: "091", brand: "Visa"),
        NotchCardNote(number: "6011000990139424", expiry: "02/30", code: "318", brand: "Discover"),
        NotchCardNote(number: "5555555555554444", expiry: "07/26", code: "720", brand: "Mastercard"),
        NotchCardNote(number: "3566002020360505", expiry: "12/29", code: "884", brand: "JCB"),
    ]

    // MARK: - Measuring maximisation

    /// The same plan with every size half a point larger.
    ///
    /// This is how "as large as it goes" is checked, and it is deliberately not a
    /// percentage. Sizes round down to the half point at three separate stages, so a
    /// line can never land exactly on its edge — which makes any "fills at least N%"
    /// threshold either too loose to catch a genuinely undersized look or too tight
    /// for the smallest type here, where half a point is five per cent.
    ///
    /// Half a point is the grid the sizes live on, so the precise claim is: this one
    /// fits, and the next size up does not. That is what maximised means, stated in
    /// the only units the answer can actually take.
    private func bumped(_ plan: NotchSliverPlan) -> NotchSliverPlan {
        NotchSliverPlan(
            leading: bumped(plan.leading),
            trailing: bumped(plan.trailing),
            fontSize: plan.fontSize + 0.5,
            tracking: plan.tracking
        )
    }

    private func bumped(_ piece: NotchSliverPiece) -> NotchSliverPiece {
        switch piece {
        case .stack(let lines):
            return .stack(lines.map { bumped($0) })
        case .brickPair(let digits, let codes):
            return .brickPair(digits: digits.map { bumped($0) }, codes: codes.map { bumped($0) })
        case .glyph, .text, .countdown, .none:
            return piece
        }
    }

    private func bumped(_ line: NotchSliverLine) -> NotchSliverLine {
        NotchSliverLine(
            line.text,
            size: line.size + 0.5,
            tracking: line.tracking,
            isKey: line.isKey,
            tintIndex: line.tintIndex
        )
    }

    /// Every size in a plan, for comparing two of them.
    private func sizes(of plan: NotchSliverPlan) -> [CGFloat] {
        [plan.leading, plan.trailing].flatMap { piece -> [CGFloat] in
            switch piece {
            case .stack(let lines): return lines.map(\.size)
            case .brickPair(let digits, let codes): return (digits + codes).map(\.size)
            case .glyph, .text, .countdown, .none: return []
            }
        } + [plan.fontSize]
    }

    // MARK: - The rule

    /// Every look, both card lengths, every frame: this size fits and the next does not.
    @Test func everyLookIsDrawnAsLargeAsItsStripAllows() {
        for fit in NotchCardFit.allCases {
            for frame in 0..<8 {
                for card in [(number, code), (amex, "1234")] {
                    let plan = plan(fit, frame: frame, number: card.0, code: card.1)

                    #expect(
                        !NotchCardFitPlanner.overflows(plan),
                        "\(fit) frame \(frame) with \(card.0.count) digits already overflows at edge-touching"
                    )
                    #expect(
                        NotchCardFitPlanner.overflows(bumped(plan)),
                        "\(fit) frame \(frame) with \(card.0.count) digits has half a point of room going spare"
                    )
                }
            }
        }
    }

    /// Every effect combination, at the default size, still touches and never clips.
    ///
    /// Markers are the case worth enumerating: a marker adds a line to a stack that
    /// was measured to fit exactly, and the sizing has to be redone around it rather
    /// than the extra line being drawn over the edge.
    @Test func everyEffectCombinationStillTouchesTheEdge() {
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
                                "\(fit) labels:\(labels) motion:\(motion) markers:\(markers) clips at frame \(frame)"
                            )
                            #expect(
                                NotchCardFitPlanner.overflows(bumped(candidate)),
                                "\(fit) labels:\(labels) markers:\(markers) has room going spare at frame \(frame)"
                            )
                        }
                    }
                }
            }
        }
    }

    /// Overscan is genuinely past the edge, and only reachable above the floor.
    @Test func overscanGoesPastTheEdgeAndTheFloorDoesNot() {
        var overscanned = NotchCardStyling.plain
        overscanned.scale = NotchCardStyling.scaleRange.upperBound
        #expect(overscanned.overscanPercent == 60)

        // Something has to actually overflow at the top of the range, or the
        // control is not doing what it says.
        let pushed = plan(.grouped, styling: overscanned)
        #expect(NotchCardFitPlanner.overflows(pushed))
        #expect(pushed.fontSize > plan(.grouped).fontSize)

        // And nothing overflows at the floor, on any look.
        for fit in NotchCardFit.allCases {
            #expect(
                !NotchCardFitPlanner.overflows(plan(fit)),
                "\(fit) clips at edge-touching, which is the one size that must not"
            )
        }
        #expect(NotchCardStyling.plain.overscanPercent == 0)
    }

    /// The maximiser is idempotent: what it produces, it leaves alone.
    ///
    /// Worth stating because it is what makes "edge-touching is one size" true. A
    /// pass that grew its own output would mean the answer depended on how many
    /// times it had been asked.
    @Test func maximisingAnAlreadyMaximisedPlanChangesNothing() {
        for fit in NotchCardFit.allCases {
            for frame in 0..<4 {
                let once = plan(fit, frame: frame)
                let twice = NotchCardFitPlanner.maximised(once)

                let before = sizes(of: once)
                let after = sizes(of: twice)
                #expect(before.count == after.count, "\(fit) changed shape on a second pass")

                for (a, b) in zip(before, after) {
                    // Within the half-point grid the sizes live on. A pass that grew
                    // its own output by a whole step would mean the answer depended
                    // on how many times it had been asked, which is not a rule.
                    #expect(
                        abs(a - b) <= 0.5,
                        "\(fit) at frame \(frame) moved \(a)pt to \(b)pt on a second pass"
                    )
                }
                #expect(!NotchCardFitPlanner.overflows(twice), "\(fit) overflowed on a second pass")
            }
        }
    }

    /// The looks that were capped by a constant are now larger than they were.
    ///
    /// Named individually and deliberately: these are the fits whose own ceilings
    /// were under what their strip holds, which is the concrete thing the rule was
    /// brought in to fix.
    @Test func theLooksThatWereCappedGotBigger() {
        // Four digits in a 46-point strip is a little over 19 points. Focus capped
        // itself at 17, Quads at 15, and the last four at a flat 13.
        #expect(plan(.focus, frame: 0).fontSize >= 19)
        #expect(plan(.quads, frame: 0).fontSize >= 19)
        #expect(plan(.lastFour).fontSize >= 19)

        // The circle was the worst of them: capped at 11 points and hard-bounded at
        // 13, on the surface with the largest type on the island.
        let step = NotchCardFitPlanner.lensStep(
            number: number,
            expiry: expiry,
            code: code,
            frame: 0
        )
        #expect(step.size > 9)
        let across = CGFloat(step.text.count) * step.size * NotchCardFitPlanner.digitAdvance
        #expect(across <= NotchCardFitPlanner.usableLens + 0.5)
    }

    // MARK: - The three new looks

    /// Pairs is the largest type on offer, which is its entire reason for existing.
    @Test func pairsIsTheLargestLookThereIs() {
        let pairs = plan(.pairs, frame: 0).fontSize
        for fit in NotchCardFit.allCases where fit != .pairs {
            #expect(
                pairs >= plan(fit, frame: 0).fontSize,
                "\(fit) is set larger than Pairs, which is meant to be the largest"
            )
        }
        // Near double what a four-digit look manages, which is the claim the
        // picker makes to the user.
        #expect(pairs > plan(.quads, frame: 0).fontSize * 1.35)
    }

    /// The two stepping looks say every digit, in order, and lose nothing.
    ///
    /// Checked on the steps themselves rather than on what gets drawn. A card number
    /// repeats its groups often enough — 4242 4242 4242 4242 is the standard test
    /// card — that gathering drawn strings and looking for the number in them cannot
    /// tell "showed every pair" from "showed the same pair eight times".
    @Test func theSteppingLooksSayEveryDigitWithoutCuttingAGroup() {
        for card in [(number, code), (amex, "1234")] {
            let digits = card.0

            let steps = [
                ("pairs", NotchCardFitPlanner.pairSteps(number: digits, expiry: expiry, code: card.1)),
                ("eights", NotchCardFitPlanner.eightSteps(number: digits, expiry: expiry, code: card.1)),
            ]

            for (name, walk) in steps {
                guard let last = walk.last else {
                    Issue.record("\(name) produced no steps at all")
                    continue
                }

                // Everything but the final step is number, read left to right across
                // the camera. Joined in that order it has to be the card exactly:
                // nothing dropped, nothing repeated, nothing padded.
                let shown = walk.dropLast().map { $0.leading + $0.trailing }.joined()
                #expect(
                    shown == digits,
                    "\(name) walked \(shown) for a card that is \(digits)"
                )

                #expect(last.leading == expiry, "\(name) should end on the expiry")
                #expect(last.trailing == card.1, "\(name) should end on the security code")
            }
        }
    }

    /// Ping-pong steps through the card in its printed groups, then the two fields.
    @Test func pingPongStepsThroughEveryGroupThenTheFields() {
        for card in [(number, code), (amex, "1234")] {
            let pieces = NotchCardFitPlanner.segments(
                number: card.0,
                expiry: expiry,
                code: card.1
            )
            #expect(pieces.dropLast(2).joined() == card.0)
            #expect(pieces.dropLast().last == expiry)
            #expect(pieces.last == card.1)
            // Groups of four, so no step is ever a fragment of one.
            for group in pieces.dropLast(2) {
                #expect(group.count <= CardDigits.groupSize)
            }
        }
    }

    /// Eights reads across the camera in printed groups, three steps for a Visa.
    @Test func eightsPutsTwoWholeGroupsEitherSideOfTheCamera() {
        let steps = NotchCardFitPlanner.eightSteps(number: number, expiry: expiry, code: code)
        #expect(steps.count == 3, "a sixteen-digit card should be two number steps and the codes")
        #expect(steps[0].leading == "4242")
        #expect(steps[0].trailing == "4242")
        #expect(steps[2].leading == expiry)
        #expect(steps[2].trailing == code)

        // Amex is 4-4-4-3, so its last group is short and must not be padded or
        // merged with the one before it.
        let odd = NotchCardFitPlanner.eightSteps(number: amex, expiry: expiry, code: "1234")
        #expect(odd[1].trailing == "005")
    }

    /// Ping-pong alternates sides, which is the whole point of it.
    @Test func pingPongThrowsTheCardFromOneSideToTheOther() {
        var sidesWithDigits: [String] = []
        for frame in 0..<6 {
            let plan = plan(.pingPong, frame: frame)
            if case .stack(let lines) = plan.leading, lines.first?.isKey == true {
                sidesWithDigits.append("leading")
            } else {
                sidesWithDigits.append("trailing")
            }
        }
        #expect(sidesWithDigits == ["leading", "trailing", "leading", "trailing", "leading", "trailing"])
    }

    // MARK: - Walking the book

    /// Next card walks the book and comes back round rather than stopping.
    @Test func theNextCardButtonWalksTheBookAndWrapsRound() {
        let book = Self.book
        let first = book[0].number

        var walked: [String] = []
        var cursor = first
        for _ in 0..<book.count {
            guard let next = CopiedCardRing.next(after: cursor, in: book) else {
                Issue.record("the ring stopped early")
                return
            }
            walked.append(next.number)
            cursor = next.number
        }

        #expect(walked.count == book.count)
        #expect(Set(walked).count == book.count, "the walk repeated a card before finishing")
        #expect(walked.last == first, "the walk should come back round to where it started")
    }

    /// A card the book has never heard of starts the walk rather than ending it.
    @Test func anUnknownCardStartsTheWalkAtTheTop() {
        #expect(CopiedCardRing.next(after: "9999999999999999", in: Self.book)?.number == Self.book[0].number)
        #expect(CopiedCardRing.next(after: "", in: Self.book)?.number == Self.book[0].number)
        #expect(CopiedCardRing.next(after: Self.book[0].number, in: []) == nil)
    }

    /// The position is drawn only for a card the book actually holds.
    @Test func thePositionIsOnlyClaimedForACardTheBookHolds() {
        #expect(CopiedCardRing.position(of: Self.book[0].number, in: Self.book)?.index == 1)
        #expect(CopiedCardRing.position(of: Self.book[3].number, in: Self.book)?.index == 4)
        #expect(CopiedCardRing.position(of: Self.book[0].number, in: Self.book)?.total == Self.book.count)
        #expect(CopiedCardRing.position(of: "9999999999999999", in: Self.book) == nil)
    }

    /// The line the button copies has to be one the pill will accept back.
    ///
    /// The round trip is the test that matters: `CopiedCardLine.parts` is strict by
    /// design, and a line assembled in any other shape would put a card on the
    /// clipboard and then quietly take the pill down as unrecognised.
    @Test func theCopiedLineIsOneThePillCanReadBack() {
        for note in Self.book {
            let line = CopiedCardRing.line(for: note)
            guard let parts = CopiedCardLine.parts(in: line) else {
                Issue.record("the pill refused a line this app wrote: \(line)")
                continue
            }
            #expect(parts.number == note.number)
            #expect(parts.expiry == note.expiry)
            #expect(parts.code == note.code)
        }
    }

    // MARK: - The settings that were unreachable

    /// Every pill switch is separately settable, and the master is not one of them.
    @Test func everyPillHasItsOwnSwitch() {
        var preferences = NotchPreferences.default
        #expect(!preferences.allPillsOff)

        preferences.runPillEnabled = false
        #expect(!preferences.runPillEnabled)
        #expect(preferences.screenCheckPillEnabled, "switching one pill off must not touch another")
        #expect(preferences.copiedCardPillEnabled)

        preferences.screenCheckPillEnabled = false
        preferences.standbyPillEnabled = false
        preferences.copiedCardPillEnabled = false
        #expect(preferences.allPillsOff)
    }

    /// The linger choice reaches all three of the durations it governs.
    @Test func everyLingerChoiceSaysSomethingDifferent() {
        for option in NotchLinger.allCases {
            #expect(!option.label.isEmpty)
            #expect(option.detail.count > 10, "\(option) needs a real explanation")
        }
        #expect(NotchLinger.brief.verdictSeconds ?? 0 < NotchLinger.standard.verdictSeconds ?? 0)
        #expect(NotchLinger.standard.verdictSeconds ?? 0 < NotchLinger.long.verdictSeconds ?? 0)
        #expect(NotchLinger.untilDismissed.verdictSeconds == nil)
        #expect(NotchLinger.untilDismissed.runSeconds == nil)
        #expect(NotchLinger.untilDismissed.plainSeconds == nil)
    }

    /// An accent chosen for one style stays with that style, and survives a save.
    @Test func anAccentIsRememberedPerStyleAndRoundTrips() throws {
        var preferences = NotchPreferences.default
        #expect(preferences.accent(for: .signal) == .signature)

        preferences = preferences.setting(.amber, for: .signal)
        preferences = preferences.setting(.lime, for: .terminal)

        #expect(preferences.accent(for: .signal) == .amber)
        #expect(preferences.accent(for: .terminal) == .lime)
        #expect(preferences.accent(for: .vitals) == .signature)

        // Signature means "leave the style alone", so it is stored as absence
        // rather than as a value, and must read back as itself.
        preferences = preferences.setting(.signature, for: .signal)
        #expect(preferences.accent(for: .signal) == .signature)

        let data = try JSONEncoder().encode(preferences)
        let decoded = try JSONDecoder().decode(NotchPreferences.self, from: data)
        #expect(decoded.accent(for: .terminal) == .lime)
        #expect(decoded.accent(for: .signal) == .signature)
    }

    /// A payload saved by the build before this one must not smuggle in a smaller size.
    ///
    /// The one route by which the floor could be broken without any control being
    /// dragged: the previous build's range went down to 0.7, and those payloads are
    /// sitting in the App Group on every device that has the app.
    @Test func aSettingsPayloadFromTheOldBuildIsRaisedToTheFloor() throws {
        let legacy = Data("""
        {"labels":false,"motion":false,"markers":false,"autoOpen":false,"scale":0.7,"panelScale":0.65}
        """.utf8)
        let decoded = try JSONDecoder().decode(NotchCardStyling.self, from: legacy)

        // The stored value is kept as it was written — rewriting somebody's saved
        // settings on read is its own kind of surprise — but nothing drawn from it
        // may go under edge-touching.
        #expect(decoded.clampedScale == 1)
        #expect(decoded.clampedPanelScale == 1)
        #expect(decoded.overscanPercent == 0)

        let drawn = NotchCardFitPlanner.plan(
            fit: .grouped,
            number: number,
            expiry: expiry,
            code: code,
            frame: 0,
            styling: decoded
        )
        let touching = plan(.grouped)
        #expect(drawn.fontSize == touching.fontSize)
    }
}
