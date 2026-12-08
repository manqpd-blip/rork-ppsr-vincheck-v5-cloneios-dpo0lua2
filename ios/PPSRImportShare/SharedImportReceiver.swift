import Foundation
import UniformTypeIdentifiers

nonisolated enum SharedImportReceiverError: LocalizedError {
    case nothingShared
    case unsupported
    case unreadable
    case timedOut

    var errorDescription: String? {
        switch self {
        case .nothingShared:
            "Nothing was shared."
        case .unsupported:
            "That is not a spreadsheet or text file."
        case .unreadable:
            "That file could not be read."
        case .timedOut:
            "The app sharing that file did not hand it over. Try sharing it again."
        }
    }
}

/// Pulls the shared file out of the extension context and into the App Group.
///
/// Deliberately the whole job: copy the bytes across and stop. Nothing here opens
/// the file, counts rows or looks at a single value. A share extension is given a
/// small memory allowance — a spreadsheet of a few thousand rows can exceed it — and
/// this panel can be reached without unlocking the app, so reading card data here
/// would put it on screen behind the cover the app exists to keep.
nonisolated enum SharedImportReceiver {
    /// In preference order: the most specific kind the attachment claims wins, so a
    /// workbook is taken as a workbook rather than as the plain data it also is.
    static let acceptedTypeIdentifiers: [String] = [
        "org.openxmlformats.spreadsheetml.sheet",
        "com.microsoft.excel.xls",
        UTType.commaSeparatedText.identifier,
        UTType.tabSeparatedText.identifier,
        UTType.plainText.identifier,
    ]

    /// The first attachment the app can actually do something with.
    static func firstUsableAttachment(
        in context: NSExtensionContext?
    ) throws -> (provider: NSItemProvider, typeIdentifier: String) {
        let items = (context?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        guard !providers.isEmpty else { throw SharedImportReceiverError.nothingShared }

        for provider in providers {
            for identifier in acceptedTypeIdentifiers
            where provider.hasItemConformingToTypeIdentifier(identifier) {
                return (provider, identifier)
            }
        }
        throw SharedImportReceiverError.unsupported
    }

    /// Copies the attachment into the shared container and describes what landed.
    static func receive(
        provider: NSItemProvider,
        typeIdentifier: String
    ) async throws -> SharedImportFile {
        let suggestedName = provider.suggestedName

        // The file representation is the cheap path: the system writes the bytes to
        // a temporary file and we copy it without ever holding it in memory.
        // A timeout must not fall through into a second 45s `loadItem` wait.
        do {
            return try await loadFile(
                provider: provider,
                typeIdentifier: typeIdentifier,
                suggestedName: suggestedName
            )
        } catch SharedImportReceiverError.timedOut {
            throw SharedImportReceiverError.timedOut
        } catch is CancellationError {
            throw SharedImportReceiverError.timedOut
        } catch {
            // Not everything arrives as a file. A block of text selected in another
            // app is shared as a string, and some apps hand over raw data.
            return try await loadItem(
                provider: provider,
                typeIdentifier: typeIdentifier,
                suggestedName: suggestedName
            )
        }
    }

    /// How long the other app gets to hand the file over.
    ///
    /// Generous, because a large workbook coming out of iCloud Drive has to be
    /// downloaded first — but bounded, because it was not bounded at all before.
    /// A provider that never calls its completion handler left this extension
    /// waiting forever behind a spinner with no way out but force-quitting.
    static let handoverTimeout: Duration = .seconds(45)

    private static func loadFile(
        provider: NSItemProvider,
        typeIdentifier: String,
        suggestedName: String?
    ) async throws -> SharedImportFile {
        try await withHandoverTimeout {
            try await withCheckedThrowingContinuation { continuation in
                // The URL handed back is only valid until this closure returns, so the
                // copy has to happen inside it rather than on the far side of the await.
                _ = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
                    guard let url else {
                        continuation.resume(throwing: error ?? SharedImportReceiverError.unreadable)
                        return
                    }
                    do {
                        let file = try SharedImportInbox.store(
                            fileAt: url,
                            originalName: suggestedName ?? url.lastPathComponent
                        )
                        continuation.resume(returning: file)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    private static func loadItem(
        provider: NSItemProvider,
        typeIdentifier: String,
        suggestedName: String?
    ) async throws -> SharedImportFile {
        try await withHandoverTimeout {
            try await withCheckedThrowingContinuation { continuation in
                provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, error in
                    guard let item else {
                        continuation.resume(throwing: error ?? SharedImportReceiverError.unreadable)
                        return
                    }
                    do {
                        // Converted inside the closure so nothing that is not `Sendable`
                        // has to cross the continuation.
                        let file = try store(item, suggestedName: suggestedName)
                        continuation.resume(returning: file)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    /// Runs a handover, giving up rather than waiting forever.
    ///
    /// The continuation itself cannot be cancelled — `NSItemProvider` offers no
    /// way to withdraw a request — so the losing branch is simply abandoned. An
    /// abandoned in-flight copy may still finish writing after the timeout; the
    /// inbox treats a later open as a fresh discovery of that file rather than
    /// a surprise mid-handover. Prefer a hung extension's death over waiting
    /// forever; document the race so callers do not assume exclusive ownership
    /// of the inbox until the extension process exits.
    private static func withHandoverTimeout(
        _ work: @escaping @Sendable () async throws -> SharedImportFile
    ) async throws -> SharedImportFile {
        try await withThrowingTaskGroup(of: SharedImportFile.self) { group in
            group.addTask {
                let file = try await work()
                // Timeout cancels this task; drop the inbox file so a late
                // NSItemProvider completion cannot leave an orphan import.
                if Task.isCancelled {
                    SharedImportInbox.remove(file)
                    throw CancellationError()
                }
                return file
            }
            group.addTask {
                try await Task.sleep(for: handoverTimeout)
                throw SharedImportReceiverError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw SharedImportReceiverError.unreadable
            }
            return first
        }
    }

    private static func store(_ item: NSSecureCoding, suggestedName: String?) throws -> SharedImportFile {
        if let url = item as? URL {
            return try SharedImportInbox.store(
                fileAt: url,
                originalName: suggestedName ?? url.lastPathComponent
            )
        }
        if let data = item as? Data {
            return try SharedImportInbox.store(data: data, originalName: suggestedName)
        }
        if let text = item as? String, let data = text.data(using: .utf8) {
            return try SharedImportInbox.store(
                data: data,
                originalName: suggestedName ?? "Shared text.txt"
            )
        }
        throw SharedImportReceiverError.unreadable
    }
}
