import SwiftUI
import WidgetKit

/// Terminal: a phosphor CRT console.
///
/// Pure black paper, a genuine DEC VT320 face, faint raster lines and a soft green
/// bloom. Everything reads as console output — a prompt caret, zero-padded counts,
/// a bracketed meter of hard blocks, a solid block cursor after the last character.
/// When a run lands the whole panel inverts.
///
/// Nothing here loops. The only per-second motion is the self-driving clock, and
/// the only animated moments are the ones the system actually honours: rolling
/// numerals, snapped text swaps, and views sliding in from an edge.

// MARK: - Parts

/// Console lettering.
///
/// Upper case with wide tracking, the way a fixed cell grid gives you for free.
struct TerminalText: View {
    let value: String
    var size: CGFloat = 13
    var tint: Color
    var tracking: CGFloat = 0.8
    /// True for figures that should roll over rather than blur when they change.
    var rolls: Bool = false

    var body: some View {
        Text(value.uppercased())
            .font(NotchTypeface.terminal(size))
            .tracking(tracking)
            .foregroundStyle(tint)
            // A terminal redraws a cell, it does not cross-dissolve it. `identity`
            // is the one content transition that snaps, which is as close to a hard
            // cut as a Live Activity allows.
            .contentTransition(rolls ? .numericText() : .identity)
    }
}

/// The solid block cursor that sits after the last character.
struct TerminalCursor: View {
    let tint: Color
    var height: CGFloat = 13

    var body: some View {
        Rectangle()
            .fill(tint)
            .frame(width: height * 0.52, height: height)
    }
}

/// Horizontal raster lines across the whole panel.
///
/// A `Shape`, so it is handed its rect by the layout system. Nothing in a Live
/// Activity may measure itself — a `GeometryReader` anywhere inside one collapses
/// the pill to 64pt.
nonisolated struct TerminalScanlines: Shape {
    var spacing: CGFloat = 3
    var thickness: CGFloat = 1

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard spacing > 0 else { return path }
        var y = rect.minY
        while y < rect.maxY {
            path.addRect(CGRect(x: rect.minX, y: y, width: rect.width, height: thickness))
            y += spacing
        }
        return path
    }
}

/// The CRT panel behind a Lock Screen pill: paper, raster, bloom, top rule.
struct TerminalBackdrop: View {
    let paper: Color
    let raster: Color

    var body: some View {
        ZStack(alignment: .top) {
            paper

            TerminalScanlines(spacing: 3, thickness: 1)
                .fill(raster.opacity(0.07))

            // The bloom: phosphor bleeding outward from the middle of the tube.
            RadialGradient(
                colors: [raster.opacity(0.15), .clear],
                center: .center,
                startRadius: 2,
                endRadius: 230
            )

            LinearGradient(
                colors: [raster.opacity(0.10), .clear],
                startPoint: .top,
                endPoint: .center
            )

            // One brighter line where the beam starts its sweep.
            Rectangle()
                .fill(raster.opacity(0.85))
                .frame(height: 1.2)
        }
        .allowsHitTesting(false)
    }
}

/// A bracketed meter drawn in hard blocks.
struct TerminalBlockMeter: View {
    let fraction: Double
    var cells: Int = 20
    let ink: Color
    let empty: Color
    var height: CGFloat = 7
    var showsBrackets: Bool = true
    var bracketSize: CGFloat = 15

    /// At least one lit cell once anything at all has happened, so a run that has
    /// genuinely started never looks like one that has not.
    private var filled: Int {
        guard fraction > 0 else { return 0 }
        return max(1, min(cells, Int((Double(cells) * fraction).rounded(.down))))
    }

    var body: some View {
        HStack(spacing: showsBrackets ? 3 : 0) {
            if showsBrackets {
                TerminalText(value: "[", size: bracketSize, tint: ink.opacity(0.7), tracking: 0)
            }

            HStack(spacing: 1.5) {
                ForEach(Array(0..<max(1, cells)), id: \.self) { index in
                    Rectangle()
                        .fill(index < filled ? ink : empty)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: height)

            if showsBrackets {
                TerminalText(value: "]", size: bracketSize, tint: ink.opacity(0.7), tracking: 0)
            }
        }
    }
}

/// Zero-padded counts, because a terminal never reflows its columns.
///
/// Two digits is a minimum, not a maximum: a batch of 150 has to be able to say
/// 150. Clamping the value here would have quietly reported a smaller number than
/// the truth, which is the one thing a tally must never do.
nonisolated enum TerminalDigits {
    static func pad(_ value: Int) -> String {
        guard value > 0 else { return "00" }
        return value < 10 ? "0\(value)" : String(value)
    }
}

/// The paper a Terminal pill commits to when it lands.
///
/// Lives outside the views because two different things need the same answer: the
/// panel itself, and the tint the system paints behind the Lock Screen pill. When
/// only the panel inverted, the system's backing stayed black and left a dark
/// frame around a green, amber or red card. `nil` means "still running, ordinary
/// black paper".
nonisolated enum TerminalPaper {
    /// - Parameter palette: The look's palette, handed in rather than read from
    ///   shared storage, so the paper follows the accent the pill was sent with.
    static func run(_ state: RunActivityAttributes.ContentState, palette: NotchPalette) -> Color? {
        guard state.phase == .finished else { return nil }
        if state.dead > 0 && state.passed == 0 { return palette.danger }
        if state.dead > 0 || state.stoppedShort { return palette.warning }
        return palette.success
    }

    /// Only a genuine verdict inverts. Stopped and parked are not answers about the
    /// card, so they stay as ordinary console output.
    static func check(_ state: ScreenCheckActivityAttributes.ContentState, palette: NotchPalette) -> Color? {
        switch state.stage {
        case .passed: return palette.success
        case .failed: return palette.danger
        case .noCard, .doubtful: return palette.warning
        default: return nil
        }
    }
}

// MARK: - Run pill

struct TerminalRunPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: RunActivityAttributes.ContentState
    let startedAt: Date
    let label: String

    private var palette: NotchPalette { look.palette }
    private var preferences: NotchLook { look }

    /// True once the run has landed: the panel commits and inverts.
    private var isInverted: Bool { landedPaper != nil }

    private var landedPaper: Color? { TerminalPaper.run(state, palette: palette) }

    /// What the finish was, in one colour.
    private var verdict: Color { landedPaper ?? palette.success }

    private var paper: Color { landedPaper ?? palette.canvas }

    private var ink: Color {
        guard !isInverted else { return palette.canvas }
        switch state.phase {
        case .running: return palette.ink
        case .paused, .wounddown: return palette.warning
        case .stopping: return palette.danger
        case .finished: return palette.ink
        }
    }

    /// Unlit meter cells, which have to survive the inversion too.
    private var emptyCell: Color {
        isInverted ? palette.canvas.opacity(0.28) : palette.grid
    }

    private var promptLine: String {
        switch state.phase {
        case .running: return "checking \(min(state.completed + 1, state.total)) of \(state.total)"
        case .paused: return "paused \(state.completed)/\(state.total)"
        case .stopping: return "stopping \(state.completed)/\(state.total)"
        case .wounddown: return "wound down \(state.completed)/\(state.total)"
        case .finished: return state.stoppedShort ? "stopped \(state.completed)/\(state.total)" : "run complete"
        }
    }

    private var statusWord: String {
        switch state.phase {
        case .running: return "run"
        case .paused: return "hold"
        case .stopping: return "halt"
        case .wounddown: return "parked"
        case .finished: return state.stoppedShort ? "halted" : "done"
        }
    }

    var body: some View {
        switch slot {
        case .lockScreen: lockScreen
        case .expandedLeading: expandedLeading
        case .expandedTrailing: expandedTrailing
        case .expandedBottom: expandedBottom
        case .compactLeading: compactLeading
        case .compactTrailing: compactTrailing
        case .minimal: minimal
        }
    }

    private var lockScreen: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TerminalText(value: "ppsr://\(statusWord)", size: 13, tint: ink.opacity(0.68), tracking: 1.4)
                Spacer(minLength: 4)
                if preferences.showsElapsed {
                    NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                        .font(NotchTypeface.terminal(14))
                        .foregroundStyle(ink.opacity(0.78))
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                TerminalText(value: ">", size: 19, tint: ink.opacity(0.6), tracking: 0)
                TerminalText(value: promptLine, size: 19, tint: ink, rolls: true)
                TerminalCursor(tint: ink, height: 14)
                Spacer(minLength: 0)
            }

            TerminalBlockMeter(
                fraction: state.progress,
                cells: 22,
                ink: ink,
                empty: emptyCell
            )
            .padding(.top, 1)

            if preferences.showsTallies {
                HStack(spacing: 13) {
                    tally("pass", state.passed, ink)
                    tally("dead", state.dead, state.dead > 0 ? deadTint : ink.opacity(0.45))
                    tally("rq", state.requeued, state.requeued > 0 ? ink.opacity(0.7) : ink.opacity(0.45))
                    Spacer(minLength: 0)
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(TerminalBackdrop(paper: paper, raster: isInverted ? palette.canvas : palette.ink))
        // Spoken as one plain sentence: read literally, this pill says
        // "p p s r colon slash slash run, greater than, open bracket".
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.run(state, label: label))
        .widgetURL(RunDeepLink.activeRun)
    }

    /// Dead cards go amber rather than red on a green tube: amber is a genuine
    /// alternate phosphor, and red on green reads as a different machine.
    private var deadTint: Color {
        isInverted ? palette.canvas : palette.warning
    }

    private func tally(_ name: String, _ value: Int, _ tint: Color) -> some View {
        HStack(spacing: 4) {
            TerminalText(value: name, size: 13, tint: tint.opacity(0.75), tracking: 1.1)
            TerminalText(value: TerminalDigits.pad(value), size: 15, tint: tint, rolls: true)
        }
    }

    private var expandedLeading: some View {
        VStack(alignment: .leading, spacing: -1) {
            TerminalText(value: "ppsr://\(statusWord)", size: 12, tint: palette.ink.opacity(0.6), tracking: 1.2)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                TerminalText(value: ">", size: 16, tint: islandInk.opacity(0.55), tracking: 0)
                TerminalText(value: statusWord, size: 16, tint: islandInk)
                TerminalCursor(tint: islandInk, height: 11)
            }
        }
        .padding(.leading, 4)
    }

    /// The island is always pure black, which is already the right paper, so the
    /// island slots never invert — they only change ink.
    private var islandInk: Color {
        switch state.phase {
        case .running: return palette.ink
        case .paused, .wounddown: return palette.warning
        case .stopping: return palette.danger
        case .finished: return verdict
        }
    }

    private var expandedTrailing: some View {
        VStack(alignment: .trailing, spacing: -2) {
            TerminalText(
                value: "\(state.completed)/\(state.total)",
                size: 17,
                tint: islandInk,
                rolls: true
            )
            if preferences.showsElapsed {
                NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                    .font(NotchTypeface.terminal(12))
                    .foregroundStyle(palette.ink.opacity(0.55))
            }
        }
        .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(alignment: .leading, spacing: 5) {
            TerminalBlockMeter(
                fraction: state.progress,
                cells: 20,
                ink: islandInk,
                empty: palette.grid
            )

            HStack(spacing: 11) {
                if preferences.showsTallies {
                    tally("pass", state.passed, palette.ink)
                    tally("dead", state.dead, state.dead > 0 ? palette.warning : palette.ink.opacity(0.45))
                    tally("rq", state.requeued, state.requeued > 0 ? palette.ink.opacity(0.7) : palette.ink.opacity(0.45))
                }
                Spacer(minLength: 0)
                TerminalText(value: state.subheadline, size: 12, tint: palette.ink.opacity(0.5))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.run(state, label: label))
        .widgetURL(RunDeepLink.activeRun)
    }

    private var compactLeading: some View {
        TerminalBlockMeter(
            fraction: state.progress,
            cells: 4,
            ink: islandInk,
            empty: palette.grid,
            height: 11,
            showsBrackets: false
        )
        .frame(width: 22)
    }

    private var compactTrailing: some View {
        TerminalText(value: "\(state.completed)", size: 17, tint: islandInk, rolls: true)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private var minimal: some View {
        TerminalText(value: "\(state.completed)", size: 15, tint: islandInk, rolls: true)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

// MARK: - Screen check pill

struct TerminalScreenCheckPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: ScreenCheckActivityAttributes.ContentState
    let startedAt: Date

    private var palette: NotchPalette { look.palette }
    private var preferences: NotchLook { look }

    /// Only a genuine verdict inverts the panel. Stopped and parked are not
    /// answers about the card, so they stay as ordinary console output.
    private var isInverted: Bool { landedPaper != nil }

    private var landedPaper: Color? { TerminalPaper.check(state, palette: palette) }

    private var paper: Color { landedPaper ?? palette.canvas }

    private var ink: Color {
        if isInverted { return palette.canvas }
        switch state.stage {
        case .stopped: return palette.inkDim
        case .parked: return palette.warning
        default: return palette.ink
        }
    }

    private var islandInk: Color {
        switch state.stage {
        case .passed: palette.success
        case .failed: palette.danger
        case .noCard, .doubtful, .parked: palette.warning
        case .stopped: palette.inkDim
        default: palette.ink
        }
    }

    private var command: String {
        switch state.stage {
        case .reading: "read screen"
        case .escalating: "escalate tier \(state.tier.rawValue)"
        case .cardFound: "card acquired"
        case .filling: "fill form"
        case .submitting: "submit / await"
        case .passed: "verdict: pass"
        case .failed: "verdict: fail"
        case .noCard: "no card found"
        case .doubtful: "read unconfirmed"
        case .stopped: "aborted by user"
        case .parked: "out of time"
        }
    }

    var body: some View {
        switch slot {
        case .lockScreen: lockScreen
        case .expandedLeading: expandedLeading
        case .expandedTrailing: expandedTrailing
        case .expandedBottom: expandedBottom
        case .compactLeading: compactLeading
        case .compactTrailing: compactTrailing
        case .minimal: minimal
        }
    }

    private var lockScreen: some View {
        // The stop control sits in its own column rather than on a row of its own:
        // one row fewer keeps the expanded island inside the height the system
        // allows it, and it leaves the written part as a single block that
        // VoiceOver can read as one sentence without swallowing the button.
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    TerminalText(value: "ppsr://check", size: 13, tint: ink.opacity(0.68), tracking: 1.4)
                    Spacer(minLength: 4)
                    if preferences.showsElapsed {
                        NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                            .font(NotchTypeface.terminal(14))
                            .foregroundStyle(ink.opacity(0.78))
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    TerminalText(value: ">", size: 19, tint: ink.opacity(0.6), tracking: 0)
                    TerminalText(value: command, size: 19, tint: ink)
                    if !state.stage.isSettled {
                        TerminalCursor(tint: ink, height: 14)
                    }
                    Spacer(minLength: 0)
                }

                stepBlocks(ink: ink, empty: isInverted ? palette.canvas.opacity(0.28) : palette.grid)
                    .padding(.top, 1)

                TerminalText(value: state.subheadline, size: 13, tint: ink.opacity(0.72))
                    .lineLimit(2)
                    .padding(.top, 1)

                if state.tier.leftTheDevice {
                    TerminalPrivacyNotice(tint: ink.opacity(0.55))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(NotchSpeech.check(state))

            if !state.stage.isSettled {
                TerminalStopButton(ink: ink, paper: palette.canvas)
            } else if state.offersContinue {
                TerminalContinueButton(ink: ink, paper: palette.canvas)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(TerminalBackdrop(paper: paper, raster: isInverted ? palette.canvas : palette.ink))
    }

    /// The five-step chain as hard blocks, so it is obvious which link it stopped at.
    private func stepBlocks(ink: Color, empty: Color) -> some View {
        HStack(spacing: 3) {
            TerminalText(value: "[", size: 15, tint: ink.opacity(0.7), tracking: 0)
            HStack(spacing: 2.5) {
                ForEach(1...ScreenCheckActivityAttributes.Stage.totalSteps, id: \.self) { step in
                    Rectangle()
                        .fill(step <= state.stage.stepIndex ? ink : empty)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 7)
            TerminalText(value: "]", size: 15, tint: ink.opacity(0.7), tracking: 0)
            TerminalText(value: "\(state.stage.stepIndex)/\(ScreenCheckActivityAttributes.Stage.totalSteps)", size: 13, tint: ink.opacity(0.7), rolls: true)
        }
    }

    private var expandedLeading: some View {
        VStack(alignment: .leading, spacing: -1) {
            TerminalText(value: "ppsr://check", size: 12, tint: palette.ink.opacity(0.6), tracking: 1.2)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                TerminalText(value: ">", size: 16, tint: islandInk.opacity(0.55), tracking: 0)
                TerminalText(value: state.stageWord, size: 16, tint: islandInk)
                if !state.stage.isSettled {
                    TerminalCursor(tint: islandInk, height: 11)
                }
            }
        }
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        VStack(alignment: .trailing, spacing: -2) {
            TerminalText(
                value: "\(state.stage.stepIndex)/\(ScreenCheckActivityAttributes.Stage.totalSteps)",
                size: 17,
                tint: islandInk,
                rolls: true
            )
            if preferences.showsElapsed {
                NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                    .font(NotchTypeface.terminal(12))
                    .foregroundStyle(palette.ink.opacity(0.55))
            }
        }
        .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                stepBlocks(ink: islandInk, empty: palette.grid)

                TerminalText(value: state.subheadline, size: 12, tint: palette.ink.opacity(0.62))
                    .lineLimit(1)

                if state.tier.leftTheDevice {
                    TerminalPrivacyNotice(tint: palette.ink.opacity(0.5))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(NotchSpeech.check(state))

            if !state.stage.isSettled {
                TerminalStopButton(ink: palette.ink, paper: palette.canvas)
            } else if state.offersContinue {
                TerminalContinueButton(ink: palette.ink, paper: palette.canvas)
            }
        }
        .padding(.horizontal, 4)
    }

    private var compactLeading: some View {
        HStack(spacing: 2.5) {
            ForEach(1...ScreenCheckActivityAttributes.Stage.totalSteps, id: \.self) { step in
                Rectangle()
                    .fill(step <= state.stage.stepIndex ? islandInk : palette.grid)
                    .frame(width: 2.5, height: 11)
            }
        }
    }

    private var compactTrailing: some View {
        TerminalText(value: state.stageWord, size: 15, tint: islandInk)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(maxWidth: 58)
    }

    private var minimal: some View {
        TerminalText(
            value: "\(state.stage.stepIndex)",
            size: 15,
            tint: islandInk,
            rolls: true
        )
    }
}

// MARK: - Standby pill

struct TerminalStandbyPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: StandbyActivityAttributes.ContentState

    private var palette: NotchPalette { look.palette }
    private var preferences: NotchLook { look }

    private var ink: Color { state.isLive ? palette.ink : palette.warning }

    /// True when there is a line and the user has asked to see it.
    private var showsLine: Bool { state.hasLine && preferences.showsNewestLine }

    var body: some View {
        switch slot {
        case .lockScreen: lockScreen
        case .expandedLeading: expandedLeading
        case .expandedTrailing: expandedTrailing
        case .expandedBottom: expandedBottom
        case .compactLeading: compactLeading
        case .compactTrailing: compactTrailing
        case .minimal: minimal
        }
    }

    private var lockScreen: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TerminalText(value: "ppsr://clip", size: 13, tint: ink.opacity(0.68), tracking: 1.4)
                Spacer(minLength: 4)
                TerminalText(value: state.isLive ? "live" : "parked", size: 13, tint: ink.opacity(0.8), tracking: 1.2)
            }

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                TerminalText(value: ">", size: 19, tint: ink.opacity(0.6), tracking: 0)
                TerminalText(value: "\(TerminalDigits.pad(state.workingCount)) ready", size: 19, tint: ink, rolls: true)
                TerminalCursor(tint: ink, height: 14)
                Spacer(minLength: 0)
            }

            if showsLine {
                terminalLine
            }

            TerminalText(value: state.subheadline, size: 13, tint: ink.opacity(0.66))
                .lineLimit(2)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(TerminalBackdrop(paper: palette.canvas, raster: ink))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.standby(state))
        .widgetURL(RunDeepLink.oneTapList)
    }

    /// The newest line as a console record: brand tag, then the line itself.
    private var terminalLine: some View {
        HStack(spacing: 7) {
            TerminalText(value: state.brand ?? NotchBrandMark.word(for: state.newestLine), size: 13, tint: palette.canvas, tracking: 1)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Rectangle().fill(ink.opacity(0.85)))

            TerminalText(value: state.newestLine, size: 16, tint: ink, tracking: 1.4)
                .lineLimit(1)
                .minimumScaleFactor(0.65)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            Rectangle()
                .stroke(ink.opacity(0.35), lineWidth: 1)
        )
    }

    private var expandedLeading: some View {
        VStack(alignment: .leading, spacing: -1) {
            TerminalText(value: "ppsr://clip", size: 12, tint: palette.ink.opacity(0.6), tracking: 1.2)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                TerminalText(value: ">", size: 16, tint: ink.opacity(0.55), tracking: 0)
                TerminalText(value: "\(TerminalDigits.pad(state.workingCount)) ready", size: 16, tint: ink, rolls: true)
            }
        }
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        TerminalText(value: state.isLive ? "live" : "parked", size: 14, tint: ink, tracking: 1.2)
            .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showsLine {
                terminalLine
            }
            TerminalText(value: state.subheadline, size: 12, tint: ink.opacity(0.6))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.standby(state))
        .widgetURL(RunDeepLink.oneTapList)
    }

    private var compactLeading: some View {
        TerminalCursor(tint: ink, height: 11)
    }

    private var compactTrailing: some View {
        TerminalText(value: TerminalDigits.pad(state.workingCount), size: 17, tint: ink, rolls: true)
            // Padded digits are wider than the raw number, so this sliver runs out
            // of room sooner than the others. Shrink rather than clip.
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    private var minimal: some View {
        TerminalText(value: TerminalDigits.pad(state.workingCount), size: 15, tint: ink, rolls: true)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

// MARK: - Copied card pill

/// The card on the clipboard, as console output.
///
/// A terminal is the one place a card number has always looked at home: fixed
/// cells, wide tracking, nothing proportional to misread. The number is printed
/// after a prompt with the block cursor sitting at the end of it, the way a value
/// you have just been handed sits in a shell.
///
/// It does not invert. Inversion is this style's language for "a run has landed",
/// and reusing it for a clipboard event would make a copy look like a verdict.
struct TerminalCopiedCardPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: CopiedCardActivityAttributes.ContentState
    /// A fit other than the look's own, for the gallery. `nil` everywhere else.
    var fit: NotchCardFit?

    private var palette: NotchPalette { look.palette }
    private var ink: Color { palette.ink }

    // See `notchCardSpeech`: the compact slivers and the circle draw digits, and
    // nothing was stopping VoiceOver reading them out.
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TerminalText(value: "ppsr://clip", size: 13, tint: ink.opacity(0.68), tracking: 1.4)
                Spacer(minLength: 4)
                countdown(size: 13)
            }

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                TerminalText(value: ">", size: 17, tint: ink.opacity(0.6), tracking: 0)
                TerminalText(value: "\(state.brand) copied", size: 17, tint: palette.highlight, tracking: 1.2)
                Spacer(minLength: 0)
            }

            record(for: .lockScreen)

            TerminalCopiedCardActions(number: state.number, ink: ink, paper: palette.canvas)

            TerminalText(value: state.subheadline, size: 13, tint: ink.opacity(0.66))
                .lineLimit(2)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(TerminalBackdrop(paper: palette.canvas, raster: ink))
        .notchBudget(.lockScreen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.copiedCard(state))
        .widgetURL(RunDeepLink.oneTapList)
    }

    /// The card itself, printed in a bordered console record.
    ///
    /// Takes the slot rather than reading the outer one so every surface asks the
    /// state the same question in the same place.
    private func record(for slot: NotchSlot) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                TerminalText(
                    value: state.number(for: slot),
                    size: state.numberPoint(for: slot, look: look),
                    tint: ink,
                    tracking: 1.6
                )
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                TerminalCursor(tint: ink, height: 13)
                Spacer(minLength: 0)
            }

            HStack(spacing: 12) {
                TerminalField(
                    label: "exp",
                    value: state.expiry,
                    ink: ink,
                    size: state.fieldPoint(for: slot, look: look)
                )
                TerminalField(
                    label: "cvv",
                    value: state.code(for: slot),
                    ink: palette.highlight,
                    size: state.fieldPoint(for: slot, look: look)
                )
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            Rectangle()
                .stroke(ink.opacity(0.35), lineWidth: 1)
        )
    }

    private func countdown(size: CGFloat) -> some View {
        NotchCountdown(from: state.copiedAt, until: state.expiresAt)
            .font(NotchTypeface.terminal(size))
            .tracking(1.2)
            .foregroundStyle(palette.highlight)
            .accessibilityHidden(true)
    }

    private var expandedLeading: some View {
        VStack(alignment: .leading, spacing: -1) {
            TerminalText(value: "ppsr://clip", size: 12, tint: ink.opacity(0.6), tracking: 1.2)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                TerminalText(value: ">", size: 16, tint: ink.opacity(0.55), tracking: 0)
                TerminalText(value: state.brand, size: 16, tint: palette.highlight, tracking: 1.2)
            }
        }
        .notchBudget(.expandedLeading)
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        countdown(size: 15)
            .notchBudget(.expandedTrailing)
            .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(alignment: .leading, spacing: 5) {
            record(for: .expandedBottom)
            TerminalText(value: "clears on its own, or on the next copy", size: 12, tint: ink.opacity(0.6))
                .lineLimit(1)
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

    /// One sliver of the collapsed island, set in the console face.
    ///
    /// The choice of what to show belongs to `NotchCardFitPlanner` and is shared
    /// with the other two styles; only the typeface is Terminal's.
    @ViewBuilder
    private func sliver(_ piece: NotchSliverPiece, plan: NotchSliverPlan, slot: NotchSlot) -> some View {
        switch piece {
        case .glyph:
            TerminalCursor(tint: palette.highlight, height: 11)
        case .text(let value):
            TerminalText(value: value, size: plan.fontSize, tint: ink, tracking: max(0, plan.tracking + 0.8))
                .notchTightBudget(slot)
        case .stack(let lines):
            NotchSliverStack(lines: lines) { line in
                TerminalText(
                    value: line.text,
                    size: line.size,
                    // A card of its own colour when the sliver is holding several.
                    tint: line.tint(in: palette, key: palette.highlight, plain: ink),
                    tracking: max(0, line.tracking + 0.6)
                )
            }
        case .brickPair(let digits, let codes):
            // Terminal's signature green stands in for the blue here, by design:
            // a blue field inside a phosphor console reads as a rendering fault.
            NotchBrickPair(digits: digits, codes: codes, lineAdvance: look.face.lineHeight) { line in
                TerminalText(
                    value: line.text,
                    size: line.size,
                    tint: line.tint(in: palette, key: palette.highlight, plain: ink),
                    tracking: max(0, line.tracking + 0.6)
                )
            }
        case .countdown:
            NotchCountdown(from: state.copiedAt, until: state.expiresAt)
                .font(NotchTypeface.terminal(plan.fontSize))
                .foregroundStyle(palette.highlight)
                .notchTightBudget(slot)
        case .none:
            EmptyView()
        }
    }

    /// The circle beside the island, carrying the card rather than a cursor.
    ///
    /// See `NotchLensDial` for why this is the closest thing to the camera lens
    /// an app is allowed to draw on, and why that is as far as it goes.
    @ViewBuilder
    private var minimal: some View {
        if state.hasCard {
            NotchLensDial(step: state.lensStep(look: look), tint: palette.highlight, track: palette.grid) { step in
                TerminalText(value: step.text, size: step.size, tint: palette.ink, tracking: 0.5)
            }
        } else {
            TerminalCursor(tint: palette.highlight, height: 12)
        }
    }
}

/// A labelled console field: `exp 09/29`.
struct TerminalField: View {
    let label: String
    let value: String
    let ink: Color
    /// The value's point size, so the big-surface size control reaches these too.
    ///
    /// Defaulted rather than required: the run and screen-check pills use this field
    /// as well, and their sizes are not the user's to move.
    var size: CGFloat = 15

    var body: some View {
        HStack(spacing: 4) {
            TerminalText(value: label, size: 12, tint: ink.opacity(0.55), tracking: 1)
            TerminalText(value: value, size: size, tint: ink, tracking: 1.2)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}
