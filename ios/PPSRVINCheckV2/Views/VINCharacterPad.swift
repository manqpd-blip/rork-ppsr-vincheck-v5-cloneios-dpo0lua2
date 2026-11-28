import SwiftUI

/// The register's own character pad for the VIN field.
///
/// The system keyboard is not guaranteed to appear. With a hardware keyboard
/// attached — which is the normal state on a Mac-hosted device, on iPad with a
/// case, and in every remote simulator — iOS suppresses the on-screen one
/// entirely, and a field that can only be filled by typing becomes a field that
/// cannot be filled at all. Since this is the screen standing in front of the whole
/// app, that is not a cosmetic problem: it locks the owner out of their own app.
///
/// So the pad is the field's own keyboard rather than a workaround bolted on, and
/// it suits the cover: trade and inspection apps that take VINs off a plate very
/// often draw exactly this, because a plate is read one character at a time.
struct VINCharacterPad: View {
    let onKey: (Character) -> Void
    let onDelete: () -> Void
    let onClear: () -> Void

    /// A to Z, then the digits — six rows of six exactly.
    ///
    /// I, O and Q are present and deliberately not removed or disabled. The field
    /// rejects them on submit and says why, which is what the genuine article does;
    /// a pad with three letters missing would be the one detail that gave the
    /// screen away. They are also the reason the unlock word can be typed here at
    /// all.
    private static let keys: [Character] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

    private static let columns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: 6),
        count: 6
    )

    var body: some View {
        VStack(spacing: 6) {
            LazyVGrid(columns: Self.columns, spacing: 6) {
                ForEach(Self.keys, id: \.self) { key in
                    Button {
                        onKey(key)
                    } label: {
                        Text(String(key))
                            .font(.system(size: 17, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .background(Color(.tertiarySystemGroupedBackground))
                            .clipShape(.rect(cornerRadius: 8))
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }

            HStack(spacing: 6) {
                action("Clear", systemImage: "xmark", role: .secondary, action: onClear)
                action("Delete", systemImage: "delete.left", role: .primary, action: onDelete)
            }
        }
    }

    private enum PadRole {
        case primary
        case secondary
    }

    private func action(
        _ title: String,
        systemImage: String,
        role: PadRole,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(role == .primary ? Color.primary : Color.secondary)
                .frame(maxWidth: .infinity, minHeight: 42)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressableButtonStyle())
    }
}
