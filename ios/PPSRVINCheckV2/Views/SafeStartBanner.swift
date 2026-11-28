import SwiftUI

/// Shown when this launch opened on Direct because the last one died mid-setup.
struct SafeStartBanner: View {
    @State private var network = NetworkController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.title3)
                    .foregroundStyle(Color(red: 0.78, green: 0.55, blue: 0.16))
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
            .tint(Color(red: 0.16, green: 0.30, blue: 0.29))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.78, green: 0.55, blue: 0.16).opacity(0.12), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(red: 0.78, green: 0.55, blue: 0.16).opacity(0.35), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }
}
