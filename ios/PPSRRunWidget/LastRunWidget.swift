import SwiftUI
import WidgetKit

nonisolated struct LastRunEntry: TimelineEntry {
    let date: Date
    let snapshot: LastRunSnapshot?
    /// Carried rather than inferred from a missing snapshot, so a locked app and an
    /// app with no runs yet can say different things. Reading the flag here also
    /// means the figures are never loaded while locked, not merely not drawn.
    let isLocked: Bool
    /// What is waiting and what is working, for the sizes with room to say.
    ///
    /// Loaded on the same locked check as the run figures, so nothing about the
    /// card list is read — let alone drawn — while the cover screen is up.
    let quick: NotchQuickState
}

/// Reads the last run out of the shared App Group container.
///
/// Refreshed on a timer purely so the "how long ago" line does not go stale; the
/// numbers themselves only change when the app writes a new snapshot.
nonisolated struct LastRunProvider: TimelineProvider {
    func placeholder(in context: Context) -> LastRunEntry {
        LastRunEntry(date: .now, snapshot: nil, isLocked: AppLockState.isLocked, quick: .empty)
    }

    func getSnapshot(in context: Context, completion: @escaping (LastRunEntry) -> Void) {
        completion(Self.entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LastRunEntry>) -> Void) {
        let next = Date().addingTimeInterval(15 * 60)
        completion(Timeline(entries: [Self.entry()], policy: .after(next)))
    }

    private static func entry() -> LastRunEntry {
        guard AppLockState.isUnlocked else {
            return LastRunEntry(date: .now, snapshot: nil, isLocked: true, quick: .empty)
        }
        return LastRunEntry(
            date: .now,
            snapshot: LastRunStore.load(),
            isLocked: false,
            quick: NotchQuickStore.current
        )
    }
}

struct LastRunWidget: Widget {
    let kind: String = "PPSRLastRunWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: LastRunProvider()) { entry in
            LastRunWidgetView(entry: entry)
                // No deep link while locked: a tap should land on the cover screen
                // like any other launch, not ask for a destination inside the app.
                .widgetURL(entry.isLocked ? nil : RunDeepLink.lastRun)
                .containerBackground(for: .widget) {
                    if entry.isLocked {
                        // Deliberately unstyled. Every other surface follows the
                        // chosen skin; this one stays dressed as a register lookup,
                        // because a split-flap board on the home screen would
                        // advertise exactly what the cover screen is hiding.
                        Color(.systemGroupedBackground)
                    } else {
                        LastRunBackdrop(look: .stored)
                    }
                }
        }
        .configurationDisplayName("Last Run")
        .description("How your most recent batch of checks turned out.")
        // The large sizes exist for iPad, where a home screen has room for a panel
        // rather than a tile — so those two add the queue and the working count
        // instead of only enlarging the same three figures.
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}

/// The paper the tile sits on, in the chosen style.
///
/// Each style's own canvas rather than one gradient for all four: the tile is the
/// largest surface this app draws outside the app itself, and leaving it teal on
/// black made the style picker look like it only reached the notch.
struct LastRunBackdrop: View {
    /// The home screen tile has no payload of its own — it is a timeline widget,
    /// not a Live Activity — so it is the one surface left that reads the look
    /// from shared storage. It is refreshed by the app whenever a run lands.
    let look: NotchLook

    private var style: NotchStyle { look.style }

    var body: some View {
        let palette = look.palette
        ZStack {
            LinearGradient(
                colors: [palette.panel, palette.canvas],
                startPoint: .top,
                endPoint: .bottom
            )

            switch style {
            case .terminal:
                TerminalScanlines(spacing: 3, thickness: 1)
                    .fill(palette.ink.opacity(0.05))
            case .departures:
                // The lit header rule every board has along its top edge.
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(palette.accent.opacity(0.8))
                        .frame(height: 1.2)
                    Spacer(minLength: 0)
                }
            case .signal, .vitals:
                RadialGradient(
                    colors: [palette.accent.opacity(0.10), .clear],
                    center: .topLeading,
                    startRadius: 2,
                    endRadius: 220
                )
            }
        }
    }
}

struct LastRunWidgetView: View {
    let entry: LastRunEntry
    @Environment(\.widgetFamily) private var family

    /// The chosen skin, read from the App Group. The tile is a timeline widget with
    /// no payload of its own, so unlike the pills it has nowhere else to read it.
    private var look: NotchLook { .stored }
    private var style: NotchStyle { look.style }
    private var palette: NotchPalette { look.palette }

    var body: some View {
        if entry.isLocked {
            lockedBody
        } else if let snapshot = entry.snapshot {
            switch family {
            case .systemLarge, .systemExtraLarge:
                largeBody(snapshot)
            case .systemMedium:
                mediumBody(snapshot)
            default:
                smallBody(snapshot)
            }
        } else if family == .systemLarge || family == .systemExtraLarge, entry.quick.workingCount + entry.quick.untestedCount > 0 {
            // A first-time iPad panel is not empty just because no run has
            // finished: there can already be a queue and cards to copy.
            largeStandingBody
        } else {
            emptyBody
        }
    }

    /// What sits on the home screen while the cover is up.
    ///
    /// Dressed as the register rather than left blank: an empty tile invites the
    /// question of what used to be there, whereas this simply looks like a lookup
    /// tool nobody has used today.
    private var lockedBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "magnifyingglass.circle.fill")
                .font(.title3)
                .foregroundStyle(Color(red: 24 / 255, green: 38 / 255, blue: 61 / 255))
            Text("PPSR Register")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text("Vehicle register lookup")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func smallBody(_ snapshot: LastRunSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(snapshot)

            Spacer(minLength: 6)

            Text("\(snapshot.passed)")
                .font(style.font(40, weight: .bold))
                .foregroundStyle(palette.success)
                .contentTransition(.numericText())

            Text(snapshot.passed == 1 ? "card passed" : "cards passed")
                .font(style.font(11, weight: .regular))
                .foregroundStyle(palette.inkDim)

            Spacer(minLength: 6)

            HStack(spacing: 10) {
                tally(snapshot.dead, icon: "xmark", tint: palette.danger)
                tally(snapshot.requeued, icon: "arrow.uturn.backward", tint: palette.warning)
                Spacer()
            }
        }
    }

    private func mediumBody(_ snapshot: LastRunSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(snapshot)

            HStack(spacing: 0) {
                bigTally(snapshot.passed, label: "Passed", tint: palette.success)
                divider
                bigTally(snapshot.dead, label: "Dead", tint: palette.danger)
                divider
                bigTally(snapshot.requeued, label: "Requeued", tint: palette.warning)
            }

            aliveBar(snapshot)
        }
    }

    /// The iPad panel: the run, then what is still standing.
    private func largeBody(_ snapshot: LastRunSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            header(snapshot)

            HStack(spacing: 0) {
                bigTally(snapshot.passed, label: "Passed", tint: palette.success)
                divider
                bigTally(snapshot.dead, label: "Dead", tint: palette.danger)
                divider
                bigTally(snapshot.requeued, label: "Requeued", tint: palette.warning)
            }

            aliveBar(snapshot)

            Rectangle()
                .fill(palette.grid)
                .frame(height: 1)

            standingRow

            Spacer(minLength: 0)
        }
    }

    /// What is waiting and what is ready, with no run to report yet.
    private var largeStandingBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 5) {
                Image(systemName: "tray.full.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.accent)
                Text("Nothing run yet")
                    .font(style.font(11))
                    .foregroundStyle(palette.ink)
                Spacer()
            }

            standingRow

            Spacer(minLength: 0)
        }
    }

    /// The queue and the working count, side by side.
    private var standingRow: some View {
        HStack(spacing: 0) {
            bigTally(entry.quick.untestedCount, label: "In queue", tint: palette.accent)
            divider
            bigTally(entry.quick.workingCount, label: "Working", tint: palette.success)
            divider
            VStack(spacing: 2) {
                Text(entry.quick.hasCard ? entry.quick.brand.uppercased() : "—")
                    .font(style.font(13, weight: .bold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("Newest")
                    .font(style.font(9, weight: .regular))
                    .foregroundStyle(palette.inkDim)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func header(_ snapshot: LastRunSnapshot) -> some View {
        HStack(spacing: 5) {
            Image(systemName: snapshot.stoppedEarly ? "exclamationmark.circle.fill" : "checkmark.seal.fill")
                .font(.system(size: 10))
                .foregroundStyle(snapshot.stoppedEarly ? palette.warning : palette.accent)

            Text(snapshot.stoppedEarly ? "Stopped early" : "Last run")
                .font(style.font(11))
                .foregroundStyle(palette.ink)

            Spacer()

            Text(snapshot.finishedAt, style: .relative)
                .font(style.font(9, weight: .regular))
                .foregroundStyle(palette.inkDim)
                .lineLimit(1)
        }
    }

    private func tally(_ value: Int, icon: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 8, weight: .bold))
            Text("\(value)")
                .font(style.font(12))
        }
        .foregroundStyle(tint)
    }

    private func bigTally(_ value: Int, label: String, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(style.font(26, weight: .bold))
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(label)
                .font(style.font(9, weight: .regular))
                .foregroundStyle(palette.inkDim)
        }
        .frame(maxWidth: .infinity)
    }

    private var divider: some View {
        Rectangle()
            .fill(palette.grid)
            .frame(width: 1, height: 30)
    }

    private func aliveBar(_ snapshot: LastRunSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(palette.grid)
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [palette.accent, palette.success],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(3, geometry.size.width * Double(snapshot.alivePercentage) / 100))
                }
            }
            .frame(height: 5)

            Text("\(snapshot.alivePercentage)% of \(snapshot.total) alive")
                .font(style.font(9, weight: .regular))
                .foregroundStyle(palette.inkDim)
        }
    }

    private var emptyBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "car.side.fill")
                .font(.title3)
                .foregroundStyle(palette.accent)
            Text("No runs yet")
                .font(style.font(15))
                .foregroundStyle(palette.ink)
            Text("Your last batch will show up here.")
                .font(style.font(11, weight: .regular))
                .foregroundStyle(palette.inkDim)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
