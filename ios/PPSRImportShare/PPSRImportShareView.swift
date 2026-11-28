import SwiftUI

/// The panel shown when a file is shared into the app.
///
/// Shows the file name and its size and nothing else — no preview, no row count, no
/// card values. This panel can be opened without unlocking the app, so anything it
/// displayed would be readable straight past the cover screen.
struct ShareView: View {
    let extensionContext: NSExtensionContext?

    /// The register's navy, so the panel is recognisably part of the same app.
    private static let ink = Color(red: 24 / 255, green: 38 / 255, blue: 61 / 255)

    private enum Phase: Equatable {
        case receiving
        case ready(SharedImportFile)
        case failed(String)
    }

    @State private var phase: Phase = .receiving

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()
                content
                    .padding(24)
            }
            .navigationTitle("PPSR VINCheck")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { cancel() }
                }
            }
        }
        .tint(Self.ink)
        .task { await receive() }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .receiving:
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                Text("Copying file")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        case let .ready(file):
            readyCard(file)
        case let .failed(message):
            failureCard(message)
        }
    }

    private func readyCard(_ file: SharedImportFile) -> some View {
        VStack(spacing: 18) {
            fileBadge

            VStack(spacing: 6) {
                Text(file.displayName)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                Text(file.sizeDescription)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Text("Saved for import. Open PPSR VINCheck to check the columns and confirm.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                extensionContext?.completeRequest(returningItems: nil)
            } label: {
                Text("Done")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 20))
    }

    private var fileBadge: some View {
        Circle()
            .fill(Self.ink.opacity(0.12))
            .frame(width: 66, height: 66)
            .overlay {
                Image(systemName: "tablecells")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Self.ink)
            }
    }

    private func failureCard(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                cancel()
            } label: {
                Text("Close")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.bordered)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 20))
    }

    /// Copies the shared file across as soon as the panel appears.
    ///
    /// Done up front rather than behind a confirm button because the size cannot be
    /// known without it, and a panel that claimed to show the size before reading
    /// anything would be guessing. Cancelling deletes the copy again.
    private func receive() async {
        do {
            let attachment = try SharedImportReceiver.firstUsableAttachment(in: extensionContext)
            let file = try await SharedImportReceiver.receive(
                provider: attachment.provider,
                typeIdentifier: attachment.typeIdentifier
            )
            withAnimation(.snappy) { phase = .ready(file) }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription
                ?? "That file could not be read."
            withAnimation(.snappy) { phase = .failed(message) }
        }
    }

    /// Leaves nothing behind: a cancelled share must not queue a file anyway.
    private func cancel() {
        if case let .ready(file) = phase {
            SharedImportInbox.remove(file)
        }
        extensionContext?.completeRequest(returningItems: nil)
    }
}
