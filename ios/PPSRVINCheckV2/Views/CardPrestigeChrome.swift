import SwiftUI
import UIKit

/// Diamond and fire colours, named once so every list agrees.
extension TestCard {
    /// Ink for the card's name and number when it has earned diamond or fire.
    var prestigeInk: Color {
        prestige == .none ? Color.primary : CardPrestigePalette.lettering
    }
}

enum CardPrestigePalette {
    /// The icy blue of a diamond plate — cold on purpose, so a glance can
    /// never mistake it for the gold it replaced.
    static let diamond = Color(red: 0.50, green: 0.83, blue: 0.91)
    static let diamondDeep = Color(red: 0.10, green: 0.15, blue: 0.20)
    static let diamondLight = Color(red: 0.75, green: 0.94, blue: 0.98)
    static let lettering = Color(red: 0.03, green: 0.09, blue: 0.12)
    static let flameOrange = Color(red: 1.0, green: 0.42, blue: 0.08)
    static let flameYellow = Color(red: 1.0, green: 0.82, blue: 0.22)
    static let flameWhite = Color(red: 1.0, green: 0.96, blue: 0.82)
}

/// The list-row background that diamond-plates a card and, when earned, sets it on fire.
struct CardPrestigeRowBackground: View {
    let prestige: CardPrestige
    let cardID: String

    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @AppStorage(ConsoleTheme.prestigeAnimationsStorageKey) private var prestigeAnimationsEnabled: Bool = false

    @State private var isVisible: Bool = false
    @State private var igniteBurst: Bool = false

    var body: some View {
        ZStack {
            switch prestige {
            case .none:
                Color(.secondarySystemGroupedBackground)
            case .diamond:
                diamondPlate
            case .onFire:
                diamondPlate
                if isVisible && animationsAllowed {
                    FlameBorder(burst: igniteBurst)
                }
            }
        }
        .onAppear {
            isVisible = true
            maybeIgnite()
        }
        .onDisappear {
            isVisible = false
            igniteBurst = false
        }
    }

    /// Motion runs only when the operator opted in and Reduce Motion is off.
    private var animationsAllowed: Bool {
        prestigeAnimationsEnabled && !accessibilityReduceMotion && !isAnimationPausedForScreenshot
    }

    private var isAnimationPausedForScreenshot: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ScreenshotMode.isAppStoreScenario {
            return true
        }
        #endif
        return false
    }

    private var diamondPlate: some View {
        ZStack {
            LinearGradient(
                colors: [
                    CardPrestigePalette.diamondLight,
                    CardPrestigePalette.diamond,
                    CardPrestigePalette.diamondDeep,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if isVisible && animationsAllowed {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isVisible || !animationsAllowed)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    let travel = CGFloat((sin(t * 0.7) + 1) / 2)
                    LinearGradient(
                        colors: [
                            .white.opacity(0),
                            .white.opacity(0.45),
                            .white.opacity(0),
                        ],
                        startPoint: UnitPoint(x: travel - 0.35, y: 0),
                        endPoint: UnitPoint(x: travel + 0.35, y: 1)
                    )
                    .blendMode(.plusLighter)
                }
            } else if isVisible {
                // Static sheen when animations are off — still reads as diamond.
                LinearGradient(
                    colors: [
                        .white.opacity(0),
                        .white.opacity(0.28),
                        .white.opacity(0),
                    ],
                    startPoint: UnitPoint(x: 0.2, y: 0),
                    endPoint: UnitPoint(x: 0.8, y: 1)
                )
                .blendMode(.plusLighter)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(CardPrestigePalette.diamondDeep.opacity(0.55), lineWidth: 1.4)
        }
        .scaleEffect(igniteBurst ? 1.03 : 1)
        .animation(animationsAllowed ? .spring(response: 0.38, dampingFraction: 0.52) : nil, value: igniteBurst)
    }

    private func maybeIgnite() {
        guard animationsAllowed else { return }
        guard prestige == .onFire else { return }
        guard !CardFireRevealStore.hasPlayed(id: cardID) else { return }
        CardFireRevealStore.markPlayed(id: cardID)
        igniteBurst = true
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            igniteBurst = false
        }
    }
}

/// Licking orange-to-white flames around a card's edges.
struct FlameBorder: View {
    let burst: Bool

    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @AppStorage(ConsoleTheme.prestigeAnimationsStorageKey) private var prestigeAnimationsEnabled: Bool = false

    private var isAnimationPausedForScreenshot: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ScreenshotMode.isAppStoreScenario {
            return true
        }
        #endif
        return false
    }

    private var animationsAllowed: Bool {
        prestigeAnimationsEnabled && !accessibilityReduceMotion && !isAnimationPausedForScreenshot
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !animationsAllowed)) { timeline in
            let t = animationsAllowed ? timeline.date.timeIntervalSinceReferenceDate : 1.25
            Canvas { context, size in
                drawFlames(context: context, size: size, time: t, burst: burst && animationsAllowed)
            }
        }
        .allowsHitTesting(false)
    }

    private func drawFlames(context: GraphicsContext, size: CGSize, time: Double, burst: Bool) {
        let inset: CGFloat = 3
        let rect = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        let count = 18
        for i in 0..<count {
            let along = (CGFloat(i) / CGFloat(count) + CGFloat(time.truncatingRemainder(dividingBy: 1.6) / 1.6))
                .truncatingRemainder(dividingBy: 1)
            let point = pointOnRect(rect, t: along)
            let inward = inwardNormal(rect, t: along)
            let wobble = sin(time * 7 + Double(i) * 1.3)
            let height = (burst ? 22.0 : 14.0) + wobble * 5
            let width = burst ? 10.0 : 7.0
            var path = Path()
            let tip = CGPoint(
                x: point.x - inward.dx * height,
                y: point.y - inward.dy * height
            )
            let tangent = CGVector(dx: -inward.dy, dy: inward.dx)
            let left = CGPoint(x: point.x + tangent.dx * width, y: point.y + tangent.dy * width)
            let right = CGPoint(x: point.x - tangent.dx * width, y: point.y - tangent.dy * width)
            path.move(to: left)
            path.addQuadCurve(to: right, control: tip)
            path.closeSubpath()
            let shade = (sin(time * 5 + Double(i)) + 1) / 2
            let color = Color(
                red: 1.0,
                green: 0.35 + 0.5 * shade,
                blue: 0.05 + 0.25 * shade
            )
            context.fill(path, with: .color(color.opacity(0.85)))
        }
        // Heat shimmer along the top edge.
        var shimmer = Path()
        let waveY = rect.minY - (burst ? 10 : 6)
        shimmer.move(to: CGPoint(x: rect.minX, y: rect.minY))
        let steps = 12
        for s in 0...steps {
            let x = rect.minX + rect.width * CGFloat(s) / CGFloat(steps)
            let y = waveY + sin(time * 6 + Double(s) * 0.9) * 3
            shimmer.addLine(to: CGPoint(x: x, y: y))
        }
        shimmer.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        context.fill(shimmer, with: .color(CardPrestigePalette.flameWhite.opacity(0.18)))
    }

    private func pointOnRect(_ rect: CGRect, t: CGFloat) -> CGPoint {
        let w = rect.width
        let h = rect.height
        let p = t * (2 * (w + h))
        if p < w { return CGPoint(x: rect.minX + p, y: rect.minY) }
        if p < w + h { return CGPoint(x: rect.maxX, y: rect.minY + (p - w)) }
        if p < 2 * w + h { return CGPoint(x: rect.maxX - (p - w - h), y: rect.maxY) }
        return CGPoint(x: rect.minX, y: rect.maxY - (p - 2 * w - h))
    }

    private func inwardNormal(_ rect: CGRect, t: CGFloat) -> CGVector {
        let w = rect.width
        let h = rect.height
        let p = t * (2 * (w + h))
        if p < w { return CGVector(dx: 0, dy: 1) }
        if p < w + h { return CGVector(dx: -1, dy: 0) }
        if p < 2 * w + h { return CGVector(dx: 0, dy: -1) }
        return CGVector(dx: 1, dy: 0)
    }
}

/// The caption under a diamond or fire card.
struct CardPrestigeCaption: View {
    let prestige: CardPrestige

    var body: some View {
        if let line = prestige.explanation {
            Text(line)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(CardPrestigePalette.lettering)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
