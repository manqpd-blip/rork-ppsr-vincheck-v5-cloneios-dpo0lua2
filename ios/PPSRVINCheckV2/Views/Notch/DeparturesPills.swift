import SwiftUI
import WidgetKit

/// Departures: a split-flap board.
///
/// The one object built for the job this app keeps asking of a 50-point strip —
/// fitting a long string into a narrow bay. Amber board lettering on near-black,
/// each field sitting in its own bay with the flap seam ruled across the middle
/// of it, and figures that flap over rather than fade when they change.
///
/// It is also the style that draws a card largest. Its figures advance at 0.543
/// of the point size against the system face's 0.6, and it carries a taller cap
/// height, so the same sixteen digits across the same strip come out bigger here
/// than in any other style. That is not decoration; it is the reason this style
/// exists, and `NotchCardFitPlanner.face` is what turns it into actual points.
///
/// Nothing here loops. The only per-second motion is the self-driving clock, and
/// the only animated moments are the ones the system honours: rolling figures and
/// snapped text swaps.

// MARK: - Parts

/// Board lettering.
///
/// Always upper case — a split-flap has one alphabet and this is it.
struct DeparturesText: View {
    let value: String
    var size: CGFloat = 13
    var tint: Color
    var tracking: CGFloat = 0.6
    /// True for figures that should flap over rather than blur when they change.
    var flaps: Bool = false

    var body: some View {
        Text(value.uppercased())
            .font(NotchTypeface.board(size))
            .tracking(tracking)
            .foregroundStyle(tint)
            .contentTransition(flaps ? .numericText() : .identity)
    }
}

/// The seam a split flap turns on, ruled across the middle of a bay.
///
/// A `Shape`, so the layout system hands it its rect. Nothing inside a Live
/// Activity may measure itself — a `GeometryReader` anywhere in one collapses the
/// whole pill to 64 points.
nonisolated struct DeparturesSeam: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(CGRect(x: rect.minX, y: rect.midY - 0.25, width: rect.width, height: 0.5))
        return path
    }
}

/// One bay of the board: a recessed cell with the flap seam across it.
struct DeparturesBay<Content: View>: View {
    let palette: NotchPalette
    var padding: CGFloat = 6
    var radius: CGFloat = 3
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal, padding)
            .padding(.vertical, padding * 0.6)
            .background(
                RoundedRectangle(cornerRadius: radius)
                    .fill(palette.panel)
                    .overlay(DeparturesSeam().fill(palette.canvas.opacity(0.9)))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius)
                            .stroke(palette.grid, lineWidth: 0.5)
                    )
            )
    }
}

/// The board behind a Lock Screen pill: dark casing, a lit header rule, and the
/// faint vertical ruling between bays that every real board has.
struct DeparturesBackdrop: View {
    let palette: NotchPalette

    var body: some View {
        ZStack(alignment: .top) {
            palette.canvas

            LinearGradient(
                colors: [palette.ink.opacity(0.09), .clear],
                startPoint: .top,
                endPoint: .center
            )

            Rectangle()
                .fill(palette.accent.opacity(0.85))
                .frame(height: 1.2)
        }
        .allowsHitTesting(false)
    }
}

/// Progress as a row of flaps that have already turned.
struct DeparturesFlapMeter: View {
    let fraction: Double
    var cells: Int = 18
    let palette: NotchPalette
    let ink: Color
    var height: CGFloat = 7

    /// At least one turned flap once anything has happened, so a run that has
    /// genuinely started never looks like one that has not.
    private var turned: Int {
        guard fraction > 0 else { return 0 }
        return max(1, min(cells, Int((Double(cells) * fraction).rounded(.down))))
    }

    var body: some View {
        HStack(spacing: 1.5) {
            ForEach(Array(0..<max(1, cells)), id: \.self) { index in
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(index < turned ? ink : palette.grid)
                    .overlay(DeparturesSeam().fill(palette.canvas.opacity(0.7)))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: height)
    }
}

/// A labelled bay: a small caption over the value, the way a board heads its
/// columns.
struct DeparturesField: View {
    let label: String
    let value: String
    let palette: NotchPalette
    let ink: Color
    /// The value's point size, so the big-surface size control reaches these too.
    var size: CGFloat = 15

    var body: some View {
        DeparturesBay(palette: palette, padding: 5) {
            VStack(alignment: .leading, spacing: -1) {
                DeparturesText(value: label, size: 9, tint: palette.inkDim, tracking: 1.2)
                DeparturesText(value: value, size: size, tint: ink, tracking: 0.8, flaps: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }
}

// MARK: - Run pill

struct DeparturesRunPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: RunActivityAttributes.ContentState
    let startedAt: Date
    let label: String

    private var palette: NotchPalette { look.palette }
    private var preferences: NotchLook { look }

    private var ink: Color {
        switch state.phase {
        case .running: palette.ink
        case .paused, .wounddown: palette.warning
        case .stopping: palette.danger
        case .finished: state.dead > 0 && state.passed == 0 ? palette.danger : palette.success
        }
    }

    /// A board announces status in one word, in its own column.
    private var statusWord: String {
        switch state.phase {
        case .running: "on time"
        case .paused: "held"
        case .stopping: "cancelling"
        case .wounddown: "final call"
        case .finished: state.stoppedShort ? "cancelled" : "arrived"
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
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                DeparturesText(value: label, size: 12, tint: palette.inkDim, tracking: 1.6)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if preferences.showsElapsed {
                    NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                        .font(NotchTypeface.board(14))
                        .foregroundStyle(palette.inkDim)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                DeparturesBay(palette: palette) {
                    DeparturesText(value: "\(state.completed)", size: 30, tint: ink, tracking: 1, flaps: true)
                }
                DeparturesText(value: "of \(state.total)", size: 15, tint: palette.inkDim, tracking: 1)
                Spacer(minLength: 0)
                DeparturesText(value: statusWord, size: 16, tint: ink, tracking: 1.6)
            }

            DeparturesFlapMeter(fraction: state.progress, cells: 20, palette: palette, ink: ink)

            if preferences.showsTallies {
                HStack(spacing: 6) {
                    tally("pass", state.passed, palette.success)
                    tally("dead", state.dead, state.dead > 0 ? palette.danger : palette.inkDim)
                    tally("rq", state.requeued, state.requeued > 0 ? palette.warning : palette.inkDim)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(DeparturesBackdrop(palette: palette))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.run(state, label: label))
        .widgetURL(RunDeepLink.activeRun)
    }

    private func tally(_ name: String, _ value: Int, _ tint: Color) -> some View {
        DeparturesBay(palette: palette, padding: 5) {
            HStack(spacing: 4) {
                DeparturesText(value: name, size: 10, tint: palette.inkDim, tracking: 1)
                DeparturesText(value: "\(value)", size: 14, tint: tint, flaps: true)
            }
        }
    }

    private var expandedLeading: some View {
        VStack(alignment: .leading, spacing: -2) {
            DeparturesText(value: statusWord, size: 11, tint: palette.inkDim, tracking: 1.4)
            DeparturesText(value: "\(state.completed)", size: 22, tint: ink, flaps: true)
        }
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        VStack(alignment: .trailing, spacing: -2) {
            DeparturesText(value: "of \(state.total)", size: 13, tint: palette.inkDim, tracking: 1)
            if preferences.showsElapsed {
                NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                    .font(NotchTypeface.board(12))
                    .foregroundStyle(palette.inkDim)
            }
        }
        .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(alignment: .leading, spacing: 6) {
            DeparturesFlapMeter(fraction: state.progress, cells: 18, palette: palette, ink: ink)

            HStack(spacing: 6) {
                if preferences.showsTallies {
                    tally("pass", state.passed, palette.success)
                    tally("dead", state.dead, state.dead > 0 ? palette.danger : palette.inkDim)
                    tally("rq", state.requeued, state.requeued > 0 ? palette.warning : palette.inkDim)
                }
                Spacer(minLength: 0)
                DeparturesText(value: state.subheadline, size: 11, tint: palette.inkDim)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.run(state, label: label))
        .widgetURL(RunDeepLink.activeRun)
    }

    private var compactLeading: some View {
        DeparturesFlapMeter(fraction: state.progress, cells: 4, palette: palette, ink: ink, height: 11)
            .frame(width: 22)
    }

    private var compactTrailing: some View {
        DeparturesText(value: "\(state.completed)", size: 18, tint: ink, flaps: true)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private var minimal: some View {
        DeparturesText(value: "\(state.completed)", size: 16, tint: ink, flaps: true)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

// MARK: - Screen check pill

struct DeparturesScreenCheckPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: ScreenCheckActivityAttributes.ContentState
    let startedAt: Date

    private var palette: NotchPalette { look.palette }
    private var preferences: NotchLook { look }

    private var ink: Color {
        switch state.stage {
        case .passed: palette.success
        case .failed: palette.danger
        case .noCard, .doubtful, .parked: palette.warning
        case .stopped: palette.inkDim
        default: palette.ink
        }
    }

    /// Board language: a check is a service working its way down the board.
    private var boardWord: String {
        switch state.stage {
        case .reading: "reading"
        case .escalating: "tier \(state.tier.rawValue)"
        case .cardFound: "boarding"
        case .filling: "boarding"
        case .submitting: "departed"
        case .passed: "arrived"
        case .failed: "cancelled"
        case .noCard: "no service"
        case .doubtful: "unconfirmed"
        case .stopped: "withdrawn"
        case .parked: "delayed"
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
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    DeparturesText(value: "card check", size: 12, tint: palette.inkDim, tracking: 1.6)
                    Spacer(minLength: 4)
                    if preferences.showsElapsed {
                        NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                            .font(NotchTypeface.board(14))
                            .foregroundStyle(palette.inkDim)
                    }
                }

                DeparturesBay(palette: palette) {
                    DeparturesText(value: boardWord, size: 24, tint: ink, tracking: 1.4, flaps: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }

                stepFlaps(ink: ink)

                DeparturesText(value: state.subheadline, size: 12, tint: palette.inkDim)
                    .lineLimit(2)

                if state.tier.leftTheDevice {
                    DeparturesPrivacyNotice(palette: palette)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(NotchSpeech.check(state))

            if !state.stage.isSettled {
                DeparturesStopButton(palette: palette)
            } else if state.offersContinue {
                DeparturesContinueButton(palette: palette)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(DeparturesBackdrop(palette: palette))
    }

    /// The five-step chain as flaps, so it is obvious where it stopped.
    private func stepFlaps(ink: Color) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(1...ScreenCheckActivityAttributes.Stage.totalSteps, id: \.self) { step in
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(step <= state.stage.stepIndex ? ink : palette.grid)
                        .overlay(DeparturesSeam().fill(palette.canvas.opacity(0.7)))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 7)

            DeparturesText(
                value: "\(state.stage.stepIndex)/\(ScreenCheckActivityAttributes.Stage.totalSteps)",
                size: 12,
                tint: palette.inkDim,
                flaps: true
            )
        }
    }

    private var expandedLeading: some View {
        VStack(alignment: .leading, spacing: -2) {
            DeparturesText(value: "check", size: 11, tint: palette.inkDim, tracking: 1.4)
            DeparturesText(value: boardWord, size: 17, tint: ink, tracking: 1, flaps: true)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        VStack(alignment: .trailing, spacing: -2) {
            DeparturesText(
                value: "\(state.stage.stepIndex)/\(ScreenCheckActivityAttributes.Stage.totalSteps)",
                size: 17,
                tint: ink,
                flaps: true
            )
            if preferences.showsElapsed {
                NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                    .font(NotchTypeface.board(12))
                    .foregroundStyle(palette.inkDim)
            }
        }
        .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                stepFlaps(ink: ink)

                DeparturesText(value: state.subheadline, size: 11, tint: palette.inkDim)
                    .lineLimit(1)

                if state.tier.leftTheDevice {
                    DeparturesPrivacyNotice(palette: palette)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(NotchSpeech.check(state))

            if !state.stage.isSettled {
                DeparturesStopButton(palette: palette)
            } else if state.offersContinue {
                DeparturesContinueButton(palette: palette)
            }
        }
        .padding(.horizontal, 4)
    }

    private var compactLeading: some View {
        HStack(spacing: 2) {
            ForEach(1...ScreenCheckActivityAttributes.Stage.totalSteps, id: \.self) { step in
                Rectangle()
                    .fill(step <= state.stage.stepIndex ? ink : palette.grid)
                    .frame(width: 2.5, height: 11)
            }
        }
    }

    private var compactTrailing: some View {
        DeparturesText(value: state.stageWord, size: 16, tint: ink, tracking: 0.4)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(maxWidth: 58)
    }

    private var minimal: some View {
        DeparturesText(value: "\(state.stage.stepIndex)", size: 16, tint: ink, flaps: true)
    }
}

// MARK: - Standby pill

struct DeparturesStandbyPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: StandbyActivityAttributes.ContentState

    private var palette: NotchPalette { look.palette }
    private var preferences: NotchLook { look }

    private var ink: Color { state.isLive ? palette.ink : palette.warning }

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
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                DeparturesText(value: "waiting to board", size: 12, tint: palette.inkDim, tracking: 1.6)
                Spacer(minLength: 4)
                DeparturesText(value: state.isLive ? "on time" : "delayed", size: 12, tint: ink, tracking: 1.4)
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                DeparturesBay(palette: palette) {
                    DeparturesText(value: "\(state.workingCount)", size: 30, tint: ink, flaps: true)
                }
                DeparturesText(value: "ready", size: 15, tint: palette.inkDim, tracking: 1.2)
                Spacer(minLength: 0)
            }

            if showsLine {
                boardLine
            }

            DeparturesText(value: state.subheadline, size: 12, tint: palette.inkDim)
                .lineLimit(2)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(DeparturesBackdrop(palette: palette))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.standby(state))
        .widgetURL(RunDeepLink.oneTapList)
    }

    /// The newest card as a board row: carrier tag, then the line.
    private var boardLine: some View {
        DeparturesBay(palette: palette) {
            HStack(spacing: 8) {
                DeparturesText(
                    value: state.brand ?? NotchBrandMark.word(for: state.newestLine),
                    size: 12,
                    tint: palette.canvas,
                    tracking: 1
                )
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 2).fill(ink))

                DeparturesText(value: state.newestLine, size: 17, tint: ink, tracking: 1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)

                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var expandedLeading: some View {
        VStack(alignment: .leading, spacing: -2) {
            DeparturesText(value: "ready", size: 11, tint: palette.inkDim, tracking: 1.4)
            DeparturesText(value: "\(state.workingCount)", size: 22, tint: ink, flaps: true)
        }
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        DeparturesText(value: state.isLive ? "on time" : "delayed", size: 13, tint: ink, tracking: 1.2)
            .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showsLine {
                boardLine
            }
            DeparturesText(value: state.subheadline, size: 11, tint: palette.inkDim)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.standby(state))
        .widgetURL(RunDeepLink.oneTapList)
    }

    private var compactLeading: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(ink)
            .overlay(DeparturesSeam().fill(palette.canvas))
            .frame(width: 7, height: 11)
    }

    private var compactTrailing: some View {
        DeparturesText(value: "\(state.workingCount)", size: 18, tint: ink, flaps: true)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    private var minimal: some View {
        DeparturesText(value: "\(state.workingCount)", size: 16, tint: ink, flaps: true)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

// MARK: - Copied card pill

/// The card on the clipboard, as a departure board.
///
/// This is the style's reason for existing. A board's whole design problem is
/// getting a long string into a narrow bay legibly, which is exactly the problem
/// a sixteen-digit number poses to a 50-point sliver — and the condensed board
/// face solves it with more height per point than any other face here.
struct DeparturesCopiedCardPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: CopiedCardActivityAttributes.ContentState
    /// A fit other than the look's own, for the gallery. `nil` everywhere else.
    var fit: NotchCardFit?

    private var palette: NotchPalette { look.palette }
    private var ink: Color { palette.ink }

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
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                DeparturesText(value: "\(state.brand) copied", size: 12, tint: palette.highlight, tracking: 1.6)
                Spacer(minLength: 4)
                countdown(size: 13)
            }

            board(for: .lockScreen)

            DeparturesCopiedCardActions(number: state.number, palette: palette)

            DeparturesText(value: state.subheadline, size: 12, tint: palette.inkDim)
                .lineLimit(2)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(DeparturesBackdrop(palette: palette))
        .notchBudget(.lockScreen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.copiedCard(state))
        .widgetURL(RunDeepLink.oneTapList)
    }

    /// The card itself, as a board row: the number in its own wide bay with the
    /// two code bays standing beside it.
    private func board(for slot: NotchSlot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            DeparturesBay(palette: palette) {
                HStack(spacing: 0) {
                    DeparturesText(
                        value: state.number(for: slot),
                        size: state.numberPoint(for: slot, look: look),
                        tint: ink,
                        tracking: 1,
                        flaps: true
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                DeparturesField(
                    label: "exp",
                    value: state.expiry,
                    palette: palette,
                    ink: ink,
                    size: state.fieldPoint(for: slot, look: look)
                )
                DeparturesField(
                    label: "cvv",
                    value: state.code(for: slot),
                    palette: palette,
                    ink: palette.highlight,
                    size: state.fieldPoint(for: slot, look: look)
                )
                Spacer(minLength: 0)
            }
        }
    }

    private func countdown(size: CGFloat) -> some View {
        NotchCountdown(from: state.copiedAt, until: state.expiresAt)
            .font(NotchTypeface.board(size))
            .tracking(1)
            .foregroundStyle(palette.highlight)
            .accessibilityHidden(true)
    }

    private var expandedLeading: some View {
        VStack(alignment: .leading, spacing: -2) {
            DeparturesText(value: "copied", size: 11, tint: palette.inkDim, tracking: 1.4)
            DeparturesText(value: state.brand, size: 17, tint: palette.highlight, tracking: 1)
        }
        .notchBudget(.expandedLeading)
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        countdown(size: 16)
            .notchBudget(.expandedTrailing)
            .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(alignment: .leading, spacing: 5) {
            board(for: .expandedBottom)
            DeparturesText(value: "clears on its own, or on the next copy", size: 11, tint: palette.inkDim)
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

    /// One sliver of the collapsed island, set in board lettering.
    ///
    /// What to show belongs to `NotchCardFitPlanner` and is shared with the other
    /// three styles; only the face is this one's. The sizes it comes back with are
    /// this style's own, because the planner measures against the active face.
    @ViewBuilder
    private func sliver(_ piece: NotchSliverPiece, plan: NotchSliverPlan, slot: NotchSlot) -> some View {
        switch piece {
        case .glyph:
            RoundedRectangle(cornerRadius: 1)
                .fill(palette.highlight)
                .overlay(DeparturesSeam().fill(palette.canvas))
                .frame(width: 7, height: 11)
        case .text(let value):
            DeparturesText(value: value, size: plan.fontSize, tint: ink, tracking: max(0, plan.tracking))
                .notchTightBudget(slot)
        case .stack(let lines):
            NotchSliverStack(lines: lines) { line in
                DeparturesText(
                    value: line.text,
                    size: line.size,
                    tint: line.tint(in: palette, key: palette.highlight, plain: ink),
                    tracking: max(0, line.tracking)
                )
            }
        case .brickPair(let digits, let codes):
            NotchBrickPair(digits: digits, codes: codes, lineAdvance: look.face.lineHeight) { line in
                DeparturesText(
                    value: line.text,
                    size: line.size,
                    tint: line.tint(in: palette, key: palette.highlight, plain: ink),
                    tracking: max(0, line.tracking)
                )
            }
        case .countdown:
            NotchCountdown(from: state.copiedAt, until: state.expiresAt)
                .font(NotchTypeface.board(plan.fontSize))
                .foregroundStyle(palette.highlight)
                .notchTightBudget(slot)
        case .none:
            EmptyView()
        }
    }

    /// The circle beside the island, carrying the card.
    @ViewBuilder
    private var minimal: some View {
        if state.hasCard {
            NotchLensDial(step: state.lensStep(look: look), tint: palette.highlight, track: palette.grid) { step in
                DeparturesText(value: step.text, size: step.size, tint: palette.ink, tracking: 0.2)
            }
        } else {
            RoundedRectangle(cornerRadius: 1)
                .fill(palette.highlight)
                .overlay(DeparturesSeam().fill(palette.canvas))
                .frame(width: 8, height: 12)
        }
    }
}
