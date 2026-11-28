import SwiftUI

/// The red Stop control: tap to stop gently, hold to stop now.
///
/// A tap asks the run to stop without wasting anything — no new cards start
/// and the checks already paid for land first. Holding for about half a second
/// cuts the in-flight checks off instead. The two are one button rather than
/// two because they are one decision with two strengths, and because a second
/// red button beside the first is exactly the thing a thumb hits by mistake.
///
/// A thin ring fills around the button while it is held so the cut-off never
/// arrives as a surprise, and the label under it says what holding does. Once
/// a gentle stop is under way the button stays live: holding it then is how a
/// stop that is taking too long is escalated.
struct HoldToStopButton: View {
    let vm: AutomationViewModel
    /// The pill's expanded card is narrow; the dashboard's control is not.
    var isCompact: Bool = false

    /// Resets itself when the press ends for any reason — a lift, a drag away,
    /// or the scroll view taking the touch — which is the whole reason this is a
    /// gesture state and not an ordinary `@State`. An ordinary flag left stuck
    /// at `true` would leave the ring frozen half full.
    @GestureState private var isPressing: Bool = false
    @State private var ringProgress: Double = 0
    @State private var holdFiredAt: Date?
    @State private var fireTick: Int = 0
    @State private var pressTick: Int = 0

    /// How long the hold takes to fire. Long enough that a firm tap cannot do
    /// it by accident; short enough that it does not feel like the button broke.
    static let holdSeconds: Double = 0.55

    private var cornerRadius: CGFloat { isCompact ? 10 : 12 }

    var body: some View {
        VStack(spacing: isCompact ? 4 : 6) {
            Button(action: handleTap) {
                Label(title, systemImage: symbolName)
                    .font(isCompact ? .caption.bold() : .subheadline.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, isCompact ? 9 : 13)
                    .background(Color.red.opacity(vm.isStopping ? 0.1 : 0.15))
                    .foregroundStyle(.red)
                    .clipShape(.rect(cornerRadius: cornerRadius))
                    .overlay(holdRing)
                    .contentShape(.rect(cornerRadius: cornerRadius))
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(vm.isCuttingOff)
            .simultaneousGesture(holdGesture)
            .onChange(of: isPressing) { _, pressing in
                pressing ? beginHold() : endHold()
            }
            .sensoryFeedback(.impact(weight: .light), trigger: pressTick)
            .sensoryFeedback(.impact(weight: .heavy), trigger: fireTick)
            .accessibilityLabel(vm.isStopping ? "Stopping" : "Stop")
            .accessibilityHint("Tap to stop after the checks already paid for finish. Hold to cut them off now.")

            Text(hint)
                .font(.system(size: isCompact ? 9 : 10, weight: .medium))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.2), value: hint)
        }
    }

    // MARK: - Words

    private var title: String {
        if vm.isCuttingOff { return "Cutting off" }
        if vm.isStopping { return "Stopping" }
        return "Stop"
    }

    private var symbolName: String {
        if vm.isCuttingOff { return "bolt.slash.fill" }
        if vm.isStopping { return "hourglass" }
        return "stop.fill"
    }

    private var hint: String {
        if vm.isCuttingOff { return isCompact ? "Cutting off" : "Cutting off in-flight checks" }
        if isPressing { return "Keep holding…" }
        if vm.isStopping, !isCompact {
            return vm.stoppingCaption.map { "\($0) · hold to stop now" } ?? "Hold to stop now"
        }
        return "Hold to stop now"
    }

    // MARK: - Ring

    private var holdRing: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .trim(from: 0, to: ringProgress)
            .stroke(Color.red, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .opacity(ringProgress > 0 ? 1 : 0)
            .allowsHitTesting(false)
    }

    // MARK: - Gestures

    private var holdGesture: some Gesture {
        LongPressGesture(minimumDuration: Self.holdSeconds, maximumDistance: 28)
            .updating($isPressing) { value, state, _ in
                state = value
            }
            .onEnded { _ in
                fireStopNow()
            }
    }

    private func beginHold() {
        guard !vm.isCuttingOff else { return }
        pressTick &+= 1
        withAnimation(.linear(duration: Self.holdSeconds)) {
            ringProgress = 1
        }
    }

    private func endHold() {
        // A hold that fired leaves the ring full for a beat so the eye sees why
        // the run just changed; a hold that was let go early winds it back.
        if let holdFiredAt, Date().timeIntervalSince(holdFiredAt) < 0.6 {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation(.easeOut(duration: 0.2)) { ringProgress = 0 }
            }
            return
        }
        withAnimation(.easeOut(duration: 0.15)) {
            ringProgress = 0
        }
    }

    private func fireStopNow() {
        guard !vm.isCuttingOff else { return }
        holdFiredAt = Date()
        fireTick &+= 1
        vm.stopQueueNow()
    }

    /// A tap that comes from lifting the finger after a successful hold is not a
    /// second request, so it is swallowed rather than turned into a gentle stop
    /// that would only confuse the log.
    private func handleTap() {
        if let holdFiredAt, Date().timeIntervalSince(holdFiredAt) < 1.0 {
            return
        }
        vm.stopQueue()
    }
}
