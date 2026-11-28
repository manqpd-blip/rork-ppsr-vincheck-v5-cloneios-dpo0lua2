//  Guardrails for the notch styles themselves.
//
//  These exist because of a specific failure: two styles asked the font system
//  for faces by name, the files were not in the app at all, and both silently
//  drew in the system face instead — on the device and in the previews meant to
//  prove otherwise. Nothing failed, nothing logged, and the picker went on
//  badging them "REAL TYPE" for months.
//
//  So the rule these encode is: a style is only real if it is different from the
//  other styles in a way a test can see. Anything that can fall back silently
//  gets a test that fails loudly instead.
//

import Testing
import Foundation
import SwiftUI
import UIKit
@testable import PPSRVINCheckV2

// MARK: - The faces

struct NotchTypefaceTests {
    /// The failure that started all of this: the files were simply not there.
    @Test func everyBundledFaceIsActuallyInTheApp() {
        #expect(
            NotchTypeface.missingFaces.isEmpty,
            "these faces did not load: \(NotchTypeface.missingFaces.joined(separator: ", "))"
        )
    }

    /// Each style that claims a bundled face resolves to one.
    ///
    /// Asked per style rather than in aggregate, so a failure names the style a
    /// user would see rather than a PostScript name they would not.
    @Test func everyStyleClaimingRealLetteringHasIt() {
        for style in NotchStyle.allCases where style.usesBundledFace {
            let face = style.bundledFace
            #expect(face != nil, "\(style.displayName) claims real lettering with no face")
            if let face {
                #expect(
                    NotchTypeface.isAvailable(face),
                    "\(style.displayName) claims \(face.postScriptName), which did not load"
                )
            }
        }
    }

    /// No two styles are set in the same lettering.
    ///
    /// A fifth style copying an existing face is not automatically wrong, but it
    /// should be a decision somebody makes rather than a line somebody pasted.
    @Test func noTwoStylesShareAFace() {
        let names = NotchStyle.allCases.compactMap { $0.bundledFace?.postScriptName }
        #expect(Set(names).count == names.count, "two styles are set in the same face: \(names)")
    }

    /// The measured constants match what the font itself reports.
    ///
    /// This is the check that keeps the size rule honest. Every size in the notch
    /// is arithmetic against `digitAdvance` and `lineHeight`; if those drift from
    /// the actual file — someone swaps the font, or re-subsets it at a different
    /// weight — every look silently mis-sizes and nothing else notices.
    @Test func measuredMetricsMatchTheFontFiles() {
        for face in NotchTypeface.all {
            guard let measured = NotchTypeface.measured(face) else {
                Issue.record("\(face.postScriptName) did not load, so it could not be measured")
                continue
            }
            #expect(
                abs(measured.digitAdvance - face.digitAdvance) < 0.02,
                "\(face.postScriptName) figure advance is \(measured.digitAdvance), not \(face.digitAdvance)"
            )
            #expect(
                abs(measured.capHeight - face.capHeight) < 0.03,
                "\(face.postScriptName) cap height is \(measured.capHeight), not \(face.capHeight)"
            )
            #expect(
                abs(measured.lineHeight - face.lineHeight) < 0.05,
                "\(face.postScriptName) line height is \(measured.lineHeight), not \(face.lineHeight)"
            )
        }
    }

    /// Every figure in every bundled face advances the same width.
    ///
    /// The whole measurement model is "characters times one advance". Oswald's
    /// figures were proportional — 0.384 to 0.543 em — and were made tabular in
    /// the font file rather than approximated around. If a future font swap
    /// brings proportional figures back, every card number measurement becomes an
    /// estimate and this is where that shows up.
    @Test func figuresAreTabularInEveryBundledFace() {
        for face in NotchTypeface.all {
            guard let font = UIFont(name: face.postScriptName, size: 100) else {
                Issue.record("\(face.postScriptName) did not load")
                continue
            }
            let widths = Set(
                "0123456789".map { character in
                    ((String(character) as NSString).size(withAttributes: [.font: font]).width * 100).rounded()
                }
            )
            #expect(widths.count == 1, "\(face.postScriptName) has \(widths.count) different figure widths")
        }
    }
}

// MARK: - Every style answers every surface

struct NotchStyleCoverageTests {
    /// Every style has a palette whose colours are genuinely its own.
    @Test func noTwoStylesLookAlike() {
        let canvases = NotchStyle.allCases.map { $0.palette.canvas.description }
        #expect(Set(canvases).count == canvases.count, "two styles share a canvas colour")

        let accents = NotchStyle.allCases.map { $0.palette.accent.description }
        #expect(Set(accents).count == accents.count, "two styles share an accent colour")
    }

    /// Every style answers every keyline the system can ask it for.
    ///
    /// The keyline is drawn by the system around the collapsed island, and a style
    /// that returned the same colour for every phase would be telling the user
    /// nothing while looking deliberate.
    @Test func everyStyleAnswersEveryPhaseAndStage() {
        for style in NotchStyle.allCases {
            let look = NotchLook(style: style, preferences: .default)
            let phases = RunActivityAttributes.Phase.allCases.map { look.keyline(for: $0).description }
            #expect(Set(phases).count > 1, "\(style.displayName) draws every run phase the same colour")

            let stages = ScreenCheckActivityAttributes.Stage.allCases.map { look.keyline(for: $0).description }
            #expect(Set(stages).count > 1, "\(style.displayName) draws every check stage the same colour")

            #expect(
                look.standbyKeyline(isLive: true).description != look.standbyKeyline(isLive: false).description,
                "\(style.displayName) cannot tell a live standby pill from a parked one"
            )
        }
    }

    /// Every accent reaches the paint, in every style.
    ///
    /// An accent that resolves to the same palette as the signature one is a
    /// colour chip that does nothing — which is exactly what a decorative setting
    /// looks like from the outside.
    @Test func everyAccentChangesEveryStyle() {
        for style in NotchStyle.allCases {
            let signature = style.palette(.signature)
            for accent in NotchAccent.allCases where accent != .signature {
                let painted = style.palette(accent)
                #expect(
                    painted.accent.description != signature.accent.description,
                    "\(accent) does nothing to \(style.displayName)"
                )
            }
        }
    }

    /// Outcome colours are never repainted by an accent.
    ///
    /// Dead and held mean something. Letting a colour chip paint a pass and a
    /// failure the same would make the pill lie for aesthetic reasons.
    @Test func noAccentCanRepaintAVerdict() {
        for style in NotchStyle.allCases {
            let plain = style.palette(.signature)
            for accent in NotchAccent.allCases {
                let painted = style.palette(accent)
                #expect(painted.danger.description == plain.danger.description, "\(accent) repainted danger in \(style.displayName)")
                #expect(painted.warning.description == plain.warning.description, "\(accent) repainted warning in \(style.displayName)")
            }
        }
    }

    /// Every style hands VoiceOver a plain sentence on every card surface.
    @Test func everyStyleSaysTheCardOutLoud() {
        let state = CopiedCardActivityAttributes.ContentState(
            number: "4242424242424242",
            expiry: "09/29",
            code: "123",
            brand: "VISA",
            copiedAt: .now,
            expiresAt: Date().addingTimeInterval(300)
        )
        let spoken = NotchSpeech.copiedCard(state)
        #expect(spoken.contains("4242"), "the spoken card does not contain the number")
        #expect(spoken.contains("09"), "the spoken card does not contain the expiry")
        #expect(spoken.contains("123"), "the spoken card does not contain the security code")
    }
}

// MARK: - The size rule, per face

struct NotchPerFaceSizingTests {
    /// Restores whatever style was set, so a test cannot leave the app restyled.
    private func withStyle(_ style: NotchStyle, _ body: () -> Void) {
        let previous = NotchStylePreference.current
        NotchStylePreference.set(style)
        body()
        NotchStylePreference.set(previous)
    }

    /// The planner measures against the face that will actually be drawn.
    ///
    /// The bug this replaces: a fixed 0.6 advance for every style, while Terminal's
    /// figures are 0.4 — so Terminal was sized as though its digits were half again
    /// as wide as they are, and drew a third smaller than it could have.
    @Test func theSizeRuleFollowsTheFace() {
        for style in NotchStyle.allCases {
            withStyle(style) {
                #expect(
                    NotchCardFitPlanner.digitAdvance == style.face.digitAdvance,
                    "\(style.displayName) is measured against the wrong figure width"
                )
                #expect(
                    NotchCardFitPlanner.lineAdvance == style.face.lineHeight,
                    "\(style.displayName) is measured against the wrong line height"
                )
            }
        }
    }

    /// Departures genuinely puts the most ink on the strip.
    ///
    /// The claim the style is sold on, checked rather than asserted in a blurb —
    /// and the first version of this test got it wrong in a way worth keeping a
    /// note of. It compared *point sizes*, by which Terminal wins: VT320 figures
    /// advance at 0.4 em against the board face's 0.543, so Terminal reaches a
    /// larger number. But a 16-point VT320 capital is visibly smaller than a
    /// 16-point board capital, because its cap fills 0.56 of the em against 0.81.
    /// Point size is not comparable across faces. Cap ink is.
    ///
    /// Measured both ways here, so the true fact and the misleading one are both
    /// pinned and nobody re-derives the wrong conclusion later.
    @Test func departuresPutsTheMostInkOnTheStrip() {
        var ink: [NotchStyle: CGFloat] = [:]
        var points: [NotchStyle: CGFloat] = [:]

        for style in NotchStyle.allCases {
            withStyle(style) {
                let point = NotchCardFitPlanner.size(forCharacters: 19, ceiling: .greatestFiniteMagnitude)
                points[style] = point
                ink[style] = point * style.face.capHeight
            }
        }

        let largestInk = ink.max { $0.value < $1.value }?.key
        #expect(largestInk == .departures, "\(largestInk?.displayName ?? "nothing") draws more ink than Departures")

        // The fact that misled the first version of this test.
        #expect(
            (points[.terminal] ?? 0) > (points[.departures] ?? 0),
            "Terminal should still reach the larger point size, even drawing less ink"
        )
    }

    /// No face is left with a line box too generous for a 33-point strip.
    ///
    /// The board face shipped at 1.482 em of line height against a 0.81 cap, which
    /// made the narrowest-figured face come out *smallest* in every stacked look —
    /// the exact opposite of why it was chosen. Its box was tightened in the font
    /// file; this is what stops a future font swap quietly undoing that.
    @Test func noFaceWastesTheHeightOfTheStrip() {
        for face in NotchTypeface.all {
            #expect(
                face.lineHeight < face.capHeight * 1.7,
                "\(face.postScriptName) spends \(face.lineHeight) em on a \(face.capHeight) em cap, which will shrink every stacked look"
            )
        }
    }

    /// Stacked looks follow the same ordering as single-line ones.
    ///
    /// Width-bound and height-bound looks are sized by different constraints, so a
    /// style can win one and lose the other. Departures is sold as the biggest
    /// card, unqualified, so it has to hold in both.
    @Test func departuresLeadsInHeightBoundLooksToo() {
        var ink: [NotchStyle: CGFloat] = [:]
        for style in NotchStyle.allCases {
            withStyle(style) {
                let point = NotchCardFitPlanner.size(forCharacters: 4, lines: 2, ceiling: .greatestFiniteMagnitude)
                ink[style] = point * style.face.capHeight
            }
        }
        let largest = ink.max { $0.value < $1.value }?.key
        #expect(largest == .departures, "\(largest?.displayName ?? "nothing") draws more ink than Departures in a stacked look")
    }

    /// Every look still fits its strip in every style.
    ///
    /// The whole point of measuring per face is that the answer differs per style.
    /// So the fitting check has to be run per style too, or three of the four are
    /// only ever checked against a face they are not set in.
    @Test func everyLookFitsInEveryStyle() {
        let state = CopiedCardActivityAttributes.ContentState(
            number: "4242424242424242",
            expiry: "09/29",
            code: "123",
            brand: "VISA",
            copiedAt: .now,
            expiresAt: Date().addingTimeInterval(300),
            frame: 0
        )

        for style in NotchStyle.allCases {
            withStyle(style) {
                for fit in NotchCardFit.allCases {
                    let plan = state.sliverPlan(fit: fit)
                    #expect(
                        !NotchCardFitPlanner.overflows(plan),
                        "\(fit.label) overflows the sliver in \(style.displayName)"
                    )
                }
            }
        }
    }

    /// Asking for a look other than the saved one does not change the saved one.
    ///
    /// The gallery draws every look through the real pill. If that override leaked
    /// into storage, scrolling the gallery would silently restyle the notch.
    @Test func previewingALookLeavesTheSavedOneAlone() {
        let saved = NotchPreferencesStore.current.cardFit
        let state = CopiedCardActivityAttributes.ContentState(
            number: "4242424242424242",
            expiry: "09/29",
            code: "123",
            brand: "VISA",
            copiedAt: .now,
            expiresAt: Date().addingTimeInterval(300),
            frame: 0
        )

        for fit in NotchCardFit.allCases {
            _ = state.sliverPlan(fit: fit)
        }

        #expect(NotchPreferencesStore.current.cardFit == saved, "previewing a look changed the saved one")
    }
}

// MARK: - Restyling a pill that is already up

struct NotchRestyleTests {
    /// Every pill carries the field that makes a restyle possible.
    ///
    /// ActivityKit discards an update whose content state equals the one it holds,
    /// so the only thing that makes a re-render happen is a field that changes.
    /// The copied-card pill was left out of the refresh loop entirely, which made
    /// it the one pill that could not be restyled while it was up — and it is the
    /// pill most likely to be up while someone is trying styles.
    ///
    /// Checked by mutating the field and asserting the states stop being equal,
    /// which is precisely what ActivityKit compares.
    @Test func bumpingTheRevisionMakesEveryPillRedraw() {
        var run = RunActivityAttributes.ContentState(
            completed: 4, total: 10, passed: 3, dead: 1, requeued: 0,
            phase: .running, settledAt: nil
        )
        let runBefore = run
        run.revision = (run.revision ?? 0) + 1
        #expect(run != runBefore, "the run pill cannot be restyled while it is up")

        var check = ScreenCheckActivityAttributes.ContentState(
            stage: .submitting, tier: .document,
            cardLabel: "VISA 4242424242424242", detail: "", settledAt: nil
        )
        let checkBefore = check
        check.revision = (check.revision ?? 0) + 1
        #expect(check != checkBefore, "the check pill cannot be restyled while it is up")

        var standby = StandbyActivityAttributes.ContentState(
            workingCount: 3,
            newestLine: "4242424242424242|09|29|123",
            isLive: true,
            updatedAt: .now
        )
        let standbyBefore = standby
        standby.revision = (standby.revision ?? 0) + 1
        #expect(standby != standbyBefore, "the standby pill cannot be restyled while it is up")

        var card = CopiedCardActivityAttributes.ContentState(
            number: "4242424242424242",
            expiry: "09/29",
            code: "123",
            brand: "VISA",
            copiedAt: .now,
            expiresAt: Date().addingTimeInterval(300)
        )
        let cardBefore = card
        card.revision = (card.revision ?? 0) + 1
        #expect(card != cardBefore, "the copied-card pill cannot be restyled while it is up")
    }

    /// The token actually moves, so two consecutive restyles are not identical.
    @Test func eachRestyleProducesANewToken() {
        let first = NotchRedraw.bump()
        let second = NotchRedraw.bump()
        #expect(first != second, "two restyles in a row produce the same token, so the second is discarded")
    }
}

// MARK: - The look travels inside the pill

/// The fix for pills that ignored every setting.
///
/// The widget extension could not be relied on to read the App Group, so every
/// pill drew in Signal with the default fit whatever the user chose. The look is
/// now carried inside each activity's own content state. These pin the three
/// things that make that work: the look is built from the user's settings, every
/// pill has somewhere to carry it, and a payload written by a build that knew
/// nothing about it still decodes.
struct NotchLookTests {
    private var preferences: NotchPreferences {
        var preferences = NotchPreferences.default
        preferences.cardFit = .microList
        preferences.cardStyling.labels = true
        preferences.cardStyling.scale = 1.3
        preferences.showsElapsed = false
        preferences.linger = .long
        return preferences.setting(.amber, for: .terminal)
    }

    /// Everything the user can change reaches the look, and the accent is the
    /// one chosen for *that* style rather than whichever was set last.
    @Test func theLookCarriesEverySetting() {
        let terminal = NotchLook(style: .terminal, preferences: preferences)
        #expect(terminal.style == .terminal)
        #expect(terminal.accent == .amber)
        #expect(terminal.cardFit == .microList)
        #expect(terminal.cardStyling.labels)
        #expect(abs(terminal.cardStyling.scale - 1.3) < 0.001)
        #expect(!terminal.showsElapsed)
        #expect(terminal.linger == .long)

        let signal = NotchLook(style: .signal, preferences: preferences)
        #expect(signal.accent == .signature, "an accent chosen for Terminal leaked into Signal")
    }

    /// The palette a pill draws with is the accented one, worked out from the
    /// look alone — no read of shared storage anywhere in the chain.
    @Test func thePaletteFollowsTheCarriedAccent() {
        let plain = NotchLook(style: .terminal, preferences: .default)
        let amber = NotchLook(style: .terminal, preferences: preferences)
        #expect(plain.palette.accent.description != amber.palette.accent.description)
        #expect(amber.palette.accent.description == NotchStyle.terminal.palette(.amber).accent.description)
        #expect(amber.face.postScriptName == NotchTypeface.terminal.postScriptName)
    }

    /// Every pill has a field to carry the look, and setting it changes the state
    /// — which is precisely what ActivityKit compares before it redraws.
    @Test func everyPillCarriesTheLook() {
        let look = NotchLook(style: .departures, preferences: preferences)

        var run = RunActivityAttributes.ContentState(
            completed: 4, total: 10, passed: 3, dead: 1, requeued: 0,
            phase: .running, settledAt: nil
        )
        let runBefore = run
        run.look = look
        #expect(run != runBefore)
        #expect(run.resolvedLook == look)

        var check = ScreenCheckActivityAttributes.ContentState(
            stage: .submitting, tier: .document,
            cardLabel: "VISA 4242424242424242", detail: "", settledAt: nil
        )
        let checkBefore = check
        check.look = look
        #expect(check != checkBefore)
        #expect(check.resolvedLook == look)

        var standby = StandbyActivityAttributes.ContentState(
            workingCount: 3,
            newestLine: "4242424242424242|09|29|123",
            isLive: true,
            updatedAt: .now
        )
        let standbyBefore = standby
        standby.look = look
        #expect(standby != standbyBefore)
        #expect(standby.resolvedLook == look)

        var card = CopiedCardActivityAttributes.ContentState(
            number: "4242424242424242",
            expiry: "09/29",
            code: "123",
            brand: "VISA",
            copiedAt: .now,
            expiresAt: Date().addingTimeInterval(300)
        )
        let cardBefore = card
        card.look = look
        #expect(card != cardBefore)
        #expect(card.resolvedLook == look)
    }

    /// A payload from a build that knew nothing about the look still decodes,
    /// and lands on the fallback rather than failing the whole pill.
    @Test func aPayloadWithoutALookStillDecodes() throws {
        let json = """
        {"number":"4242424242424242","expiry":"09/29","code":"123","brand":"VISA",
         "copiedAt":0,"expiresAt":300,"revision":3,"frame":1}
        """
        let state = try JSONDecoder().decode(
            CopiedCardActivityAttributes.ContentState.self,
            from: Data(json.utf8)
        )
        #expect(state.look == nil)
        #expect(state.book == nil)
        #expect(state.carriedBook.isEmpty)
    }

    /// A look written by a future build with more fields, or an older one with
    /// fewer, decodes to sensible defaults rather than throwing.
    @Test func aPartialLookDecodesToDefaults() throws {
        let json = """
        {"style":"vitals","accent":"rose"}
        """
        let look = try JSONDecoder().decode(NotchLook.self, from: Data(json.utf8))
        #expect(look.style == .vitals)
        #expect(look.accent == .rose)
        #expect(look.cardFit == NotchLook.fallback.cardFit)
        #expect(look.showsTallies == NotchLook.fallback.showsTallies)
    }

    /// The look survives a round trip through the encoder, byte for byte in meaning.
    @Test func theLookRoundTrips() throws {
        let look = NotchLook(style: .terminal, preferences: preferences)
        let data = try JSONEncoder().encode(look)
        let decoded = try JSONDecoder().decode(NotchLook.self, from: data)
        #expect(decoded == look)
    }

    /// The plan a pill draws is measured against the face in its own look, not
    /// against whatever style shared storage happens to name.
    @Test func theSliverPlanMeasuresAgainstTheCarriedFace() {
        let state = CopiedCardActivityAttributes.ContentState(
            number: "4242424242424242",
            expiry: "09/29",
            code: "123",
            brand: "VISA",
            copiedAt: .now,
            expiresAt: Date().addingTimeInterval(300),
            frame: 0
        )
        let terminal = state.sliverPlan(look: NotchLook(style: .terminal, preferences: .default), fit: .grouped)
        let departures = state.sliverPlan(look: NotchLook(style: .departures, preferences: .default), fit: .grouped)
        // Terminal's figures are 0.4 em against the board face's 0.543, so the same
        // look reaches a larger point size in Terminal. Equal sizes would mean
        // both were measured against one face, which is the bug this replaces.
        #expect(terminal.fontSize > departures.fontSize)

        // And a book carried with the pill is what the dense looks draw from.
        var withBook = state
        withBook.book = [
            NotchCardNote(number: "4242424242424242", expiry: "09/29", code: "123", brand: "Visa", isWorking: true),
            NotchCardNote(number: "5555555555554444", expiry: "07/26", code: "720", brand: "Mastercard"),
        ]
        let plan = withBook.sliverPlan(look: NotchLook(style: .signal, preferences: .default), fit: .microList)
        if case .stack(let lines) = plan.leading {
            #expect(lines.contains { $0.text.contains("5555") }, "the carried book did not reach the micro list")
        } else {
            Issue.record("micro list did not produce a stacked leading sliver")
        }
    }
}

/// The note the pill drawer leaves behind when it draws.
struct NotchDrawHeartbeatTests {
    @Test func aDrawIsRecordedAndReadBack() {
        NotchDrawHeartbeat.clear()
        let look = NotchLook(style: .vitals, preferences: .default)
        let now = Date()
        #expect(NotchDrawHeartbeat.record(look, pill: "copied-card", carriedLook: true, now: now))

        let last = NotchDrawHeartbeat.last
        #expect(last?.style == .vitals)
        #expect(last?.pill == "copied-card")
        #expect(last?.carriedLook == true)

        // The same pill in the same style a moment later is not written again.
        #expect(!NotchDrawHeartbeat.record(look, pill: "copied-card", carriedLook: true, now: now.addingTimeInterval(0.5)))
        // A different pill is.
        #expect(NotchDrawHeartbeat.record(look, pill: "run", carriedLook: true, now: now.addingTimeInterval(0.5)))
        NotchDrawHeartbeat.clear()
        #expect(NotchDrawHeartbeat.last == nil)
    }
}
