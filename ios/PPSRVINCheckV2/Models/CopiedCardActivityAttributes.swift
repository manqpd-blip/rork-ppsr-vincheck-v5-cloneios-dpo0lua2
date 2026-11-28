import ActivityKit
import Foundation

/// The Live Activity payload for the card that is currently on the clipboard.
///
/// Its own activity type rather than a mode of the standby pill, because the two
/// answer different questions and have to be able to sit on screen together: the
/// standby pill is about the pile of cards waiting, this one is about the single
/// card in your hand right now.
///
/// **On carrying a full card number.** It carries one, on every surface,
/// including the Lock Screen. This used to be split — full digits in the island,
/// a masked form on the Lock Screen — and the split has been removed at the
/// user's explicit instruction. The purpose of this pill is to put a card where
/// it can be read and typed without unlocking the phone, and a Lock Screen that
/// hides the number is a Lock Screen that fails at the one job it has.
///
/// VoiceOver says it too. Withholding the digits from the ear while showing them
/// to the eye made this pill useless to the people who most need a card handed to
/// them, so the spoken label now reads the number in groups.
///
/// The digits land in the system's own copy of the activity, which is the
/// unavoidable cost of showing them at all. The five-minute expiry is what keeps
/// that window short.
nonisolated struct CopiedCardActivityAttributes: ActivityAttributes, Sendable {
    nonisolated struct ContentState: Codable, Hashable, Sendable {
        /// The card number, digits only.
        var number: String
        /// Always `MM/YY`.
        var expiry: String
        /// The security code.
        var code: String
        /// The brand word, worked out from the leading digits before anything is hidden.
        var brand: String
        /// When the copy happened.
        var copiedAt: Date
        /// When the pill takes itself down.
        var expiresAt: Date

        /// Changes whenever the look of the pill changes; never drawn.
        ///
        /// See `RunActivityAttributes.ContentState.revision`. ActivityKit refuses
        /// to re-render a state equal to the one it already holds, so without this
        /// a style change would leave the pill in its old clothes.
        var revision: Int?

        /// Which frame the moving fits are showing.
        ///
        /// Ticker, Flip and Quads say what they say over time, and a Live Activity
        /// cannot drive its own animation — the widget process is woken to render
        /// one frame and then suspended. So the *app* advances this while it is in
        /// the foreground and the pill redraws. With the app closed the number
        /// stops moving and the fit holds on a readable frame, which is the honest
        /// limit of what iOS allows and is said plainly in the picker.
        var frame: Int?

        /// The whole look this pill is to be drawn in.
        ///
        /// Carried in the payload rather than read from shared storage at draw
        /// time — see `NotchLook` for why the read was coming back empty in the
        /// process that draws. Optional so a pill raised by an older build still
        /// decodes; a missing look falls back to whatever shared storage says.
        var look: NotchLook?

        /// The other cards, for the four looks that show more than the one copied.
        ///
        /// Sent along only when `look.cardFit` reads the book, and `nil` otherwise,
        /// so a pill that has no use for six cards does not carry them. Six cards
        /// with their billing lines is well inside ActivityKit's payload budget.
        var book: [NotchCardNote]?

        // MARK: - Grouping

        /// The number in groups of four.
        ///
        /// Grouped because this is meant to be typed into a form by a human reading
        /// it off the screen, and sixteen unbroken digits is the shape that gets
        /// mistyped. Fours for every brand, Amex included: this used to give Amex
        /// its printed 4-6-5, and a number that regroups itself between the card
        /// page and the pill is harder to read back than one grouped consistently.
        /// See `CardDigits.grouped`.
        var groupedNumber: String {
            CardDigits.grouped(number)
        }

        // MARK: - Per-slot content

        /// The number as this slot draws it.
        ///
        /// Every slot gets the real thing now, grouped the way it is printed on
        /// the card. Kept as a function rather than collapsed into `groupedNumber`
        /// at all twenty-one call sites because it is the one seam where a future
        /// per-surface decision would belong, and because the three style files
        /// already speak this language.
        func number(for slot: NotchSlot) -> String {
            groupedNumber
        }

        /// The security code as this slot draws it.
        func code(for slot: NotchSlot) -> String {
            code
        }

        // MARK: - Which look to draw

        /// The look to draw this pill in: the one it carries, else shared storage.
        ///
        /// The fallback is for payloads written by a build that did not carry a
        /// look, and for a pill raised from a process that could only guess. In
        /// both cases the app corrects it on its next foreground.
        var resolvedLook: NotchLook { look ?? .stored }

        /// The cards the dense looks may draw: the ones carried, else none.
        ///
        /// No read of shared storage here on purpose. The book is written by the
        /// app and sent with the pill; a pill that arrived without one draws the
        /// copied card alone, which every book-reading look is built to do.
        var carriedBook: [NotchCardNote] { book ?? [] }

        // MARK: - The collapsed island

        /// What the two slivers show, for the fit in the carried look.
        ///
        /// Kept for the app's own screens and tests. Anything drawing a real pill
        /// passes its look explicitly through `sliverPlan(look:fit:)`, because the
        /// look the dispatcher resolved has to win over whatever the state holds.
        var sliverPlan: NotchSliverPlan { sliverPlan(look: resolvedLook, fit: nil) }

        /// The same, for a look other than the carried one.
        func sliverPlan(fit override: NotchCardFit?) -> NotchSliverPlan {
            sliverPlan(look: resolvedLook, fit: override)
        }

        /// What the two slivers show, in a given look, for a given fit.
        ///
        /// Everything the planner needs comes from the look that was handed in:
        /// the fit, the layered effects, the type size and the face the sizes are
        /// measured against. Nothing is read from shared storage, so the process
        /// drawing this pill and the process the user changed the settings in no
        /// longer have to be able to see each other.
        ///
        /// - Parameter override: A fit other than the look's own. Only the gallery
        ///   passes one, so a screen showing every look can draw them through the
        ///   real pill rather than through a second rendering path.
        func sliverPlan(look: NotchLook, fit override: NotchCardFit? = nil) -> NotchSliverPlan {
            let fit = override ?? look.cardFit
            return NotchCardFitPlanner.plan(
                fit: fit,
                number: number,
                expiry: expiry,
                code: code,
                frame: frame ?? 0,
                styling: look.cardStyling,
                // Only the four looks that show more than this card get the book,
                // and only the book that came with the pill.
                book: fit.readsCardBook ? carriedBook : [],
                face: look.face
            )
        }

        // MARK: - The big surfaces

        /// A fixed point size on a big surface, moved by the second size slider.
        ///
        /// The opened island, the Lock Screen card and the circle were all fixed
        /// sizes until now: the size control the picker offered only ever reached the
        /// two slivers, so a user who dragged it and then held the island open saw
        /// nothing move.
        func panelPoint(_ size: CGFloat, look: NotchLook) -> CGFloat {
            look.cardStyling.panelPoint(size)
        }

        /// The size the number is drawn at on a big surface.
        ///
        /// Measured rather than chosen. The three style files each used to set this
        /// to a flat nineteen points, which on the Lock Screen is about two thirds of
        /// the room the digits actually have — on the one surface whose entire job is
        /// letting somebody read a card back without unlocking the phone.
        ///
        /// Asked of the state rather than worked out in each style file so the four
        /// skins cannot drift apart, and so the rule has one implementation on the
        /// big surfaces just as `NotchCardFitPlanner.maximised` has one on the
        /// slivers. Measured against the look's own face, because a Terminal digit
        /// and a board digit are not the same width.
        func numberPoint(for slot: NotchSlot, look: NotchLook) -> CGFloat {
            look.cardStyling.panelPoint(
                forCharacters: number(for: slot).count,
                width: NotchMetrics.cardNumberWidth(for: slot),
                face: look.face
            )
        }

        /// The size the expiry and security code chips are drawn at beside it.
        ///
        /// Sized off the wider of the two values so the pair match, and against the
        /// chip's own width rather than the surface's — they stand in their own
        /// boxes, and a chip that touches the edge of the *screen* would have burst
        /// out of the box it is drawn in.
        func fieldPoint(for slot: NotchSlot, look: NotchLook) -> CGFloat {
            look.cardStyling.panelPoint(
                forCharacters: max(expiry.count, code(for: slot).count, 1),
                width: NotchMetrics.cardFieldWidth,
                face: look.face
            )
        }

        /// What the circular presentation shows, for the fit-independent dial.
        ///
        /// Not driven by the chosen fit. The circle is a different surface with a
        /// different constraint, and forcing fifteen sliver fits through a
        /// 24-point square would mean thirteen of them showing nothing legible.
        /// It steps through the card in fours regardless, and rides the same
        /// `frame` the moving fits do.
        func lensStep(look: NotchLook) -> NotchLensStep {
            NotchCardFitPlanner.lensStep(
                number: number,
                expiry: expiry,
                code: code,
                frame: frame ?? 0,
                // One of the three surfaces the new slider took charge of. Bounded
                // harder than the others inside the planner: the system draws this
                // one as a circle and cuts the corners off without a word.
                panelScale: look.cardStyling.clampedPanelScale,
                face: look.face
            )
        }

        // MARK: - Wording

        var headline: String {
            brand.isEmpty ? "Card copied" : "\(brand.capitalized) copied"
        }

        /// Ends up under the digits on the Lock Screen.
        var subheadline: String {
            "Clears itself in five minutes, or when you copy something else"
        }

        /// The last four, safe on any surface, for the tight slots.
        var lastFour: String {
            CardDigits.lastFour(number)
        }

        var hasCard: Bool { !number.isEmpty }
    }

    /// Fixed for the life of the activity.
    var title: String
}
