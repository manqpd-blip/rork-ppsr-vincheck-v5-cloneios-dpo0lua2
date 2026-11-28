import SwiftUI

/// Which presentation of a pill is being drawn.
///
/// A Live Activity is not one view but seven, and every style has to answer all of
/// them. Naming the slots lets each style live in a single type with one branch per
/// presentation, instead of nine loose view structs per pill whose names are the
/// only thing keeping them in step.
nonisolated enum NotchSlot: String, CaseIterable, Sendable {
    /// The banner on the Lock Screen, and the same view in a notification.
    case lockScreen
    /// Top-left of the expanded island.
    case expandedLeading
    /// Top-right of the expanded island.
    case expandedTrailing
    /// The full-width strip under both.
    case expandedBottom
    /// The sliver left of the notch when the island is collapsed.
    case compactLeading
    /// The sliver right of the notch when the island is collapsed.
    case compactTrailing
    /// The single dot shown when another activity shares the island.
    case minimal

    /// True for the two slivers and the dot, which have almost no room.
    var isTight: Bool {
        switch self {
        case .compactLeading, .compactTrailing, .minimal: true
        case .lockScreen, .expandedLeading, .expandedTrailing, .expandedBottom: false
        }
    }
}

// MARK: - Dispatchers

/// The batch run pill, in the look it was handed.
///
/// Every dispatcher takes a whole `NotchLook` rather than a bare style, and every
/// style view below it draws from that look alone — palette, face, fit, sizes and
/// switches. Nothing under a dispatcher reads shared storage, because the process
/// drawing the pill has already been handed everything it needs.
struct RunPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: RunActivityAttributes.ContentState
    let startedAt: Date
    let label: String

    var body: some View {
        switch look.style {
        case .signal:
            SignalRunPill(slot: slot, look: look, state: state, startedAt: startedAt, label: label)
        case .terminal:
            TerminalRunPill(slot: slot, look: look, state: state, startedAt: startedAt, label: label)
        case .vitals:
            VitalsRunPill(slot: slot, look: look, state: state, startedAt: startedAt, label: label)
        case .departures:
            DeparturesRunPill(slot: slot, look: look, state: state, startedAt: startedAt, label: label)
        }
    }
}

/// The one-press screen check pill, in the look it was handed.
struct ScreenCheckPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: ScreenCheckActivityAttributes.ContentState
    let startedAt: Date

    var body: some View {
        switch look.style {
        case .signal:
            SignalScreenCheckPill(slot: slot, look: look, state: state, startedAt: startedAt)
        case .terminal:
            TerminalScreenCheckPill(slot: slot, look: look, state: state, startedAt: startedAt)
        case .vitals:
            VitalsScreenCheckPill(slot: slot, look: look, state: state, startedAt: startedAt)
        case .departures:
            DeparturesScreenCheckPill(slot: slot, look: look, state: state, startedAt: startedAt)
        }
    }
}

/// The standby one-tap pill, in the look it was handed.
struct StandbyPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: StandbyActivityAttributes.ContentState

    var body: some View {
        switch look.style {
        case .signal:
            SignalStandbyPill(slot: slot, look: look, state: state)
        case .terminal:
            TerminalStandbyPill(slot: slot, look: look, state: state)
        case .vitals:
            VitalsStandbyPill(slot: slot, look: look, state: state)
        case .departures:
            DeparturesStandbyPill(slot: slot, look: look, state: state)
        }
    }
}

/// The card-on-the-clipboard pill, in the look it was handed.
struct CopiedCardPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: CopiedCardActivityAttributes.ContentState
    /// A fit other than the look's own, for the gallery. `nil` everywhere else,
    /// which is what the real pills on the notch always pass.
    var fit: NotchCardFit?

    var body: some View {
        switch look.style {
        case .signal:
            SignalCopiedCardPill(slot: slot, look: look, state: state, fit: fit)
        case .terminal:
            TerminalCopiedCardPill(slot: slot, look: look, state: state, fit: fit)
        case .vitals:
            VitalsCopiedCardPill(slot: slot, look: look, state: state, fit: fit)
        case .departures:
            DeparturesCopiedCardPill(slot: slot, look: look, state: state, fit: fit)
        }
    }
}

// MARK: - Keyline

extension NotchLook {
    /// The hairline the system draws around the collapsed island.
    func keyline(for phase: RunActivityAttributes.Phase) -> Color {
        let palette = palette
        switch phase {
        case .running: return palette.accent
        case .paused, .wounddown: return palette.warning
        case .stopping: return palette.danger
        case .finished: return palette.success
        }
    }

    /// The same, for a screen check.
    ///
    /// This used to ask `self == .signal` twice, in the middle of a function every
    /// style runs through, to keep Signal's indigo reading stage and cyan working
    /// stage. One style's identity had leaked into shared code, so adding a fourth
    /// style meant editing a function that had nothing to do with it. Both colours
    /// now come out of the palette, which is where a style's colours belong —
    /// `process` for work under way, `highlight` for work in progress.
    func keyline(for stage: ScreenCheckActivityAttributes.Stage) -> Color {
        let palette = palette
        switch stage {
        case .reading, .escalating: return palette.process
        case .cardFound, .filling, .submitting: return palette.highlight
        case .passed: return palette.success
        case .failed: return palette.danger
        case .noCard, .doubtful: return palette.warning
        case .stopped: return palette.inkDim
        case .parked: return palette.warning
        }
    }

    func standbyKeyline(isLive: Bool) -> Color {
        isLive ? palette.accent : palette.warning
    }

    /// The rim around a card sitting on the clipboard.
    ///
    /// The style's brightest colour, not its accent: this pill is only ever up for
    /// five minutes and only ever because the user asked for it a moment ago, so it
    /// is allowed to be the loudest thing on the screen.
    var copiedCardKeyline: Color { palette.highlight }
}

// MARK: - Lock Screen backing

extension NotchLook {
    /// What the system paints behind the Lock Screen pill for a given run.
    ///
    /// State-aware because Terminal inverts its whole panel when a run lands. A
    /// fixed black backing behind an inverted green card left a dark frame around
    /// it, since the system's container is a little larger than the pill's own
    /// content. The backing follows the paper instead.
    func activityTint(forRun state: RunActivityAttributes.ContentState) -> Color {
        guard style == .terminal else { return activityBackgroundTint }
        return TerminalPaper.run(state, palette: palette) ?? activityBackgroundTint
    }

    func activityTint(forCheck state: ScreenCheckActivityAttributes.ContentState) -> Color {
        guard style == .terminal else { return activityBackgroundTint }
        return TerminalPaper.check(state, palette: palette) ?? activityBackgroundTint
    }
}

// MARK: - Spoken labels

/// What a pill says out loud.
///
/// The designed styles are built out of things that read badly when spoken
/// literally: console prompts, brackets, block meters, and a waveform that is pure
/// shape and announces nothing at all. Each pill hands VoiceOver one plain
/// sentence instead of its decoration, so the notch tells everyone the same thing.
///
/// Card surfaces say the card. There is no longer any surface of this app that
/// shows something to the eye and withholds it from the ear.
nonisolated enum NotchSpeech {
    static func run(_ state: RunActivityAttributes.ContentState, label: String) -> String {
        var parts: [String] = ["\(label), \(state.phaseWord.lowercased())."]
        parts.append("\(state.completed) of \(state.total) checked.")
        parts.append("\(state.passed) passed, \(state.dead) dead, \(state.requeued) requeued.")
        return parts.joined(separator: " ")
    }

    static func check(_ state: ScreenCheckActivityAttributes.ContentState) -> String {
        var parts: [String] = ["\(state.headline).", "\(state.subheadline)."]
        parts.append("Step \(state.stage.stepIndex) of \(ScreenCheckActivityAttributes.Stage.totalSteps).")
        if state.tier.leftTheDevice {
            parts.append("The image left the device for a closer look.")
        }
        return parts.joined(separator: " ")
    }

    /// Says the card, in full, the way a person reads one out.
    ///
    /// This used to name the brand and stop. The restraint is gone with all the
    /// others: someone using VoiceOver has the same claim on the number as
    /// someone reading it off the glass, and a pill whose entire purpose is to
    /// hand over a card is useless to them otherwise.
    ///
    /// Spoken in its grouped form so the synthesiser reads "4242, 4242, ..."
    /// in fours rather than one sixteen-digit numeral, which is unusable for
    /// typing along with.
    static func copiedCard(_ state: CopiedCardActivityAttributes.ContentState) -> String {
        let brand = state.brand.isEmpty ? "Card" : state.brand.capitalized
        guard state.hasCard else {
            return "\(brand) copied to the clipboard. Clears itself in five minutes."
        }
        var parts: [String] = ["\(brand) copied.", spokenDigits(state.groupedNumber) + "."]
        if !state.expiry.isEmpty {
            parts.append("Expires \(spokenDigits(state.expiry)).")
        }
        if !state.code.isEmpty {
            parts.append("Security code \(spokenDigits(state.code)).")
        }
        parts.append("Clears itself in five minutes.")
        return parts.joined(separator: " ")
    }

    /// Says the newest card in full, for the same reason `copiedCard` does.
    ///
    /// The brand is taken from the state rather than re-derived, so the spoken
    /// sentence and the drawn pill cannot disagree about which card this is.
    static func standby(_ state: StandbyActivityAttributes.ContentState) -> String {
        let count = state.workingCount
        var parts: [String] = [count == 1 ? "1 working card ready to copy." : "\(count) working cards ready to copy."]
        if state.hasLine {
            let brand = state.brand ?? NotchBrandMark.word(for: state.newestLine)
            parts.append("Newest is a \(brand.capitalized) card.")
            let spoken = spokenDigits(state.newestLine)
            if !spoken.isEmpty {
                parts.append(spoken + ".")
            }
        }
        parts.append(state.isLive ? "Up to date." : "Parked, so the count may be out of date.")
        return parts.joined(separator: " ")
    }

    /// Digits spelled out in small groups, so a synthesiser reads a card as a
    /// card rather than as one enormous number.
    ///
    /// Commas between groups are what make VoiceOver pause; without them
    /// "4242424242424242" is announced as a quadrillion and is useless to type
    /// along with. Separators the line already carries become group breaks.
    static func spokenDigits(_ text: String) -> String {
        let groups = text
            .split(whereSeparator: { !$0.isNumber })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !groups.isEmpty else { return "" }
        return groups.joined(separator: ", ")
    }
}

// MARK: - Shared parts

/// Elapsed time that ticks on its own and stops dead when the work settles.
///
/// The one piece of genuine per-second motion available to a Live Activity: the
/// system drives it, so it keeps counting with no updates pushed and even if the
/// app has been killed. Every style uses it rather than a stored duration.
struct NotchElapsed: View {
    let startedAt: Date
    let settledAt: Date?

    var body: some View {
        // A day-long window is plenty; the range only bounds the timer's display.
        Text(
            timerInterval: startedAt...startedAt.addingTimeInterval(86_400),
            pauseTime: settledAt,
            countsDown: false
        )
    }
}

/// How long a copied card has left, counting itself down.
///
/// The system drives this the same way it drives `NotchElapsed`, so it keeps
/// ticking with no updates pushed and even once the app has been killed — which
/// matters here more than anywhere else, because the number it is counting down
/// to is when a readable card disappears.
struct NotchCountdown: View {
    let from: Date
    let until: Date

    var body: some View {
        Text(timerInterval: from...until, countsDown: true, showsHours: false)
            .monospacedDigit()
    }
}

/// One horizontal slice of a track, as a fraction of whatever width it is given.
///
/// A `Shape` rather than a `GeometryReader`: a shape is handed its rect by the
/// layout system, while a `GeometryReader` anywhere inside a Live Activity
/// collapses the whole pill to 64pt — a long-standing WidgetKit bug that silently
/// wrecks the Lock Screen layout. Nothing in these pills may measure itself.
nonisolated struct NotchSegment: Shape {
    /// Where the slice starts, 0...1 across the width.
    let start: Double
    /// Where it ends, 0...1 across the width.
    let end: Double

    func path(in rect: CGRect) -> Path {
        let lower = min(max(start, 0), 1)
        let upper = min(max(end, 0), 1)
        guard upper > lower else { return Path() }
        return Path(
            CGRect(
                x: rect.minX + rect.width * lower,
                y: rect.minY,
                width: rect.width * (upper - lower),
                height: rect.height
            )
        )
    }
}

// MARK: - Telling one card from the next

extension NotchPalette {
    /// A colour per card, for the sliver that is holding several of them.
    ///
    /// The micro list draws six cards as twelve lines of digits in a 33-point strip.
    /// At that size there is no room for a rule between them, no room for a gap and
    /// no room for a label, so colour is the only separator left — without it the
    /// sliver is a wall of numbers and the eye cannot find where one card ends.
    ///
    /// Drawn from the style's own palette rather than from a fixed list of colours,
    /// so the tinting cannot fight the skin the user chose. Ordered brightest first,
    /// so the pinned card — the one just copied, always index zero — is the one that
    /// stands out.
    func cardTint(_ index: Int) -> Color {
        let wheel: [Color] = [highlight, success, process, warning, accent, danger]
        return wheel[((index % wheel.count) + wheel.count) % wheel.count]
    }
}

extension NotchSliverLine {
    /// The colour this line is set in, given a palette and the style's own accent.
    ///
    /// One decision in one place, because the three styles each draw the same plans
    /// and a per-style answer to "which card is this" would mean the micro list
    /// separated its cards in one skin and not the others.
    func tint(in palette: NotchPalette, key: Color, plain: Color) -> Color {
        if let tintIndex { return palette.cardTint(tintIndex) }
        return isKey ? key : plain
    }
}

/// A stacked sliver: several lines up the full height of the collapsed island.
///
/// The layout is shared so the six stacked fits land in the same place in all
/// three styles; only the face of each line belongs to the caller. Iterated by
/// position because a card number repeats its groups and any text-derived id
/// would collide.
///
/// `spacing: 0` and a hard `maxWidth` rather than anything that measures itself —
/// a `GeometryReader` inside a Live Activity collapses the pill to 64pt.
struct NotchSliverStack<Line: View>: View {
    let lines: [NotchSliverLine]
    @ViewBuilder let line: (NotchSliverLine) -> Line

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, value in
                line(value)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: NotchMetrics.compactSliverWidth)
    }
}

/// A block of digits with a taller column of fields standing beside it.
///
/// The layout half of `NotchSliverPiece.brickPair`, shared by all three styles so
/// the two brick-pair looks land in the same place in every skin; only the face of
/// each line belongs to the caller.
///
/// The codes column is centred against the block rather than aligned to its top,
/// because each field stands as tall as two rows of digits and two fields beside
/// four rows only balance if they share a centre line.
///
/// Fixed frames and `spacing: 0` throughout, like every other pill layout here: a
/// `GeometryReader` anywhere inside a Live Activity collapses the whole thing to
/// 64pt.
struct NotchBrickPair<Line: View>: View {
    let digits: [NotchSliverLine]
    let codes: [NotchSliverLine]
    /// How tall a line of the face being drawn is, per point. The pills pass their
    /// look's own face; the fit picker, which draws in the app, takes the default.
    var lineAdvance: CGFloat = NotchCardFitPlanner.lineAdvance
    @ViewBuilder let line: (NotchSliverLine) -> Line

    var body: some View {
        HStack(alignment: .center, spacing: codes.isEmpty ? 0 : NotchCardFitPlanner.brickColumnGap) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(digits.enumerated()), id: \.offset) { _, value in
                    line(value)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !codes.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(codes.enumerated()), id: \.offset) { _, value in
                        line(value)
                            .lineLimit(1)
                            .minimumScaleFactor(0.55)
                            .fixedSize(horizontal: false, vertical: true)
                            // As tall as the two rows of digits it stands beside.
                            .frame(
                                height: value.size
                                    * lineAdvance
                                    * NotchCardFitPlanner.brickCodeRowSpan
                            )
                    }
                }
            }
        }
        .frame(maxWidth: NotchMetrics.compactSliverWidth)
    }
}

extension View {
    /// Replaces whatever a copied-card slot draws with a sentence carrying no digits.
    ///
    /// The Lock Screen and the expanded island already did this by hand. The two
    /// compact slivers and the minimal circle did not — they draw digits and
    /// nothing stopped VoiceOver reading them out, which is the one thing this
    /// pill is never allowed to do. Sitting on `View` rather than being repeated
    /// in three style files means a fourth style cannot forget it.
    func notchCardSpeech(_ state: CopiedCardActivityAttributes.ContentState) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(NotchSpeech.copiedCard(state))
    }
}

/// The circular presentation, stepping through the card with a ring around it.
///
/// **On the camera lens.** Nothing an app writes is ever drawn on or around the
/// front camera. The cutout is hardware that iOS reserves outright: there is no
/// API for it, no entitlement that unlocks it, and the island simply grows
/// around it. What an app does own is this — the *minimal* presentation, a
/// circle roughly the size of the lens that the system places beside the island
/// when a second Live Activity is sharing it. It is the closest surface to the
/// lens that exists, and until now this app drew a clipboard glyph in it.
///
/// So it carries the card instead. Four characters at a time at ten points,
/// which is larger than anything in the compact slivers, with the ring showing
/// how far through the number you are. The trade is that it only appears when
/// something else is on the island at the same time — that is the system's rule,
/// not a choice made here.
///
/// Sized to the square inscribed in the circle rather than to its diameter, and
/// built from a fixed frame rather than anything that measures itself: a
/// `GeometryReader` inside a Live Activity collapses the whole pill to 64pt.
struct NotchLensDial<Label: View>: View {
    let step: NotchLensStep
    /// The ring that fills as the card is read out.
    let tint: Color
    /// The unfilled part of the ring.
    let track: Color
    @ViewBuilder let label: (NotchLensStep) -> Label

    /// Comfortably inside the 36.67-point dot, leaving the system its own margin.
    private static var diameter: CGFloat { 27 }

    var body: some View {
        ZStack {
            Circle()
                .stroke(track, lineWidth: 2)
            Circle()
                .trim(from: 0, to: step.progress)
                .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                // Starts at the top rather than at three o'clock, so the ring
                // reads as a progress dial instead of an arbitrary arc.
                .rotationEffect(.degrees(-90))
            label(step)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(width: Self.diameter, height: Self.diameter)
    }
}

/// A slim track split into passed, dead and requeued shares of the whole batch.
///
/// Drawn as three slices of the total rather than one bar of "how far through":
/// 60% done tells you nothing on its own, but 40% passed and 20% dead does.
struct NotchOutcomeTrack: View {
    let passed: Int
    let dead: Int
    let requeued: Int
    let total: Int
    let palette: NotchPalette
    var height: CGFloat = 6
    var squared: Bool = false

    private var fractions: (passed: Double, dead: Double, requeued: Double) {
        guard total > 0 else { return (0, 0, 0) }
        let denominator = Double(total)
        return (
            Double(passed) / denominator,
            Double(dead) / denominator,
            Double(requeued) / denominator
        )
    }

    var body: some View {
        let shares = fractions
        let deadEnd = shares.passed + shares.dead
        let requeuedEnd = deadEnd + shares.requeued

        ZStack(alignment: .leading) {
            Rectangle().fill(palette.grid)
            NotchSegment(start: 0, end: shares.passed).fill(palette.success)
            NotchSegment(start: shares.passed, end: deadEnd).fill(palette.danger)
            NotchSegment(start: deadEnd, end: requeuedEnd).fill(palette.warning)
        }
        .frame(height: height)
        .clipShape(clipShape)
    }

    private var clipShape: AnyShape {
        squared ? AnyShape(Rectangle()) : AnyShape(Capsule())
    }
}
