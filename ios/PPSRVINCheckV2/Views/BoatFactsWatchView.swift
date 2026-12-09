import SwiftUI

/// The look-only watch pane for a BoatFacts run: one photograph a second of
/// the hull-report page, with what the page reads as underneath it.
///
/// The same shape as `WayWatchView`, pointing at the BoatFacts runner. Look
/// only — nothing here can touch the page.
struct BoatFactsWatchView: View {
    let vm: AutomationViewModel

    @State private var frame: UIImage?
    @State private var hasTried: Bool = false
    /// What the page reads as right now, refreshed with each picture.
    @State private var pageLine: String?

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
                } else if hasTried {
                    watchMessage(
                        "Between Cards",
                        icon: "hourglass",
                        detail: "The next report page has not rendered yet."
                    )
                } else {
                    ProgressView().tint(.teal)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 320)
            .animation(.easeInOut(duration: 0.2), value: frame)

            if let pageLine, frame != nil {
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

            Text("A picture every second, with what the page reads as. Look only — nothing here can touch the page.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .task {
            await watch()
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "sailboat.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.teal)
            Text("Watching BoatFacts")
                .font(.subheadline.weight(.semibold))
            if vm.boatFactsInFlightCardIDs.count > 0 {
                Text("· \(vm.boatFactsInFlightCardIDs.count) session\(vm.boatFactsInFlightCardIDs.count == 1 ? "" : "s")")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.teal)
                    .contentTransition(.numericText())
            }
            if !vm.boatFactsPhase.isEmpty {
                Text("· \(vm.boatFactsPhase)")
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
        .animation(.easeInOut(duration: 0.2), value: vm.boatFactsPhase)
        .animation(.easeInOut(duration: 0.2), value: vm.boatFactsInFlightCardIDs.count)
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

    private func watch() async {
        while !Task.isCancelled && vm.isBoatFactsRun {
            let image = await vm.boatFactsSnapshot()
            hasTried = true
            if let image {
                frame = image
                pageLine = await vm.boatFactsPageSummaryLine()
            } else {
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
