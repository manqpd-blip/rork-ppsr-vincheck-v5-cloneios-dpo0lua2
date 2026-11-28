import SwiftUI
import UIKit

/// A slow, look-only view of the page one lane is working on.
///
/// Deliberately a photograph on a timer rather than the live WebView itself.
/// Attaching a running automation WebView to the screen would resize it, and a
/// resize relayouts the page underneath a report that is part-way through
/// filling it — the fields could move between the app finding them and typing
/// into them. A snapshot cannot do that: the page never learns it was looked at.
///
/// The cadence is slow for the same reason. Watching is a comfort, not a
/// telemetry feed, and it must never be the reason a check runs out of budget.
struct LaneWatchView: View {
    let vm: AutomationViewModel
    let laneIndex: Int

    @State private var frame: UIImage?
    @State private var hasTried: Bool = false
    @State private var isFinished: Bool = false

    /// How long between photographs.
    private static let interval: Duration = .seconds(2)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))

                if let frame {
                    Image(uiImage: frame)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 14, style: .continuous))
                } else if isFinished {
                    watchMessage("Lane Has Finished", icon: "checkmark.circle", detail: "Its browsing session was ended and erased.")
                } else if hasTried {
                    watchMessage("Nothing To Show Yet", icon: "hourglass", detail: "The lane has not rendered a page.")
                } else {
                    ProgressView().tint(.teal)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 380)
            .animation(.easeInOut(duration: 0.25), value: frame)

            Text("A picture every two seconds. Look only — nothing here can touch the page.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .task(id: laneIndex) {
            await watch()
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "eye")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.teal)
            Text("Watching lane \(laneIndex)")
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
            if !isFinished {
                Circle()
                    .fill(Color.teal)
                    .frame(width: 6, height: 6)
                    .symbolEffect(.pulse)
            }
        }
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

    /// Photographs the lane until it stops existing or the pane goes away.
    ///
    /// The liveness test is re-read every pass rather than captured once, so the
    /// loop notices the run ending instead of polling a lane that has been torn
    /// down and erased.
    private func watch() async {
        while !Task.isCancelled {
            let stillRunning = vm.activeChecks.contains { $0.laneIndex == laneIndex }
            guard stillRunning else {
                isFinished = true
                return
            }
            let image = await vm.laneSnapshot(index: laneIndex)
            hasTried = true
            if let image {
                frame = image
            }
            do {
                try await Task.sleep(for: Self.interval)
            } catch {
                return
            }
        }
    }
}
