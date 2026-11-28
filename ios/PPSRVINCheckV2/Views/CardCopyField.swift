import SwiftUI
import UIKit

/// A field on the card page that copies itself when tapped.
///
/// The whole card page is built out of these. Every value on it is something the
/// user is going to type into somebody else's form, and the alternative — select,
/// drag the handles, copy — is a fiddly operation to perform eleven times against
/// a postcode.
///
/// Two things it insists on:
///
/// 1. **The confirmation names the field.** "Copied" on its own is useless when
///    every row on the screen is copyable: the one question a user has after
///    tapping is *which one did I get*, and a toast that does not answer it makes
///    them paste somewhere to find out.
/// 2. **The whole row is the target.** `contentShape(.rect)` over the full width,
///    so the tap area is the row rather than the glyph.
struct CardCopyRow: View {
    let label: String
    let value: String
    var icon: String = ""
    var isMonospaced: Bool = false
    /// Drawn instead of the value when the raw text is not what should be shown.
    var displayValue: String?
    let onCopy: (String, String) -> Void

    var body: some View {
        Button {
            onCopy(label, value)
        } label: {
            HStack(spacing: 10) {
                if !icon.isEmpty {
                    Image(systemName: icon)
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .frame(width: 18)
                }

                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 12)

                Text(displayValue ?? value)
                    .font(isMonospaced ? .system(.subheadline, design: .monospaced) : .subheadline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)

                Image(systemName: "doc.on.doc")
                    .font(.caption2)
                    .foregroundStyle(.quaternary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// The toast that names what was just copied.
///
/// Its own type because three screens raise it and they must agree: a
/// confirmation that looks different depending on where you tapped reads as two
/// different features.
struct CopyConfirmation: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
            Text(message)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.green.gradient, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Holds the "Copied Postcode" message and clears it on its own.
///
/// An observable rather than a pile of `@State` in every view that copies
/// something: the pattern is always the same three lines, and getting the
/// cancellation wrong means two quick taps leave the toast up forever.
@MainActor
@Observable
final class CopyToast {
    private(set) var message: String?
    private var clearTask: Task<Void, Never>?

    var isShowing: Bool { message != nil }

    /// Copies a value and raises a toast naming the field it came from.
    func copy(_ value: String, named label: String) {
        guard !value.isEmpty else { return }
        UIPasteboard.general.string = value

        // A single card line raises the notch pill; anything else takes it down,
        // so the pill never disagrees with what is actually on the clipboard.
        CopiedCardActivityController.shared.copied(value)

        show("Copied \(label)")
    }

    /// Raises the toast without touching the clipboard.
    func show(_ text: String) {
        clearTask?.cancel()
        withAnimation(.snappy(duration: 0.25)) { message = text }
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { self?.message = nil }
        }
    }
}
