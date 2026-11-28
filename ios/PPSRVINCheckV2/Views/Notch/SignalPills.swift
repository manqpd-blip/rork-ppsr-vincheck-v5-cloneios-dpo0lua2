import SwiftUI
import WidgetKit

/// Signal: a machined dark instrument.
///
/// The default style, and therefore the one most people judge this app by. It used
/// to be a soft tinted wash over the system's translucent grey — which is exactly
/// what an ordinary notification looks like, and why it read as dated next to a CRT
/// tube and a patient monitor that both commit to being objects.
///
/// It is now built like a milled instrument face: its own near-black paper, a lit
/// rim that catches light from the top-left, a segmented dial whose arcs sit at
/// their true positions rather than stacked from zero, and the completed count set
/// large enough to be the only thing worth looking at.
///
/// Nothing here loops. The only per-second motion is the self-driving clock, and
/// the only animated moments are the ones a Live Activity actually honours: rolling
/// numerals and snapped swaps.

// MARK: - State colours

extension RunActivityAttributes.Phase {
    var icon: String {
        switch self {
        case .running: "car.side.fill"
        case .paused: "pause.circle.fill"
        case .stopping: "stop.circle.fill"
        case .wounddown: "moon.zzz.fill"
        case .finished: "checkmark.seal.fill"
        }
    }

    /// The phase colour, taken from the palette rather than named literally.
    ///
    /// Was a hard-coded `.teal`/`.orange`/`.red`/`.green`, which is why Signal was
    /// the one style an accent could not reach: its colours were written into the
    /// views instead of living in a palette like every other style's.
    func tint(_ palette: NotchPalette) -> Color {
        switch self {
        case .running: palette.accent
        case .paused, .wounddown: palette.warning
        case .stopping: palette.danger
        case .finished: palette.success
        }
    }

    /// True only while cards are actually being worked through.
    var isMoving: Bool { self == .running }
}

extension RunActivityAttributes.ContentState {
    /// The longer explanation the expanded island has room for.
    var expandedHint: String {
        switch phase {
        case .running: return subheadline
        case .paused: return "Held by you. Resume in the app."
        case .stopping: return "Stopping. Checks already paid for will finish."
        case .wounddown: return "Wound down when the app closed. Tap to resume."
        case .finished: return "\(passed) passed · \(dead) dead · \(requeued) requeued"
        }
    }

    /// One word for the phase, for the tight spaces the headline will not fit.
    ///
    /// `nonisolated` because VoiceOver's spoken label is built off the main actor.
    /// This extension sits in a view file but is pure data, so default main-actor
    /// isolation would otherwise put it out of reach of `NotchSpeech`.
    nonisolated var phaseWord: String {
        switch phase {
        case .running: "Running"
        case .paused: "Paused"
        case .stopping: "Stopping"
        case .wounddown: "Wound down"
        case .finished: stoppedShort ? "Stopped" : "Finished"
        }
    }

    /// The three outcome shares of the whole batch, as ring fractions.
    var arcFractions: (passed: Double, dead: Double, requeued: Double) {
        guard total > 0 else { return (0, 0, 0) }
        let denominator = Double(total)
        return (
            Double(passed) / denominator,
            Double(dead) / denominator,
            Double(requeued) / denominator
        )
    }
}

extension ScreenCheckActivityAttributes.Stage {
    var icon: String {
        switch self {
        case .reading: "viewfinder"
        case .escalating: "sparkles"
        case .cardFound: "creditcard.fill"
        case .filling: "square.and.pencil"
        case .submitting: "paperplane.fill"
        case .passed: "checkmark.seal.fill"
        case .failed: "xmark.seal.fill"
        case .noCard: "questionmark.circle.fill"
        case .doubtful: "exclamationmark.questionmark"
        case .stopped: "stop.circle.fill"
        case .parked: "moon.zzz.fill"
        }
    }

    func tint(_ palette: NotchPalette) -> Color {
        switch self {
        case .reading, .escalating: palette.process
        case .cardFound, .filling, .submitting: palette.highlight
        case .passed: palette.success
        case .failed: palette.danger
        case .noCard, .doubtful: palette.warning
        case .stopped: palette.inkDim
        case .parked: palette.warning
        }
    }

    func gradient(_ palette: NotchPalette) -> [Color] {
        let base = tint(palette)
        return [base.opacity(0.55), base]
    }
}

// MARK: - Surface

/// The instrument face a Signal pill is milled out of.
///
/// Four layers, in this order: its own paper so the wallpaper never shows through;
/// a top-down sheen; a bloom of the state colour from the top-left; and a rim that
/// is bright where the light lands and falls away to the state colour opposite.
///
/// The rim is a `ContainerRelativeShape`, which inherits the corner radius the
/// system gave the pill. Guessing a radius here would leave a hairline that either
/// cut a corner or floated inside it, and the Lock Screen and the expanded island
/// do not use the same one.
struct SignalSurface: View {
    let palette: NotchPalette
    let tint: Color

    var body: some View {
        ZStack {
            palette.canvas

            LinearGradient(
                colors: [Color.white.opacity(0.08), .clear],
                startPoint: .top,
                endPoint: .center
            )

            RadialGradient(
                colors: [tint.opacity(0.28), .clear],
                center: .topLeading,
                startRadius: 6,
                endRadius: 240
            )

            LinearGradient(
                colors: [.clear, tint.opacity(0.10)],
                startPoint: .center,
                endPoint: .bottomTrailing
            )
        }
        .overlay {
            ContainerRelativeShape()
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.32),
                            Color.white.opacity(0.06),
                            tint.opacity(0.30)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .allowsHitTesting(false)
    }
}

/// A recessed panel for things that sit *in* the face rather than on it.
struct SignalWell<Content: View>: View {
    let palette: NotchPalette
    var cornerRadius: CGFloat = 10
    @ViewBuilder var content: Content

    var body: some View {
        content
            .background(palette.panel.opacity(0.9), in: .rect(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.black.opacity(0.55), Color.white.opacity(0.10)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            }
    }
}

// MARK: - Dial

/// The segmented dial: passed, dead and requeued at their true positions.
///
/// Drawn with butt caps at true offsets rather than three arcs stacked from zero
/// with round caps. Round caps overhang their own arc by half the stroke width, so
/// at small fractions they overlapped each other and drew a segment wider than the
/// figure it stood for — a dial that rounded in its own favour. These meet exactly.
struct SignalDial: View {
    let state: RunActivityAttributes.ContentState
    let palette: NotchPalette
    var showsCount: Bool = false

    private var lineWidth: CGFloat { showsCount ? 6 : 3 }

    var body: some View {
        let arcs = state.arcFractions
        let deadEnd = arcs.passed + arcs.dead
        let requeuedEnd = deadEnd + arcs.requeued

        ZStack {
            // The groove the dial is set into.
            Circle()
                .stroke(Color.black.opacity(0.5), lineWidth: lineWidth + 2)
            Circle()
                .stroke(palette.grid, lineWidth: lineWidth)

            arc(from: 0, to: arcs.passed, color: palette.success)
            arc(from: arcs.passed, to: deadEnd, color: palette.danger)
            arc(from: deadEnd, to: requeuedEnd, color: palette.warning)

            // Nothing settled yet: a hairline of the phase colour so a run that has
            // genuinely started never looks identical to one that has not.
            if requeuedEnd <= 0 {
                arc(from: 0, to: 0.015, color: state.phase.tint(palette))
            }

            // The lit inner edge that makes the face read as milled rather than flat.
            Circle()
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                .padding(lineWidth)

            if showsCount {
                VStack(spacing: -3) {
                    Text("\(state.completed)")
                        .font(.system(size: 21, weight: .heavy, design: .rounded))
                        .foregroundStyle(palette.ink)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("of \(state.total)")
                        .font(.system(size: 8, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.inkDim)
                        .monospacedDigit()
                }
            }
        }
    }

    private func arc(from start: Double, to end: Double, color: Color) -> some View {
        Circle()
            .trim(from: min(max(start, 0), 1), to: min(max(end, start), 1))
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
            .rotationEffect(.degrees(-90))
    }
}

/// One count as a machined pip rather than loose coloured text.
struct SignalTallyPip: View {
    let value: Int
    let tint: Color
    let palette: NotchPalette
    var isCompact: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(tint)
                .frame(width: isCompact ? 4 : 5, height: isCompact ? 4 : 5)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))

            Text("\(value)")
                .font(.system(size: isCompact ? 11 : 12, weight: .bold, design: .rounded))
                .foregroundStyle(palette.ink)
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .padding(.horizontal, isCompact ? 5 : 7)
        .padding(.vertical, isCompact ? 2 : 3)
        .background(Color.black.opacity(0.35), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.32), lineWidth: 0.5))
    }
}

// MARK: - Run pill

struct SignalRunPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: RunActivityAttributes.ContentState
    let startedAt: Date
    let label: String

    private var palette: NotchPalette { look.palette }
    private var preferences: NotchLook { look }
    private var tint: Color { state.phase.tint(palette) }

    var body: some View {
        switch slot {
        case .lockScreen: lockScreen
        case .expandedLeading: expandedLeading
        case .expandedTrailing: expandedTrailing
        case .expandedBottom: expandedBottom
        case .compactLeading: SignalDial(state: state, palette: palette).frame(width: 20, height: 20)
        case .compactTrailing: compactTrailing
        case .minimal: SignalDial(state: state, palette: palette).frame(width: 20, height: 20)
        }
    }

    private var lockScreen: some View {
        HStack(alignment: .top, spacing: 15) {
            SignalDial(state: state, palette: palette, showsCount: true)
                .frame(width: 58, height: 58)

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Image(systemName: state.phase.icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)

                    Text(state.headline)
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .contentTransition(.numericText())

                    Spacer(minLength: 0)

                    if preferences.showsElapsed {
                        NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(palette.inkDim)
                    }
                }

                track

                HStack(spacing: 8) {
                    if preferences.showsTallies {
                        tallies
                    }

                    Spacer(minLength: 0)

                    Text(state.subheadline)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(state.phase.isMoving ? palette.inkDim : tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
        }
        .padding(16)
        .background(SignalSurface(palette: palette, tint: tint))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.run(state, label: label))
        .widgetURL(RunDeepLink.activeRun)
    }

    private var expandedLeading: some View {
        HStack(spacing: 9) {
            SignalDial(state: state, palette: palette)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 0) {
                Text(label)
                    .font(.system(.caption, design: .rounded, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                Text(state.phaseWord)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
            }
        }
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        VStack(alignment: .trailing, spacing: -1) {
            Text("\(state.completed)/\(state.total)")
                .font(.system(.caption, design: .rounded, weight: .bold))
                .foregroundStyle(palette.ink)
                .monospacedDigit()
                .contentTransition(.numericText())
            if preferences.showsElapsed {
                NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(palette.inkDim)
            }
        }
        .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(spacing: 8) {
            track

            HStack(spacing: 8) {
                if preferences.showsTallies {
                    tallies
                }

                Spacer(minLength: 0)

                Text(state.expandedHint)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(state.phase.isMoving ? palette.inkDim : tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.run(state, label: label))
        .widgetURL(RunDeepLink.activeRun)
    }

    private var compactTrailing: some View {
        Text("\(state.completed)")
            .font(.system(.caption2, design: .rounded, weight: .heavy))
            .foregroundStyle(tint)
            .monospacedDigit()
            .contentTransition(.numericText())
    }

    private var track: some View {
        NotchOutcomeTrack(
            passed: state.passed,
            dead: state.dead,
            requeued: state.requeued,
            total: state.total,
            palette: palette,
            height: 5
        )
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
    }

    @ViewBuilder
    private var tallies: some View {
        SignalTallyPip(value: state.passed, tint: palette.success, palette: palette)
        SignalTallyPip(value: state.dead, tint: palette.danger, palette: palette)
        SignalTallyPip(value: state.requeued, tint: palette.warning, palette: palette)
    }
}

// MARK: - Screen check pill

struct SignalScreenCheckPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: ScreenCheckActivityAttributes.ContentState
    let startedAt: Date

    private var palette: NotchPalette { look.palette }
    private var preferences: NotchLook { look }
    private var tint: Color { state.stage.tint(palette) }

    var body: some View {
        switch slot {
        case .lockScreen: lockScreen
        case .expandedLeading: expandedLeading
        case .expandedTrailing: expandedTrailing
        case .expandedBottom: expandedBottom
        case .compactLeading: SignalStageGlyph(state: state, palette: palette).frame(width: 20, height: 20)
        case .compactTrailing: compactTrailing
        case .minimal: SignalStageGlyph(state: state, palette: palette).frame(width: 20, height: 20)
        }
    }

    private var lockScreen: some View {
        HStack(alignment: .top, spacing: 15) {
            SignalStageGlyph(state: state, palette: palette, prominent: true)
                .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Text(state.headline)
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    Spacer(minLength: 0)

                    if preferences.showsElapsed {
                        NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(palette.inkDim)
                    }
                }

                SignalStageTrack(state: state, palette: palette)

                HStack(alignment: .center, spacing: 10) {
                    Text(state.subheadline)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(palette.inkDim)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !state.stage.isSettled {
                        StopButton()
                    } else if state.offersContinue {
                        ContinueButton()
                    }
                }

                if state.tier.leftTheDevice {
                    PrivacyNotice()
                }
            }
        }
        .padding(16)
        .background(SignalSurface(palette: palette, tint: tint))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.check(state))
    }

    private var expandedLeading: some View {
        HStack(spacing: 9) {
            SignalStageGlyph(state: state, palette: palette)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 0) {
                Text(state.stageWord)
                    .font(.system(.caption, design: .rounded, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text(state.tier.label)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        VStack(alignment: .trailing, spacing: 0) {
            if state.stage.isVerdict {
                Image(systemName: state.stage.icon)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(tint)
            }
            if preferences.showsElapsed {
                NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.inkDim)
            }
        }
        .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(spacing: 8) {
            SignalStageTrack(state: state, palette: palette)

            HStack(spacing: 10) {
                Text(state.subheadline)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.inkDim)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !state.stage.isSettled {
                    StopButton()
                } else if state.offersContinue {
                    ContinueButton()
                }
            }

            if state.tier.leftTheDevice {
                PrivacyNotice()
            }
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.check(state))
    }

    private var compactTrailing: some View {
        Text(state.stageWord)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: 54)
    }
}

/// The stage icon set into a progress dial.
struct SignalStageGlyph: View {
    let state: ScreenCheckActivityAttributes.ContentState
    let palette: NotchPalette
    var prominent: Bool = false

    private var lineWidth: CGFloat { prominent ? 4 : 2.6 }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.black.opacity(0.5), lineWidth: lineWidth + 1.5)
            Circle()
                .stroke(palette.grid, lineWidth: lineWidth)

            Circle()
                .trim(from: 0, to: max(0.04, state.progress))
                .stroke(
                    AngularGradient(colors: state.stage.gradient(palette), center: .center),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            Image(systemName: state.stage.icon)
                .font(.system(size: prominent ? 17 : 9, weight: .bold))
                .foregroundStyle(state.stage.tint(palette))
        }
    }
}

/// The five-step chain as a row of machined segments.
struct SignalStageTrack: View {
    let state: ScreenCheckActivityAttributes.ContentState
    let palette: NotchPalette

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...ScreenCheckActivityAttributes.Stage.totalSteps, id: \.self) { step in
                Capsule()
                    .fill(fill(for: step))
                    .frame(height: 5)
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 0.5))
            }
        }
    }

    private func fill(for step: Int) -> AnyShapeStyle {
        guard step <= state.stage.stepIndex else {
            return AnyShapeStyle(palette.grid)
        }
        return AnyShapeStyle(
            LinearGradient(
                colors: state.stage.gradient(palette),
                startPoint: .leading,
                endPoint: .trailing
            )
        )
    }
}

// MARK: - Standby pill

struct SignalStandbyPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: StandbyActivityAttributes.ContentState

    private var palette: NotchPalette { look.palette }
    private var preferences: NotchLook { look }
    private var tint: Color { state.isLive ? palette.accent : palette.warning }
    private var glyph: String { state.isLive ? "hand.tap.fill" : "moon.zzz.fill" }

    /// True when there is a line and the user has asked to see it.
    private var showsLine: Bool { state.hasLine && preferences.showsNewestLine }

    var body: some View {
        switch slot {
        case .lockScreen: lockScreen
        case .expandedLeading: expandedLeading
        case .expandedTrailing: expandedTrailing
        case .expandedBottom: expandedBottom
        case .compactLeading:
            Image(systemName: glyph).foregroundStyle(tint)
        case .compactTrailing:
            SignalCountBadge(count: state.workingCount, palette: palette, tint: tint, isCompact: true)
        case .minimal:
            SignalCountBadge(count: state.workingCount, palette: palette, tint: tint, isCompact: true)
        }
    }

    private var lockScreen: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SignalCountBadge(count: state.workingCount, palette: palette, tint: tint)

                Text(state.headline)
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .contentTransition(.numericText())

                Spacer(minLength: 0)

                // The parked state stays honest about being out of date rather than
                // implying the figure is still moving.
                if !state.isLive {
                    Label("Parked", systemImage: "moon.zzz.fill")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.warning)
                }
            }

            if showsLine {
                SignalLineChip(line: state.newestLine, brand: state.brand, palette: palette)
            }

            Text(state.subheadline)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(state.isLive ? palette.inkDim : palette.warning)
        }
        .padding(16)
        .background(SignalSurface(palette: palette, tint: tint))
        // Without this the screen reader announced every character of the card line
        // out loud on the Lock Screen. Terminal and Vitals were given a spoken
        // sentence when they were built; this pill, the default one, never was.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.standby(state))
        .widgetURL(RunDeepLink.oneTapList)
    }

    private var expandedLeading: some View {
        HStack(spacing: 9) {
            SignalCountBadge(count: state.workingCount, palette: palette, tint: tint)

            VStack(alignment: .leading, spacing: 0) {
                Text("Ready to copy")
                    .font(.system(.caption, design: .rounded, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text(state.isLive ? "Live" : "Parked")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
            }
        }
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        Image(systemName: glyph)
            .font(.footnote)
            .foregroundStyle(tint)
            .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(alignment: .leading, spacing: 7) {
            if showsLine {
                SignalLineChip(line: state.newestLine, brand: state.brand, palette: palette)
            }
            Text(state.subheadline)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(state.isLive ? palette.inkDim : palette.warning)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.standby(state))
        .widgetURL(RunDeepLink.oneTapList)
    }
}

/// The waiting count as a machined badge.
struct SignalCountBadge: View {
    let count: Int
    let palette: NotchPalette
    let tint: Color
    var isCompact: Bool = false

    var body: some View {
        Text("\(count)")
            .font(.system(size: isCompact ? 11 : 14, weight: .heavy, design: .rounded))
            .foregroundStyle(palette.canvas)
            .contentTransition(.numericText())
            .monospacedDigit()
            .padding(.horizontal, isCompact ? 6 : 8)
            .padding(.vertical, isCompact ? 2 : 4)
            .background(
                LinearGradient(
                    colors: [tint, tint.opacity(0.78)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
    }
}

/// The newest line as a card-shaped object set into the face.
struct SignalLineChip: View {
    let line: String
    let brand: String?
    let palette: NotchPalette

    /// Taken from the state where possible.
    ///
    /// Re-deriving it from the line works now that nothing is hidden, but the
    /// carried word is still preferred: it is what VoiceOver is given, and the two
    /// must not be able to disagree.
    private var brandWord: String { brand ?? NotchBrandMark.word(for: line) }

    var body: some View {
        SignalWell(palette: palette) {
            HStack(spacing: 9) {
                Image(systemName: NotchBrandMark.icon(for: brandWord, line: line))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(palette.canvas)
                    .frame(width: 22, height: 16)
                    .background(palette.inkDim.opacity(0.85), in: .rect(cornerRadius: 4))

                Text(line)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Copied card pill

/// The card on the clipboard, set into the instrument face like an engraved plate.
///
/// Every other Signal pill reports on work. This one reports on a thing you are
/// holding, so it is built to be read and typed from rather than glanced at: the
/// number is set large, monospaced and grouped the way it is printed on the card,
/// and the two short fields sit beside it as separate machined wells rather than
/// being run together into one line.
struct SignalCopiedCardPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: CopiedCardActivityAttributes.ContentState
    /// A fit other than the look's own, for the gallery. `nil` everywhere else.
    var fit: NotchCardFit?

    private var palette: NotchPalette { look.palette }
    private var tint: Color { palette.highlight }

    // The three slots that draw digits and had nothing stopping VoiceOver
    // reading them aloud. The Lock Screen and the expanded island already say a
    // sentence with no digits in it; these now say the same one.
    var body: some View {
        switch slot {
        case .lockScreen: lockScreen
        case .expandedLeading: expandedLeading
        case .expandedTrailing: expandedTrailing
        case .expandedBottom: expandedBottom
        case .compactLeading: compactLeading.notchCardSpeech(state)
        case .compactTrailing: compactTrailing.notchCardSpeech(state)
        case .minimal: minimal.notchCardSpeech(state)
        }
    }

    private var lockScreen: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: NotchBrandMark.icon(for: state.brand, line: state.number))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(palette.canvas)
                    .frame(width: 24, height: 17)
                    .background(tint, in: .rect(cornerRadius: 4))

                Text(state.headline)
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(palette.ink)

                Spacer(minLength: 0)

                countdownChip
            }

            numberPlate

            CopiedCardActions(number: state.number)

            Text(state.subheadline)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(palette.inkDim)
        }
        .padding(16)
        .background(SignalSurface(palette: palette, tint: tint))
        .notchBudget(.lockScreen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.copiedCard(state))
        .widgetURL(RunDeepLink.oneTapList)
    }

    /// The number, and beside it the two fields that are useless without it.
    ///
    /// Takes `slot` rather than reading the outer one so every surface asks the
    /// state the same question in the same place.
    private func plate(for slot: NotchSlot) -> some View {
        HStack(spacing: 8) {
            SignalWell(palette: palette) {
                Text(state.number(for: slot))
                    .font(.system(size: state.numberPoint(for: slot, look: look), weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            SignalCardField(
                label: "EXP",
                value: state.expiry,
                palette: palette,
                size: state.fieldPoint(for: slot, look: look)
            )
            SignalCardField(
                label: "CVV",
                value: state.code(for: slot),
                palette: palette,
                tint: tint,
                size: state.fieldPoint(for: slot, look: look)
            )
        }
    }

    private var numberPlate: some View { plate(for: slot) }

    private var countdownChip: some View {
        NotchCountdown(from: state.copiedAt, until: state.expiresAt)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(palette.canvas)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint, in: Capsule())
            .accessibilityHidden(true)
    }

    private var expandedLeading: some View {
        HStack(spacing: 8) {
            Image(systemName: NotchBrandMark.icon(for: state.brand, line: state.number))
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 0) {
                Text("Copied")
                    .font(.system(.caption, design: .rounded, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text(state.brand)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
            }
        }
        .notchBudget(.expandedLeading)
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        countdownChip
            .notchBudget(.expandedTrailing)
            .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(alignment: .leading, spacing: 7) {
            plate(for: .expandedBottom)

            CopiedCardActions(number: state.number)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .notchBudget(.expandedBottom)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.copiedCard(state))
        .widgetURL(RunDeepLink.oneTapList)
    }

    private var compactLeading: some View {
        sliver(state.sliverPlan(look: look, fit: fit).leading, plan: state.sliverPlan(look: look, fit: fit), slot: .compactLeading)
    }

    private var compactTrailing: some View {
        sliver(state.sliverPlan(look: look, fit: fit).trailing, plan: state.sliverPlan(look: look, fit: fit), slot: .compactTrailing)
    }

    /// One sliver of the collapsed island, drawn in Signal's own type.
    ///
    /// What goes in it is decided by `NotchCardFitPlanner`, shared with the other
    /// two styles; only the face is Signal's. A style that made its own decision
    /// about which digits to show would mean the user's chosen fit worked in one
    /// skin and not the others.
    @ViewBuilder
    private func sliver(_ piece: NotchSliverPiece, plan: NotchSliverPlan, slot: NotchSlot) -> some View {
        switch piece {
        case .glyph:
            Image(systemName: "doc.on.clipboard.fill")
                .foregroundStyle(tint)
        case .text(let value):
            Text(value)
                .font(.system(size: plan.fontSize, weight: .heavy, design: .monospaced))
                .tracking(plan.tracking)
                .foregroundStyle(tint)
                .notchTightBudget(slot)
        case .stack(let lines):
            NotchSliverStack(lines: lines) { line in
                Text(line.text)
                    .font(.system(size: line.size, weight: .heavy, design: .monospaced))
                    .tracking(line.tracking)
                    // A card of its own colour when the sliver is holding several.
                    .foregroundStyle(line.tint(in: palette, key: tint, plain: palette.ink))
            }
        case .brickPair(let digits, let codes):
            // The codes take `tint` through `isKey`, which in Signal is its own
            // signature blue — the colour asked for, arrived at through the skin
            // rather than hard-coded past it.
            NotchBrickPair(digits: digits, codes: codes, lineAdvance: look.face.lineHeight) { line in
                Text(line.text)
                    .font(.system(size: line.size, weight: .heavy, design: .monospaced))
                    .tracking(line.tracking)
                    .foregroundStyle(line.tint(in: palette, key: tint, plain: palette.ink))
            }
        case .countdown:
            NotchCountdown(from: state.copiedAt, until: state.expiresAt)
                .font(.system(size: plan.fontSize, weight: .heavy, design: .monospaced))
                .foregroundStyle(tint)
                .notchTightBudget(slot)
        case .none:
            EmptyView()
        }
    }

    /// The circle beside the island, carrying the card rather than a glyph.
    ///
    /// See `NotchLensDial` for why this is the closest thing to the camera lens
    /// an app is allowed to draw on, and why that is as far as it goes.
    @ViewBuilder
    private var minimal: some View {
        if state.hasCard {
            NotchLensDial(step: state.lensStep(look: look), tint: tint, track: palette.grid) { step in
                Text(step.text)
                    .font(.system(size: step.size, weight: .heavy, design: .monospaced))
                    .foregroundStyle(palette.ink)
            }
        } else {
            Image(systemName: "doc.on.clipboard.fill")
                .foregroundStyle(tint)
        }
    }
}

/// One short card field — expiry or security code — as a machined well.
///
/// Labelled, because an unlabelled `09/29` next to an unlabelled `412` is a
/// guessing game at the exact moment the user is in a hurry.
struct SignalCardField: View {
    let label: String
    let value: String
    let palette: NotchPalette
    var tint: Color?
    /// The value's point size, so the big-surface size control reaches these too.
    ///
    /// Defaulted rather than required: the run and standby pills use this field as
    /// well, and their sizes are not the user's to move.
    var size: CGFloat = 14

    var body: some View {
        SignalWell(palette: palette, cornerRadius: 8) {
            VStack(spacing: 0) {
                Text(label)
                    .font(.system(size: 7, weight: .bold, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(palette.inkDim)
                Text(value)
                    .font(.system(size: size, weight: .semibold, design: .monospaced))
                    .foregroundStyle(tint ?? palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
        }
    }
}

/// The brand mark for a card line, read from its leading digits.
///
/// Deliberately duplicated from the app's own detection rather than shared: the
/// widget extension compiles against Foundation and ActivityKit only.
nonisolated enum NotchBrandMark {
    static func icon(for line: String) -> String {
        icon(for: word(for: line), line: line)
    }

    /// The glyph for an already-known brand word.
    ///
    /// Takes the word as well as the line so a caller that already knows the brand
    /// does not have it re-derived; the line is only consulted when there is no
    /// word to go on.
    static func icon(for brand: String, line: String) -> String {
        switch brand {
        case "VISA": return "v.circle.fill"
        case "AMEX": return "a.circle.fill"
        case "JCB": return "j.circle.fill"
        case "DINERS": return "d.circle.fill"
        case "UNIONPAY": return "u.circle.fill"
        case "DISCOVER": return "d.circle.fill"
        case "MC": return "m.circle.fill"
        default: return line.isEmpty ? "creditcard.fill" : "creditcard.fill"
        }
    }

    /// A short brand word, for styles that set type rather than draw glyphs.
    static func word(for line: String) -> String {
        let digits = line.prefix { $0.isNumber }
        if digits.hasPrefix("4") { return "VISA" }
        if digits.hasPrefix("34") || digits.hasPrefix("37") { return "AMEX" }
        if digits.hasPrefix("35") { return "JCB" }
        if digits.hasPrefix("36") || digits.hasPrefix("38") || digits.hasPrefix("30") { return "DINERS" }
        if digits.hasPrefix("62") { return "UNIONPAY" }
        if digits.hasPrefix("6") { return "DISCOVER" }
        if digits.hasPrefix("5") || digits.hasPrefix("2") { return "MC" }
        return "CARD"
    }
}
