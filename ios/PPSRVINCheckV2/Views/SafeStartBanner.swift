import SwiftUI

/// Shown when this launch opened on Direct because the last one died mid-setup.
struct SafeStartBanner: View {
    @State private var network = NetworkController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.title3)
                    .foregroundStyle(ConsoleTheme.warning)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Opened on Direct")
                        .font(.subheadline.weight(.semibold))
                    Text("The last launch died while starting \(network.mode.displayName). Your chosen route is still selected — nothing was overwritten.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                network.retryPreferredRouteAfterSafeStart()
            } label: {
                Text("Try \(network.mode.displayName) again")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(ConsoleTheme.routePreferred)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ConsoleTheme.warning.opacity(0.12), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ConsoleTheme.warning.opacity(0.35), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }
}
