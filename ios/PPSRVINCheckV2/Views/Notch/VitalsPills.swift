import SwiftUI
import WidgetKit

/// Vitals Monitor: a clinical patient monitor.
///
/// A mint heartbeat trace over a faint measuring grid, with counts set in a
/// dot-matrix display face. The waveform is not decoration — its shape is built
/// from the real tallies, so a batch with three dead cards genuinely looks
/// different from one with thirty.
///
/// Nothing here loops. The trace is a still picture of the run that redraws when
/// the figures move; the only per-second motion is the self-driving clock.

// MARK: - Waveform

/// One beat of the trace.
nonisolated enum VitalsBeat: Hashable, Sendable {
    /// A pass: the full sharp complex.
    case spike
    /// A dead card: a flat notch below the baseline.
    case notch
    /// A requeue: a small secondary bump.
    case bump
    /// Nothing yet.
    case flat
}

/// Turns tallies into a beat sequence.
nonisolated enum VitalsBeats {
    /// The batch run's outcomes as beats.
    static func run(passed: Int, dead: Int, requeued: Int, capacity: Int) -> [VitalsBeat] {
        distribute(
            [(.spike, max(0, passed)), (.notch, max(0, dead)), (.bump, max(0, requeued))],
            capacity: capacity
        )
    }

    /// Scales the tallies down to the slots available, then spreads them out.
    ///
    /// Spread rather than grouped: three dead cards in a batch of forty should read
    /// as three notches placed across the trace, not a block at one end, so the
    /// silhouette of the pill changes meaningfully as the run goes on.
    static func distribute(_ buckets: [(VitalsBeat, Int)], capacity: Int) -> [VitalsBeat] {
        let total = buckets.reduce(0) { $0 + $1.1 }
        guard total > 0, capacity > 0 else { return [] }

        let present = buckets.filter { $0.1 > 0 }

        // Never fewer slots than there are kinds of outcome. Every outcome keeps a
        // beat below, so asking for fewer slots than kinds left the surplus with
        // nowhere to go and the trace silently dropped it — a dead card that
        // genuinely happened would vanish off the end. `VitalsTrace` makes room for
        // whatever it is handed, so widening here is safe.
        let slots = min(total, max(capacity, present.count))

        var scaled: [(beat: VitalsBeat, count: Int)] = present.map { bucket in
            let share = Double(bucket.1) / Double(total) * Double(slots)
            // Anything that actually happened keeps at least one beat, so a single
            // dead card in a large batch is never rounded out of existence.
            return (bucket.0, max(1, Int(share.rounded())))
        }

        // Rounding every non-empty bucket up can overshoot the slots available;
        // trim from whichever bucket is largest. Since `slots` is never below the
        // number of buckets, a surplus always leaves at least one bucket above 1 to
        // take from, so this settles on exactly `slots` beats every time.
        var overflow = scaled.reduce(0) { $0 + $1.count } - slots
        while overflow > 0 {
            let trimmable = scaled.indices.filter { scaled[$0].count > 1 }
            guard let index = trimmable.max(by: { scaled[$0].count < scaled[$1].count }) else { break }
            scaled[index].count -= 1
            overflow -= 1
        }

        let outputCount = scaled.reduce(0) { $0 + $1.count }
        guard outputCount > 0 else { return [] }

        var placed = [Int](repeating: 0, count: scaled.count)
        var output: [VitalsBeat] = []
        output.reserveCapacity(outputCount)

        // At each slot, take from whichever bucket has fallen furthest behind its
        // share. Deterministic, so the same tallies always draw the same trace.
        for step in 1...outputCount {
            var bestIndex = -1
            var bestDeficit = -Double.infinity
            for index in scaled.indices where placed[index] < scaled[index].count {
                let target = Double(scaled[index].count) / Double(outputCount) * Double(step)
                let deficit = target - Double(placed[index])
                if deficit > bestDeficit {
                    bestDeficit = deficit
                    bestIndex = index
                }
            }
            guard bestIndex >= 0 else { break }
            output.append(scaled[bestIndex].beat)
            placed[bestIndex] += 1
        }

        return output
    }

    /// A single screen check's chain as a trace: a bump per step, then the verdict.
    static func screenCheck(stage: ScreenCheckActivityAttributes.Stage) -> [VitalsBeat] {
        let steps = max(0, min(stage.stepIndex, ScreenCheckActivityAttributes.Stage.totalSteps))
        guard steps > 0 else { return [] }

        var beats = [VitalsBeat](repeating: .bump, count: steps - 1)
        switch stage {
        case .passed: beats.append(.spike)
        case .failed, .noCard, .doubtful: beats.append(.notch)
        case .stopped, .parked: beats.append(.flat)
        case .reading, .escalating, .cardFound, .filling, .submitting: beats.append(.bump)
        }
        return beats
    }

    /// The pile of working cards as a run of clean beats.
    static func standby(count: Int, capacity: Int) -> [VitalsBeat] {
        guard count > 0, capacity > 0 else { return [] }
        return [VitalsBeat](repeating: .spike, count: min(count, capacity))
    }
}

/// The heartbeat trace.
///
/// A `Shape`, so the layout system hands it the rect it should fill. That is the
/// only way to draw something width-aware inside a Live Activity: a
/// `GeometryReader` anywhere in the hierarchy collapses the whole pill to 64pt.
nonisolated struct VitalsTrace: Shape {
    let beats: [VitalsBeat]
    /// How many beat slots the full width represents.
    let capacity: Int

    /// The slots actually drawn: never fewer than there are beats to draw.
    ///
    /// The trace packs tighter rather than truncating, because the promise of this
    /// style is that the shape is a picture of the real tallies. Dropping the tail
    /// would have hidden outcomes that genuinely happened.
    private var slotCount: Int { max(capacity, beats.count) }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard slotCount > 0, rect.width > 0 else { return path }

        let slot = rect.width / CGFloat(slotCount)
        let mid = rect.midY
        let amplitude = rect.height * 0.40

        path.move(to: CGPoint(x: rect.minX, y: mid))

        for index in 0..<slotCount {
            let x = rect.minX + CGFloat(index) * slot
            let beat = index < beats.count ? beats[index] : .flat

            switch beat {
            case .spike:
                path.addLine(to: CGPoint(x: x + slot * 0.20, y: mid))
                path.addLine(to: CGPoint(x: x + slot * 0.31, y: mid + amplitude * 0.20))
                path.addLine(to: CGPoint(x: x + slot * 0.46, y: mid - amplitude))
                path.addLine(to: CGPoint(x: x + slot * 0.60, y: mid + amplitude * 0.42))
                path.addLine(to: CGPoint(x: x + slot * 0.72, y: mid))
            case .notch:
                path.addLine(to: CGPoint(x: x + slot * 0.26, y: mid))
                path.addLine(to: CGPoint(x: x + slot * 0.34, y: mid + amplitude * 0.34))
                path.addLine(to: CGPoint(x: x + slot * 0.66, y: mid + amplitude * 0.34))
                path.addLine(to: CGPoint(x: x + slot * 0.74, y: mid))
            case .bump:
                path.addLine(to: CGPoint(x: x + slot * 0.26, y: mid))
                path.addQuadCurve(
                    to: CGPoint(x: x + slot * 0.74, y: mid),
                    control: CGPoint(x: x + slot * 0.50, y: mid - amplitude * 0.42)
                )
            case .flat:
                break
            }

            path.addLine(to: CGPoint(x: x + slot, y: mid))
        }

        return path
    }
}

/// The bright dot at the leading end of the trace.
nonisolated struct VitalsTraceHead: Shape {
    /// Where the trace has got to, 0...1 across the width.
    let progress: Double
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let clamped = min(max(progress, 0), 1)
        let x = rect.minX + rect.width * CGFloat(clamped)
        return Path(
            ellipseIn: CGRect(
                x: x - radius,
                y: rect.midY - radius,
                width: radius * 2,
                height: radius * 2
            )
        )
    }
}

/// The measuring grid behind the trace, as on ECG paper.
nonisolated struct VitalsGrid: Shape {
    var spacing: CGFloat = 9
    var thickness: CGFloat = 0.5

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard spacing > 0 else { return path }

        var x = rect.minX
        while x <= rect.maxX {
            path.addRect(CGRect(x: x, y: rect.minY, width: thickness, height: rect.height))
            x += spacing
        }

        var y = rect.minY
        while y <= rect.maxY {
            path.addRect(CGRect(x: rect.minX, y: y, width: rect.width, height: thickness))
            y += spacing
        }

        return path
    }
}

/// Grid, trace, brightened tail and leading dot, composed.
struct VitalsTraceView: View {
    let beats: [VitalsBeat]
    let capacity: Int
    let palette: NotchPalette
    var isAlarm: Bool = false
    var lineWidth: CGFloat = 1.7
    var height: CGFloat = 32
    var showsGrid: Bool = true

    private var headFraction: Double {
        // Matched to `VitalsTrace`, which widens to fit every beat it is handed.
        let slots = max(capacity, beats.count)
        guard slots > 0 else { return 0 }
        return min(1, Double(beats.count) / Double(slots))
    }

    private var base: Color { isAlarm ? palette.danger : palette.accent }
    private var lead: Color { isAlarm ? palette.danger : palette.highlight }

    private var stroke: StrokeStyle {
        StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
    }

    var body: some View {
        ZStack {
            if showsGrid {
                VitalsGrid(spacing: 9)
                    .fill(palette.grid)
            }

            VitalsTrace(beats: beats, capacity: capacity)
                .stroke(base.opacity(0.55), style: stroke)

            // The last stretch brightens into the leading dot, so the trace reads
            // as live even though it is standing perfectly still.
            if headFraction > 0.02 {
                VitalsTrace(beats: beats, capacity: capacity)
                    .stroke(lead, style: stroke)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: max(0, headFraction - 0.26)),
                                .init(color: .white, location: headFraction)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }

                VitalsTraceHead(progress: headFraction, radius: lineWidth * 1.6)
                    .fill(lead)
            }
        }
        .frame(height: height)
    }
}

// MARK: - Parts

/// One count, set as a monitor readout: big dot-matrix figure, small label under it.
struct VitalsReadout: View {
    let value: Int
    let label: String
    let tint: Color
    let palette: NotchPalette
    var size: CGFloat = 22
    var labelSize: CGFloat = 7.5
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        VStack(alignment: alignment, spacing: 0) {
            Text("\(value)")
                .font(NotchTypeface.dotMatrix(size))
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(label.uppercased())
                .font(.system(size: labelSize, weight: .semibold))
                .tracking(0.9)
                .foregroundStyle(palette.inkDim)
        }
    }
}

/// The panel behind a Lock Screen pill.
struct VitalsBackdrop: View {
    let palette: NotchPalette
    let isAlarm: Bool

    var body: some View {
        ZStack {
            palette.canvas
            LinearGradient(
                colors: [palette.panel, palette.canvas],
                startPoint: .top,
                endPoint: .bottom
            )
            RadialGradient(
                colors: [(isAlarm ? palette.danger : palette.accent).opacity(0.12), .clear],
                center: .topLeading,
                startRadius: 4,
                endRadius: 220
            )
        }
        .allowsHitTesting(false)
    }
}

/// The alarm rule around the panel, inset to sit inside the system's own corners.
struct VitalsAlarmBorder: View {
    let palette: NotchPalette
    let isAlarm: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 21, style: .continuous)
            .stroke(
                isAlarm ? palette.danger.opacity(0.85) : palette.accent.opacity(0.22),
                lineWidth: isAlarm ? 1.6 : 1
            )
            .padding(1)
            .allowsHitTesting(false)
    }
}

/// The alert glyph that slides in from the trailing edge when cards start dying.
struct VitalsAlertGlyph: View {
    let palette: NotchPalette
    var size: CGFloat = 11

    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: size, weight: .black))
            .foregroundStyle(palette.danger)
            // `move(edge:)` is one of the handful of transitions a Live Activity
            // genuinely honours, which is why the alarm arrives this way.
            .transition(.move(edge: .trailing).combined(with: .opacity))
            // The alarm is said in words by the pill's spoken label; left to itself
            // this reads out as "exclamationmark triangle fill".
            .accessibilityHidden(true)
    }
}

/// A small clinical caption, in the system face rather than the display one.
struct VitalsCaption: View {
    let value: String
    let tint: Color
    var size: CGFloat = 9.5
    var weight: Font.Weight = .semibold

    var body: some View {
        Text(value.uppercased())
            .font(.system(size: size, weight: weight))
            .tracking(0.8)
            .foregroundStyle(tint)
    }
}

// MARK: - Run pill

struct VitalsRunPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: RunActivityAttributes.ContentState
    let startedAt: Date
    let label: String

    private var palette: NotchPalette { look.palette }
    private var preferences: NotchLook { look }

    /// Alarm is about cards dying, not about the run being over.
    private var isAlarm: Bool { state.dead > 0 }

    private var capacity: Int { min(max(state.total, 1), 28) }

    private var beats: [VitalsBeat] {
        VitalsBeats.run(
            passed: state.passed,
            dead: state.dead,
            requeued: state.requeued,
            capacity: capacity
        )
    }

    private var phaseTint: Color {
        switch state.phase {
        case .running: palette.accent
        case .paused, .wounddown: palette.warning
        case .stopping: palette.danger
        case .finished: state.dead > 0 ? palette.warning : palette.success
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
            HStack(alignment: .center, spacing: 7) {
                VitalsCaption(value: label, tint: palette.ink, size: 10.5, weight: .bold)
                VitalsCaption(value: state.phaseWord, tint: phaseTint, size: 9)

                Spacer(minLength: 4)

                if isAlarm {
                    VitalsAlertGlyph(palette: palette)
                }

                if preferences.showsElapsed {
                    NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                        .font(NotchTypeface.dotMatrix(14))
                        .foregroundStyle(palette.ink.opacity(0.8))
                }
            }

            VitalsTraceView(
                beats: beats,
                capacity: capacity,
                palette: palette,
                isAlarm: isAlarm,
                height: 34
            )

            HStack(alignment: .bottom, spacing: 0) {
                if preferences.showsTallies {
                    VitalsReadout(value: state.passed, label: "pass", tint: palette.success, palette: palette)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VitalsReadout(value: state.dead, label: "dead", tint: isAlarm ? palette.danger : palette.inkDim, palette: palette)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VitalsReadout(value: state.requeued, label: "rq", tint: state.requeued > 0 ? palette.warning : palette.inkDim, palette: palette)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                VitalsReadout(
                    value: state.completed,
                    label: "of \(state.total)",
                    tint: palette.ink,
                    palette: palette,
                    alignment: .trailing
                )
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(VitalsBackdrop(palette: palette, isAlarm: isAlarm))
        .overlay(VitalsAlarmBorder(palette: palette, isAlarm: isAlarm))
        // The trace carries most of the meaning here and says nothing at all out
        // loud, so the whole pill is spoken as one sentence instead.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.run(state, label: label))
        .widgetURL(RunDeepLink.activeRun)
    }

    private var expandedLeading: some View {
        VStack(alignment: .leading, spacing: 1) {
            VitalsCaption(value: label, tint: palette.ink, size: 10.5, weight: .bold)
            HStack(spacing: 4) {
                VitalsCaption(value: state.phaseWord, tint: phaseTint, size: 9)
                if isAlarm {
                    VitalsAlertGlyph(palette: palette, size: 9)
                }
            }
        }
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        VStack(alignment: .trailing, spacing: -2) {
            Text("\(state.completed)/\(state.total)")
                .font(NotchTypeface.dotMatrix(18))
                .foregroundStyle(palette.ink)
                .contentTransition(.numericText())
            if preferences.showsElapsed {
                NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                    .font(NotchTypeface.dotMatrix(12))
                    .foregroundStyle(palette.inkDim)
            }
        }
        .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(alignment: .leading, spacing: 6) {
            VitalsTraceView(
                beats: VitalsBeats.run(
                    passed: state.passed,
                    dead: state.dead,
                    requeued: state.requeued,
                    capacity: 22
                ),
                capacity: 22,
                palette: palette,
                isAlarm: isAlarm,
                height: 26
            )

            HStack(alignment: .bottom, spacing: 0) {
                if preferences.showsTallies {
                    VitalsReadout(value: state.passed, label: "pass", tint: palette.success, palette: palette, size: 18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VitalsReadout(value: state.dead, label: "dead", tint: isAlarm ? palette.danger : palette.inkDim, palette: palette, size: 18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VitalsReadout(value: state.requeued, label: "rq", tint: state.requeued > 0 ? palette.warning : palette.inkDim, palette: palette, size: 18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                VitalsCaption(value: state.subheadline, tint: palette.inkDim, size: 9)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.run(state, label: label))
        .widgetURL(RunDeepLink.activeRun)
    }

    private var compactLeading: some View {
        VitalsTraceView(
            beats: VitalsBeats.run(
                passed: state.passed,
                dead: state.dead,
                requeued: state.requeued,
                capacity: 5
            ),
            capacity: 5,
            palette: palette,
            isAlarm: isAlarm,
            lineWidth: 1.4,
            height: 13,
            showsGrid: false
        )
        .frame(width: 26)
    }

    private var compactTrailing: some View {
        Text("\(state.completed)")
            .font(NotchTypeface.dotMatrix(17))
            .foregroundStyle(isAlarm ? palette.danger : phaseTint)
            .contentTransition(.numericText())
            // A batch of a few hundred makes this three or four digits wide, and the
            // sliver either side of the camera does not grow to suit. Shrinking is
            // always better than truncating: a smaller "148" is still the number,
            // whereas a clipped one reads as a different, wrong number.
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    private var minimal: some View {
        Text("\(state.completed)")
            .font(NotchTypeface.dotMatrix(15))
            .foregroundStyle(isAlarm ? palette.danger : phaseTint)
            .contentTransition(.numericText())
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

// MARK: - Screen check pill

struct VitalsScreenCheckPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: ScreenCheckActivityAttributes.ContentState
    let startedAt: Date

    private var palette: NotchPalette { look.palette }
    private var preferences: NotchLook { look }

    private var isAlarm: Bool { state.stage == .failed || state.stage == .noCard }

    private var capacity: Int { ScreenCheckActivityAttributes.Stage.totalSteps }

    private var beats: [VitalsBeat] { VitalsBeats.screenCheck(stage: state.stage) }

    private var stageTint: Color {
        switch state.stage {
        case .reading, .escalating: palette.accent
        case .cardFound, .filling, .submitting: palette.highlight
        case .passed: palette.success
        case .failed: palette.danger
        case .noCard, .doubtful, .parked: palette.warning
        case .stopped: palette.inkDim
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
        // The stop control takes its own column rather than a row, so the written
        // part stays one readable block and the expanded island keeps a row of
        // headroom under the height the system allows it.
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 7) {
                    VitalsCaption(value: state.headline, tint: palette.ink, size: 10.5, weight: .bold)
                        .lineLimit(1)
                    VitalsCaption(value: state.tier.label, tint: stageTint, size: 9)

                    Spacer(minLength: 4)

                    if isAlarm {
                        VitalsAlertGlyph(palette: palette)
                    }

                    if preferences.showsElapsed {
                        NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                            .font(NotchTypeface.dotMatrix(14))
                            .foregroundStyle(palette.ink.opacity(0.8))
                    }
                }

                VitalsTraceView(
                    beats: beats,
                    capacity: capacity,
                    palette: palette,
                    isAlarm: isAlarm,
                    height: 32
                )

                HStack(alignment: .bottom, spacing: 10) {
                    VitalsReadout(
                        value: state.stage.stepIndex,
                        label: "of \(capacity) steps",
                        tint: stageTint,
                        palette: palette,
                        size: 20
                    )

                    VitalsCaption(value: state.subheadline, tint: palette.inkDim, size: 9.5, weight: .medium)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if state.tier.leftTheDevice {
                    VitalsPrivacyNotice(palette: palette)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(NotchSpeech.check(state))

            if !state.stage.isSettled {
                VitalsStopButton(palette: palette)
            } else if state.offersContinue {
                VitalsContinueButton(palette: palette)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(VitalsBackdrop(palette: palette, isAlarm: isAlarm))
        .overlay(VitalsAlarmBorder(palette: palette, isAlarm: isAlarm))
    }

    private var expandedLeading: some View {
        VStack(alignment: .leading, spacing: 1) {
            VitalsCaption(value: state.stageWord, tint: palette.ink, size: 10.5, weight: .bold)
            HStack(spacing: 4) {
                VitalsCaption(value: state.tier.label, tint: stageTint, size: 9)
                if isAlarm {
                    VitalsAlertGlyph(palette: palette, size: 9)
                }
            }
        }
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        VStack(alignment: .trailing, spacing: -2) {
            Text("\(state.stage.stepIndex)/\(capacity)")
                .font(NotchTypeface.dotMatrix(18))
                .foregroundStyle(stageTint)
                .contentTransition(.numericText())
            if preferences.showsElapsed {
                NotchElapsed(startedAt: startedAt, settledAt: state.settledAt)
                    .font(NotchTypeface.dotMatrix(12))
                    .foregroundStyle(palette.inkDim)
            }
        }
        .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                VitalsTraceView(
                    beats: beats,
                    capacity: capacity,
                    palette: palette,
                    isAlarm: isAlarm,
                    height: 24
                )

                VitalsCaption(value: state.subheadline, tint: palette.inkDim, size: 9.5, weight: .medium)
                    .lineLimit(1)

                if state.tier.leftTheDevice {
                    VitalsPrivacyNotice(palette: palette)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(NotchSpeech.check(state))

            if !state.stage.isSettled {
                VitalsStopButton(palette: palette)
            } else if state.offersContinue {
                VitalsContinueButton(palette: palette)
            }
        }
        .padding(.horizontal, 4)
    }

    private var compactLeading: some View {
        VitalsTraceView(
            beats: beats,
            capacity: capacity,
            palette: palette,
            isAlarm: isAlarm,
            lineWidth: 1.4,
            height: 13,
            showsGrid: false
        )
        .frame(width: 26)
    }

    private var compactTrailing: some View {
        VitalsCaption(value: state.stageWord, tint: stageTint, size: 10.5, weight: .bold)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: 56)
    }

    private var minimal: some View {
        Text("\(state.stage.stepIndex)")
            .font(NotchTypeface.dotMatrix(15))
            .foregroundStyle(stageTint)
            .contentTransition(.numericText())
    }
}

// MARK: - Standby pill

struct VitalsStandbyPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: StandbyActivityAttributes.ContentState

    private var palette: NotchPalette { look.palette }
    private var preferences: NotchLook { look }

    private var tint: Color { state.isLive ? palette.accent : palette.warning }

    /// True when there is a line and the user has asked to see it.
    private var showsLine: Bool { state.hasLine && preferences.showsNewestLine }

    private var capacity: Int { min(max(state.workingCount, 1), 24) }

    private var beats: [VitalsBeat] {
        VitalsBeats.standby(count: state.workingCount, capacity: capacity)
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
            HStack(alignment: .center, spacing: 7) {
                VitalsCaption(value: "ready to copy", tint: palette.ink, size: 10.5, weight: .bold)
                VitalsCaption(value: state.isLive ? "live" : "parked", tint: tint, size: 9)

                Spacer(minLength: 4)

                VitalsReadout(
                    value: state.workingCount,
                    label: "cards",
                    tint: tint,
                    palette: palette,
                    size: 20,
                    alignment: .trailing
                )
            }

            VitalsTraceView(
                beats: beats,
                capacity: capacity,
                palette: palette,
                isAlarm: false,
                height: 26
            )

            if showsLine {
                vitalsLine
            }

            VitalsCaption(value: state.subheadline, tint: state.isLive ? palette.inkDim : palette.warning, size: 9.5, weight: .medium)
                .lineLimit(2)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(VitalsBackdrop(palette: palette, isAlarm: false))
        .overlay(VitalsAlarmBorder(palette: palette, isAlarm: false))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.standby(state))
        .widgetURL(RunDeepLink.oneTapList)
    }

    /// The newest line as a monitor channel strip.
    private var vitalsLine: some View {
        HStack(spacing: 7) {
            VitalsCaption(value: NotchBrandMark.word(for: state.newestLine), tint: palette.canvas, size: 8.5, weight: .heavy)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(tint, in: .rect(cornerRadius: 3))

            Text(state.newestLine)
                .font(NotchTypeface.dotMatrix(15))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.65)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.panel, in: .rect(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(tint.opacity(0.24), lineWidth: 0.5)
        )
    }

    private var expandedLeading: some View {
        VStack(alignment: .leading, spacing: 1) {
            VitalsCaption(value: "ready to copy", tint: palette.ink, size: 10.5, weight: .bold)
            VitalsCaption(value: state.isLive ? "live" : "parked", tint: tint, size: 9)
        }
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        VitalsReadout(
            value: state.workingCount,
            label: "cards",
            tint: tint,
            palette: palette,
            size: 18,
            alignment: .trailing
        )
        .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(alignment: .leading, spacing: 6) {
            VitalsTraceView(
                beats: beats,
                capacity: capacity,
                palette: palette,
                isAlarm: false,
                height: 22
            )

            if showsLine {
                vitalsLine
            }

            VitalsCaption(value: state.subheadline, tint: state.isLive ? palette.inkDim : palette.warning, size: 9)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.standby(state))
        .widgetURL(RunDeepLink.oneTapList)
    }

    private var compactLeading: some View {
        // Built at the width it is drawn at rather than reusing the Lock Screen's
        // beats: twenty-four spikes squeezed into a 24pt sliver is a smear.
        VitalsTraceView(
            beats: VitalsBeats.standby(count: state.workingCount, capacity: 4),
            capacity: 4,
            palette: palette,
            isAlarm: false,
            lineWidth: 1.4,
            height: 13,
            showsGrid: false
        )
        .frame(width: 24)
    }

    private var compactTrailing: some View {
        Text("\(state.workingCount)")
            .font(NotchTypeface.dotMatrix(17))
            .foregroundStyle(tint)
            .contentTransition(.numericText())
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    private var minimal: some View {
        Text("\(state.workingCount)")
            .font(NotchTypeface.dotMatrix(15))
            .foregroundStyle(tint)
            .contentTransition(.numericText())
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

// MARK: - Copied card pill

/// The card on the clipboard, as a monitor channel.
///
/// No trace on this one, deliberately. Vitals' trace is built from real tallies —
/// a spike per pass, a notch per dead card — and a clipboard event has no tallies
/// to build one from. Drawing a decorative waveform here would make the style's
/// one honest signal into wallpaper. What is left is its other half: dot-matrix
/// figures on ECG paper, which is exactly the right face for a number that has to
/// be read digit by digit.
struct VitalsCopiedCardPill: View {
    let slot: NotchSlot
    let look: NotchLook
    let state: CopiedCardActivityAttributes.ContentState
    /// A fit other than the look's own, for the gallery. `nil` everywhere else.
    var fit: NotchCardFit?

    private var palette: NotchPalette { look.palette }
    private var tint: Color { palette.highlight }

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
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 7) {
                VitalsCaption(value: "card copied", tint: palette.ink, size: 10.5, weight: .bold)
                VitalsCaption(value: state.brand, tint: tint, size: 9)

                Spacer(minLength: 4)

                countdown(size: 18)
            }

            channel(for: .lockScreen)

            VitalsCopiedCardActions(number: state.number, palette: palette, tint: tint)

            VitalsCaption(value: state.subheadline, tint: palette.inkDim, size: 9.5, weight: .medium)
                .lineLimit(2)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(VitalsBackdrop(palette: palette, isAlarm: false))
        .overlay(VitalsAlarmBorder(palette: palette, isAlarm: false))
        .notchBudget(.lockScreen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotchSpeech.copiedCard(state))
        .widgetURL(RunDeepLink.oneTapList)
    }

    /// The number over ECG paper, with the two short fields under it.
    ///
    /// Takes the slot rather than reading the outer one so every surface asks the
    /// state the same question in the same place.
    private func channel(for slot: NotchSlot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(state.number(for: slot))
                .font(NotchTypeface.dotMatrix(state.numberPoint(for: slot, look: look)))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                VitalsField(
                    label: "exp",
                    value: state.expiry,
                    palette: palette,
                    tint: palette.ink,
                    size: state.fieldPoint(for: slot, look: look)
                )
                VitalsField(
                    label: "cvv",
                    value: state.code(for: slot),
                    palette: palette,
                    tint: tint,
                    size: state.fieldPoint(for: slot, look: look)
                )
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                palette.panel
                VitalsGrid(spacing: 9).fill(palette.grid)
            }
            .clipShape(.rect(cornerRadius: 6))
            .allowsHitTesting(false)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(tint.opacity(0.24), lineWidth: 0.5)
        )
    }

    private func countdown(size: CGFloat) -> some View {
        NotchCountdown(from: state.copiedAt, until: state.expiresAt)
            .font(NotchTypeface.dotMatrix(size))
            .foregroundStyle(tint)
            .accessibilityHidden(true)
    }

    private var expandedLeading: some View {
        VStack(alignment: .leading, spacing: 1) {
            VitalsCaption(value: "card copied", tint: palette.ink, size: 10.5, weight: .bold)
            VitalsCaption(value: state.brand, tint: tint, size: 9)
        }
        .notchBudget(.expandedLeading)
        .padding(.leading, 4)
    }

    private var expandedTrailing: some View {
        countdown(size: 17)
            .notchBudget(.expandedTrailing)
            .padding(.trailing, 4)
    }

    private var expandedBottom: some View {
        VStack(alignment: .leading, spacing: 6) {
            channel(for: .expandedBottom)

            VitalsCaption(
                value: "clears on its own, or on the next copy",
                tint: palette.inkDim,
                size: 9
            )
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

    /// One sliver of the collapsed island, in dot-matrix.
    ///
    /// The choice of what to show belongs to `NotchCardFitPlanner` and is shared
    /// with the other two styles; only the face is Vitals'.
    @ViewBuilder
    private func sliver(_ piece: NotchSliverPiece, plan: NotchSliverPlan, slot: NotchSlot) -> some View {
        switch piece {
        case .glyph:
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(tint)
        case .text(let value):
            Text(value)
                .font(NotchTypeface.dotMatrix(plan.fontSize))
                .tracking(plan.tracking)
                .foregroundStyle(palette.ink)
                .notchTightBudget(slot)
        case .stack(let lines):
            NotchSliverStack(lines: lines) { line in
                Text(line.text)
                    .font(NotchTypeface.dotMatrix(line.size))
                    .tracking(line.tracking)
                    // A card of its own colour when the sliver is holding several.
                    .foregroundStyle(line.tint(in: palette, key: tint, plain: palette.ink))
            }
        case .brickPair(let digits, let codes):
            // Vitals' mint stands in for the blue, by design: this skin is a
            // monitor, and a monitor with one field in a foreign colour reads as
            // an alarm rather than as a card.
            NotchBrickPair(digits: digits, codes: codes, lineAdvance: look.face.lineHeight) { line in
                Text(line.text)
                    .font(NotchTypeface.dotMatrix(line.size))
                    .tracking(line.tracking)
                    .foregroundStyle(line.tint(in: palette, key: tint, plain: palette.ink))
            }
        case .countdown:
            NotchCountdown(from: state.copiedAt, until: state.expiresAt)
                .font(NotchTypeface.dotMatrix(plan.fontSize))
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
                    .font(NotchTypeface.dotMatrix(step.size))
                    .foregroundStyle(palette.ink)
            }
        } else {
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(tint)
        }
    }
}

/// A labelled monitor field: small caption over a dot-matrix value.
struct VitalsField: View {
    let label: String
    let value: String
    let palette: NotchPalette
    let tint: Color
    /// The value's point size, so the big-surface size control reaches these too.
    ///
    /// Defaulted rather than required: the run and screen-check pills use this field
    /// as well, and their sizes are not the user's to move.
    var size: CGFloat = 15

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            VitalsCaption(value: label, tint: palette.inkDim, size: 8)
            Text(value)
                .font(NotchTypeface.dotMatrix(size))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}
