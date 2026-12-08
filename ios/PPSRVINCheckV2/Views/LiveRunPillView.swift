import SwiftUI
import UIKit

/// The slim live-run pill that follows a run onto every tab except the
/// dashboard and Sessions.
///
/// Collapsed it is one capsule: a tiny progress ring and three figures. A tap
/// expands it into a short card with pause, resume and stop — the same actions
/// the dashboard's run control uses, so there is one behaviour with two skins
/// rather than two behaviours.
///
/// Draggable so it can be pulled off whatever is underneath; it springs back to
/// its corner on release, because the whole point of a floating pill is that
/// you can always find it again.
struct LiveRunPillView: View {
    let vm: AutomationViewModel

    @State private var isExpanded: Bool = false
    @State private var dragOffset: CGSize = .zero

    private var tint: Color { vm.isPaused ? ConsoleTheme.warning : ConsoleTheme.process }

    var body: some View {
        Group {
            if isExpanded {
                expandedCard
                    .transition(.scale(scale: 0.88, anchor: .bottomTrailing).combined(with: .opacity))
            } else {
                collapsedCapsule
                    .transition(.scale(scale: 0.88, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .offset(dragOffset)
        .gesture(dragGesture)
        .animation(.spring(response: 0.32, dampingFraction: 0.8), value: isExpanded)
        .zIndex(1)
    }

    // MARK: - Collapsed

    private var collapsedCapsule: some View {
        Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                isExpanded = true
            }
        } label: {
            HStack(spacing: 8) {
                ring

                HStack(spacing: 6) {
                    tallyGlyph(value: vm.batchWorking, icon: vm.runTallyPresentation.aliveGlyph, color: ConsoleTheme.success)
                    tallyGlyph(value: vm.batchDead, icon: vm.runTallyPresentation.deadGlyph, color: ConsoleTheme.danger)
                    tallyGlyph(value: vm.batchRequeued, icon: vm.runTallyPresentation.unclearGlyph, color: ConsoleTheme.warning)
                }

                Image(systemName: "chevron.up")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(ConsoleTheme.pillMaterial, in: Capsule())
            .consoleGlassEffect(in: Capsule())
            .overlay(
                Capsule()
                    .stroke(tint.opacity(vm.isPaused ? 0.55 : 0.4), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.2), radius: 10, y: 5)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Live run")
        .accessibilityValue("\(vm.batchWorking) \(vm.runTallyPresentation.aliveLabel.lowercased()), \(vm.batchDead) \(vm.runTallyPresentation.deadLabel.lowercased()), \(vm.batchRequeued) \(vm.runTallyPresentation.unclearLabel.lowercased())")
        .accessibilityHint("Tap for pause and stop. Hold stop to cut off in-flight checks.")
    }

    private var ring: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.14), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.001, CGFloat(vm.batchProgress)))
                .stroke(tint.gradient, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 22, height: 22)
    }

    private func tallyGlyph(value: Int, icon: String, color: Color) -> some View {
        HStack(spacing: 1.5) {
            Image(systemName: icon)
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(color)
            Text("\(value)")
                .font(.system(.caption2, design: .monospaced, weight: .bold))
                .foregroundStyle(.primary)
                .contentTransition(.numericText())
                .monospacedDigit()
        }
    }

    // MARK: - Expanded

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: vm.isPaused ? "pause.fill" : "arrow.triangle.2.circlepath")
                    .font(.caption.bold())
                    .foregroundStyle(tint)
                Text(statusWord)
                    .font(.caption.bold())
                    .contentTransition(.opacity)
                if let caption = vm.waveCaption {
                    Text("· \(caption.lowercased())")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                        isExpanded = false
                    }
                } label: {
                    Image(systemName: "chevron.down.circle.fill")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Collapse")
            }

            ProgressView(value: vm.batchProgress)
                .tint(tint)

            HStack(spacing: 8) {
                LivePillTally(value: vm.batchWorking, label: vm.runTallyPresentation.aliveLabel, color: ConsoleTheme.success, icon: vm.runTallyPresentation.aliveHero)
                LivePillTally(value: vm.batchDead, label: vm.runTallyPresentation.deadLabel, color: ConsoleTheme.danger, icon: vm.runTallyPresentation.deadHero)
                LivePillTally(value: vm.batchRequeued, label: vm.runTallyPresentation.unclearLabel, color: ConsoleTheme.warning, icon: vm.runTallyPresentation.unclearHero)
            }

            HStack(alignment: .top, spacing: 8) {
                VStack(spacing: 4) {
                    Button {
                        if vm.isPaused {
                            vm.resumeQueue()
                        } else {
                            vm.pauseQueue()
                        }
                    } label: {
                        Label(vm.isPaused ? "Resume" : "Pause", systemImage: vm.isPaused ? "play.fill" : "pause.fill")
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background((vm.isPaused ? ConsoleTheme.success : ConsoleTheme.warning).opacity(0.16))
                            .foregroundStyle(vm.isPaused ? ConsoleTheme.success : ConsoleTheme.warning)
                            .clipShape(.rect(cornerRadius: 10))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(vm.isStopping)
                    .opacity(vm.isStopping ? 0.4 : 1)

                    Text(vm.isPaused ? "Held" : "Paid checks finish")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                HoldToStopButton(vm: vm, isCompact: true)
            }
        }
        .padding(14)
        .frame(width: 232)
        .background(ConsoleTheme.cardMaterial, in: .rect(cornerRadius: 18, style: .continuous))
        .consoleGlassEffect(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 16, y: 8)
    }

    private var statusWord: String {
        if vm.isCuttingOff { return "Cutting off" }
        if vm.isStopping { return "Stopping" }
        if vm.isPaused { return "Paused" }
        return "Running"
    }

    // MARK: - Drag

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                dragOffset = clamped(value.translation)
            }
            .onEnded { _ in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                    dragOffset = .zero
                }
            }
    }

    /// Keeps the pill inside the app's window and clear of the tab bar while it
    /// is pulled.
    ///
    /// The window, not the display: an iPad sharing the screen gives the app a
    /// fraction of the width, and clamping to the whole display would let the
    /// pill be dragged into the half the app does not own — where it cannot be
    /// grabbed back.
    private func clamped(_ offset: CGSize) -> CGSize {
        let window = DeviceLayout.windowSize
        let horizontal = min(max(offset.width, -(window.width - 56)), 0)
        let vertical = min(max(offset.height, -(window.height - 200)), 40)
        return CGSize(width: horizontal, height: vertical)
    }
}

/// One figure of the expanded pill: the number, then the word.
private struct LivePillTally: View {
    let value: Int
    let label: String
    let color: Color
    let icon: String

    var body: some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(color)
                .contentTransition(.numericText())
            Label(label, systemImage: icon)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(color.opacity(0.1), in: .rect(cornerRadius: 8))
    }
}
