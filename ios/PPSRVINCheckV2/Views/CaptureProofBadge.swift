import SwiftUI

/// The shield that says whether a result photo can be traced to a real page.
///
/// Calm green when the origin record holds up, amber when it could not be
/// confirmed, grey for photos taken before origin records existed. Tapping it
/// opens the full record rather than explaining itself in place — the badge is
/// meant to be glanced at over a photo, not read.
struct CaptureProofBadge: View {
    let state: CaptureProofState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                Text(word)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(.ultraThinMaterial, in: .capsule)
            .overlay {
                Capsule().strokeBorder(tint.opacity(0.45), lineWidth: 1)
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Shows where this photo came from")
    }

    private var icon: String {
        switch state {
        case .confirmed: "checkmark.shield.fill"
        case .unconfirmed: "exclamationmark.shield.fill"
        case .unavailable: "shield.slash"
        }
    }

    private var word: String {
        switch state {
        case .confirmed: "Verified"
        case .unconfirmed: "Unverified"
        case .unavailable: "No record"
        }
    }

    private var tint: Color {
        switch state {
        case .confirmed: Color(red: 0.18, green: 0.72, blue: 0.63)
        case .unconfirmed: Color(red: 0.95, green: 0.66, blue: 0.22)
        case .unavailable: Color.secondary
        }
    }

    private var accessibilityText: String {
        switch state {
        case .confirmed: "Origin verified"
        case .unconfirmed: "Origin could not be verified"
        case .unavailable: "No origin record for this photo"
        }
    }
}
