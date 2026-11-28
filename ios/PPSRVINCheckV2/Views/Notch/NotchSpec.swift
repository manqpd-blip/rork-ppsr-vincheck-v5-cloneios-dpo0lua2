import SwiftUI

/// The measured size of every surface a Live Activity is drawn on.
///
/// These are not guesses and they are not Apple's — there is no consolidated
/// numeric table in the Human Interface Guidelines, which is precisely why this
/// file exists. They come from published measurements of the shipping island,
/// cross-checked against two independent sources, and where those sources
/// disagree the smaller figure wins. Every number carries its provenance in a
/// comment so the next person can tell a measurement from an assumption.
///
/// Compiled into the widget extension as well: the process that actually draws
/// the pills has to reach the same answers as the app's own preview, or the
/// preview stops being one.
nonisolated enum NotchMetrics {
    // MARK: - The expanded island

    /// The point past which the system clips the expanded island, silently.
    ///
    /// Nothing is logged and nothing is warned; the bottom of the view simply is
    /// not drawn. Sources disagree here — one measures 160, another gives 144 as
    /// a hard maximum with 160 as the point where the Lock Screen presentation
    /// starts truncating.
    static let expandedSystemCeiling: CGFloat = 160

    /// What this app actually builds to.
    ///
    /// Ten points under the smaller of the two published figures. A pill that is
    /// slightly short looks considered; a pill missing its bottom row looks
    /// broken, and the failure is invisible until someone long-presses it on the
    /// one device that clips.
    static let expandedCeiling: CGFloat = 150

    /// Usable width of the expanded island on the narrower Pro.
    ///
    /// 371 on a Pro, 408 on a Max. Designing to the wider one puts the narrow
    /// device permanently in a scaled-down fallback, so the smaller figure is the
    /// only one worth holding.
    static let expandedWidth: CGFloat = 371

    /// Roughly what each of the two top regions gets, either side of the camera.
    ///
    /// The camera sits between them, so neither leading nor trailing has anything
    /// like the full width. Long content belongs in the bottom strip, which is the
    /// only region that spans the whole island.
    static let expandedRegionWidth: CGFloat = 130

    // MARK: - The collapsed island

    /// Overall width of the collapsed island including the cutout, narrower Pro.
    static let collapsedWidth: CGFloat = 230

    /// What the camera and sensor cutout itself occupies.
    static let cutoutWidth: CGFloat = 126

    /// What is left for one compact sliver once the cutout is taken out.
    ///
    /// `(230 - 126) / 2 = 52`, held at 50 for the hairline the system draws. This
    /// is the number people get wrong: it is about five to seven characters at a
    /// readable size, not a place a card number goes.
    static let compactSliverWidth: CGFloat = 50

    /// Height of the collapsed island. Nothing taller renders.
    static let compactHeight: CGFloat = 37

    /// The dot shown when a second activity is sharing the island.
    ///
    /// Circular, so this is a diameter and content has to fit a circle inscribed
    /// in it — appreciably less than 36 points of usable width.
    static let minimalDiameter: CGFloat = 36.67

    // MARK: - The Lock Screen

    /// Ceiling for the Lock Screen banner. Full screen width, same height limit.
    ///
    /// Not optional: every Live Activity has a Lock Screen presentation whether
    /// its author wants one or not. A pill designed only for the island still
    /// appears here, which is why this app decides deliberately what it shows.
    static let lockScreenCeiling: CGFloat = 160

    /// Usable width of the Lock Screen banner on the narrowest phone this runs on.
    ///
    /// The system inlays the banner from both screen edges. 393 points of screen on
    /// the narrower Pro, less about sixteen a side, held at 355 for the hairline and
    /// the rounding. Like `expandedWidth`, the narrow device is the one worth
    /// designing to: sizing to a Max would leave the Pro silently shrinking
    /// everything to catch up.
    static let lockScreenWidth: CGFloat = 355

    // MARK: - What the copied card actually gets

    /// Points the copied-card plate leaves for the number itself.
    ///
    /// The number is the reason that pill exists, so it is sized against the room it
    /// genuinely has rather than against a constant somebody typed. Both figures are
    /// the surface's own width less what the layout spends before the digits start:
    /// the stage inset, the plate's padding, the well's own padding, and on the
    /// island the two code chips standing beside it.
    static func cardNumberWidth(for slot: NotchSlot) -> CGFloat {
        switch slot {
        case .lockScreen:
            // 16 of plate padding a side, then 10 of well padding a side.
            return lockScreenWidth - 32 - 20
        case .expandedBottom, .expandedLeading, .expandedTrailing:
            // 20 a side of stage inset, two 44-point code chips with 8-point gaps,
            // then the well's own 10 a side.
            return expandedWidth - 40 - 88 - 16 - 20
        case .compactLeading, .compactTrailing:
            return compactSliverWidth
        case .minimal:
            return minimalDiameter
        }
    }

    /// Points a code chip beside the number gets for its value.
    ///
    /// The same on every surface: a chip holds `MM/YY` or a security code, neither
    /// of which grows, so there is nothing to be gained by giving one surface larger
    /// ones than another.
    static let cardFieldWidth: CGFloat = 44
}

/// What one slot will hold before it stops being readable.
///
/// Characters rather than points because everything on these pills is type, and a
/// point budget is not something anyone can check a string against while writing
/// it. The counts assume the slot's own font size below.
nonisolated struct NotchBudget: Sendable {
    /// Widest the content may be. `nil` means the full width of the screen.
    let width: CGFloat?
    /// Tallest the content may be before the system starts clipping.
    let height: CGFloat
    /// How many characters fit on one line at `smallestFont`.
    let characters: Int
    /// How many lines of text the slot will hold.
    let lines: Int
    /// The smallest size type may be set at here and still be read at arm's length.
    let smallestFont: CGFloat
    /// How far a label may shrink itself before it should be shortened instead.
    let minimumScale: Double

    /// Total characters the slot holds across all its lines.
    var totalCharacters: Int { characters * lines }
}

/// The size contract every pill in this app is built against.
///
/// The point of writing it down as code rather than prose: a budget in a document
/// is checked once, by the person who wrote it, on the day it was written. A
/// budget with a `fits` function next to it is checked by the test suite on every
/// build, and the pills that break it say so by name.
nonisolated enum NotchSpec {
    static func budget(for slot: NotchSlot) -> NotchBudget {
        switch slot {
        case .lockScreen:
            // Full screen width, so the constraint here is vertical. Four lines at
            // a comfortable size is what fits under the ceiling once the system's
            // own padding and the app name row are taken out.
            return NotchBudget(
                width: nil,
                height: NotchMetrics.lockScreenCeiling,
                characters: 42,
                lines: 4,
                smallestFont: 11,
                minimumScale: 0.7
            )

        case .expandedLeading, .expandedTrailing:
            // Half the island minus the camera. Two short lines, or one and a
            // badge. Anything longer belongs in the bottom strip.
            return NotchBudget(
                width: NotchMetrics.expandedRegionWidth,
                height: 44,
                characters: 16,
                lines: 2,
                smallestFont: 10,
                minimumScale: 0.65
            )

        case .expandedBottom:
            // The only region that spans the whole island, and therefore the only
            // place a full card line fits. What is left of the 150pt ceiling once
            // the top regions have taken their 44.
            return NotchBudget(
                width: NotchMetrics.expandedWidth,
                height: NotchMetrics.expandedCeiling - 44,
                characters: 34,
                lines: 3,
                smallestFont: 10,
                minimumScale: 0.6
            )

        case .compactLeading, .compactTrailing:
            return NotchBudget(
                width: NotchMetrics.compactSliverWidth,
                height: NotchMetrics.compactHeight,
                characters: 7,
                lines: 1,
                smallestFont: 11,
                minimumScale: 0.6
            )

        case .minimal:
            // A circle, so the usable width is the inscribed square, not the
            // diameter. Two characters is the honest maximum; one is better.
            return NotchBudget(
                width: NotchMetrics.minimalDiameter,
                height: NotchMetrics.minimalDiameter,
                characters: 2,
                lines: 1,
                smallestFont: 13,
                minimumScale: 0.6
            )
        }
    }

    /// True when a string will render in a slot without being cut off.
    static func fits(_ text: String, in slot: NotchSlot) -> Bool {
        text.count <= budget(for: slot).totalCharacters
    }

    /// A string cut down to what the slot will actually hold.
    ///
    /// Truncation is a last resort and a bug when it fires — the caller should be
    /// choosing shorter wording for tight slots, not handing over a sentence and
    /// hoping. It exists so that content coming from outside the app (a brand word
    /// from an unrecognised issuer, an error the system worded) can never push a
    /// pill past its ceiling.
    static func clamp(_ text: String, to slot: NotchSlot) -> String {
        let limit = budget(for: slot).totalCharacters
        guard text.count > limit, limit > 1 else { return text }
        return String(text.prefix(limit - 1)) + "\u{2026}"
    }
}

// MARK: - Applying the budget

extension View {
    /// Holds a view to its slot's budget.
    ///
    /// Deliberately built from `lineLimit`, `minimumScaleFactor` and a fixed
    /// `frame` rather than anything that measures the available room. A
    /// `GeometryReader` anywhere inside a Live Activity collapses the entire pill
    /// to 64pt — a long-standing WidgetKit bug — so the one tool that would make
    /// this easy is the one tool that cannot be used. Fixed proportions only.
    ///
    /// The height is applied as a maximum on the roomy slots and left alone on the
    /// tight ones, where the system's own frame is already the constraint and
    /// adding another only fights it.
    func notchBudget(_ slot: NotchSlot) -> some View {
        let budget = NotchSpec.budget(for: slot)
        return self
            .lineLimit(budget.lines)
            .minimumScaleFactor(budget.minimumScale)
            .frame(maxWidth: budget.width, maxHeight: slot.isTight ? nil : budget.height)
    }

    /// The same, for a single line of type in a tight slot.
    ///
    /// Separated because the slivers and the dot want one line that shrinks, never
    /// a second line that wraps — a wrapped compact sliver is how a pill ends up
    /// two points taller than the island and gets clipped on both edges.
    func notchTightBudget(_ slot: NotchSlot) -> some View {
        let budget = NotchSpec.budget(for: slot)
        return self
            .lineLimit(1)
            .minimumScaleFactor(budget.minimumScale)
            .frame(maxWidth: budget.width)
    }
}
