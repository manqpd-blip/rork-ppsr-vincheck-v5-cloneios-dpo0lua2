import SwiftUI
import UIKit

/// A look-only view of the PayWay page while a $Way run is going.
///
/// Deliberately a photograph on a timer rather than the live WebView itself,
/// for the reason the lane watch is: attaching a running WebView to the screen
/// resizes it, and a resize relayouts the page underneath a form that is
/// part-way through being filled — the boxes could move between the app
/// finding them and typing into them. A snapshot cannot do that: the page
/// never learns it was looked at.
struct WayWatchView: View {
    let vm: AutomationViewModel

    @State private var frame: UIImage?
    @State private var hasTried: Bool = false
    /// What the page reads as right now, refreshed with each picture.
    @State private var pageLine: String?

    /// How long between photographs. A payment is a handful of pages a few
    /// seconds apart, so once a second keeps up without becoming the reason a
    /// verdict arrives late.
    private static let interval: Duration = .seconds(1)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(.tertiarySystemGroupedBackground))

                if let frame {
                    Image(uiImage: frame)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 14, style: .continuous))
                } else if vm.isWayPayingDirectly {
                    // Correct rather than broken: this route has no page at
                    // all. Saying "not rendered yet" here would describe a
                    // failure that is not happening.
                    watchMessage(
                        "Paying Directly",
                        icon: "bolt.horizontal.circle",
                        detail: "No page to show — PayWay is talking to the biller's own service. "
                            + "Every step appears in the log."
                    )
                } else if hasTried {
                    watchMessage(
                        "Between Cards",
                        icon: "hourglass",
                        detail: "The next payment page has not rendered yet."
                    )
                } else {
                    ProgressView().tint(.teal)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 320)
            .animation(.easeInOut(duration: 0.2), value: frame)

            if let pageLine, frame != nil {
                // What the page says about itself, read at the same moment as
                // the picture: which step, what it shows, whether Confirm is
                // live. The picture shows; this line says.
                HStack(spacing: 6) {
                    Image(systemName: "text.viewfinder")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.teal)
                    Text(pageLine)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .contentTransition(.opacity)
                }
                .animation(.easeInOut(duration: 0.2), value: pageLine)
            }

            Text(
                vm.isWayPayingDirectly
                    ? "The direct route has no page to photograph. Watch the log instead."
                    : "A picture every second, with what the page reads as. Look only — nothing here can touch the page."
            )
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .task {
            await watch()
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "eye")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.teal)
            Text("Watching PayWay")
                .font(.subheadline.weight(.semibold))
            if !vm.wayPhase.isEmpty {
                Text("· \(vm.wayPhase)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
            Circle()
                .fill(Color.teal)
                .frame(width: 6, height: 6)
                .symbolEffect(.pulse)
        }
        .animation(.easeInOut(duration: 0.2), value: vm.wayPhase)
    }

    private func watchMessage(_ title: String, icon: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(20)
    }

    /// Photographs the page until the run ends or the pane goes away.
    ///
    /// The liveness test is re-read every pass rather than captured once, so
    /// the loop notices the run ending instead of polling a session that has
    /// been torn down and erased.
    private func watch() async {
        while !Task.isCancelled && vm.isWayRun {
            let image = await vm.waySnapshot()
            hasTried = true
            if let image {
                frame = image
                pageLine = await vm.wayPageSummaryLine()
            } else if vm.isWayPayingDirectly {
                // Drop the last page's photograph rather than leaving it up
                // as though it were current.
                frame = nil
                pageLine = nil
            }
            do {
                try await Task.sleep(for: Self.interval)
            } catch {
                return
            }
        }
    }
}
