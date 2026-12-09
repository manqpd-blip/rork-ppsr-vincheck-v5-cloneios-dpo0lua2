import Foundation

/// A file handed to the app from somewhere else, waiting to be imported.
nonisolated struct SharedImportFile: Identifiable, Sendable, Equatable {
    /// The random prefix the file is stored under, which is also its identity.
    let id: String
    /// The name the file had in whichever app shared it.
    let displayName: String
    let url: URL
    let byteCount: Int
    let receivedAt: Date

    var sizeDescription: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }
}

nonisolated enum SharedImportInboxError: LocalizedError {
    case containerUnavailable
    case emptyFile

    var errorDescription: String? {
        switch self {
        case .containerUnavailable:
            "This app cannot reach its own shared storage. Reinstalling usually fixes it."
        case .emptyFile:
            "That file is empty."
        }
    }
}

/// The hand-off between the share extension and the app.
///
/// The two are separate processes, so a shared file has to be copied somewhere both
/// can see: the App Group container. The extension writes, the app reads and then
/// deletes.
///
/// There is deliberately no index — no defaults entry, no manifest file listing what
/// is waiting. The directory *is* the list. Two processes doing read-modify-write on
/// a shared index is a race with no lock available, and the failure mode is silent
/// loss of a file the user believes they shared. Reading the directory instead makes
/// the state impossible to disagree about, and makes deletion a single atomic step.
///
/// Names are stored as `<uuid>__<original name>` so that sharing two different files
/// both called `cards.csv` keeps both, rather than the second quietly replacing the
/// first.
nonisolated enum SharedImportInbox {
    /// How long an unopened file is kept before it is cleared out.
    ///
    /// A shared file is a copy of the user's card list sitting in storage. It should
    /// not live there indefinitely just because they never got round to opening it.
    static let maximumAge: TimeInterval = 14 * 24 * 60 * 60

    private static let folderName = "SharedImports"
    private static let separator = "__"

    private static var folderURL: URL? {
        guard let container = AppGroup.containerURL else { return nil }
        return container.appendingPathComponent(folderName, isDirectory: true)
    }

    // MARK: - Writing (share extension side)

    /// Copies a file the system handed us into the shared container.
    ///
    /// Copied rather than read into memory: a share extension is given a small
    /// memory allowance and a spreadsheet of a few thousand rows is quite capable of
    /// exceeding it. Nothing here parses or even opens the file.
    @discardableResult
    static func store(fileAt sourceURL: URL, originalName: String?) throws -> SharedImportFile {
        let name = sanitise(originalName ?? sourceURL.lastPathComponent)
        let destination = try prepareDestination(for: name)

        // The picked URL can be outside our sandbox when it came from another app's
        // container, in which case reading it requires an access window.
        let needsScope = sourceURL.startAccessingSecurityScopedResource()
        defer { if needsScope { sourceURL.stopAccessingSecurityScopedResource() } }

        try FileManager.default.copyItem(at: sourceURL, to: destination.url)
        return try describe(url: destination.url, id: destination.id, displayName: name)
    }

    /// Writes bytes the system handed us instead of a file.
    ///
    /// Used when the shared item arrives as data or as a text selection rather than
    /// as a file on disk.
    @discardableResult
    static func store(data: Data, originalName: String?) throws -> SharedImportFile {
        guard !data.isEmpty else { throw SharedImportInboxError.emptyFile }
        let name = sanitise(originalName ?? "Shared text.txt")
        let destination = try prepareDestination(for: name)
        try data.write(to: destination.url, options: .atomic)
        return try describe(url: destination.url, id: destination.id, displayName: name)
    }

    // MARK: - Reading (app side)

    /// Everything waiting, newest first.
    static func pending() -> [SharedImportFile] {
        guard let folderURL,
              let names = try? FileManager.default.contentsOfDirectory(
                atPath: folderURL.path
              ) else { return [] }

        return names.compactMap { name -> SharedImportFile? in
            guard let split = splitStoredName(name) else { return nil }
            return try? describe(
                url: folderURL.appendingPathComponent(name),
                id: split.id,
                displayName: split.displayName
            )
        }
        .sorted { $0.receivedAt > $1.receivedAt }
    }

    static var hasPending: Bool { !pending().isEmpty }

    /// Deletes a file once it has been imported or dismissed.
    static func remove(_ file: SharedImportFile) {
        try? FileManager.default.removeItem(at: file.url)
    }

    /// Clears out anything that has sat unopened for too long.
    static func purgeExpired(now: Date = Date()) {
        for file in pending() where now.timeIntervalSince(file.receivedAt) > maximumAge {
            remove(file)
        }
    }

    /// Deletes every waiting shared file.
    ///
    /// Used when the cover locks: a shared spreadsheet is plaintext CHD in the
    /// App Group, the same class of surface Live Activities and Notch card lines
    /// already wipe. Leaving imports behind would let another App Group reader
    /// recover a card list while the front door is locked.
    static func clearAll() {
        for file in pending() {
            remove(file)
        }
    }

    /// Clears the inbox and remembers how many files were wiped so unlock can
    /// tell the user — silent loss of a shared spreadsheet felt like a bug.
    @discardableResult
    static func clearAllForLock(defaults: UserDefaults = .standard) -> Int {
        let count = pending().count
        clearAll()
        if count > 0 {
            defaults.set(count, forKey: lockClearedCountKey)
        }
        return count
    }

    private static let lockClearedCountKey = "shared_import_lock_cleared_count"

    /// How many Shared Imports were wiped on the last lock, if any. Consuming.
    static func takeLockClearedCount(defaults: UserDefaults = .standard) -> Int {
        let count = defaults.integer(forKey: lockClearedCountKey)
        defaults.removeObject(forKey: lockClearedCountKey)
        return max(0, count)
    }

    // MARK: - Naming

    /// Strips what a file name cannot contain, and keeps it to a sane length.
    private static func sanitise(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: separator, with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = cleaned.isEmpty ? "Shared file" : cleaned
        return String(fallback.prefix(120))
    }

    private static func splitStoredName(_ stored: String) -> (id: String, displayName: String)? {
        guard let range = stored.range(of: separator) else { return nil }
        let id = String(stored[stored.startIndex..<range.lowerBound])
        let displayName = String(stored[range.upperBound...])
        guard !id.isEmpty, !displayName.isEmpty else { return nil }
        return (id, displayName)
    }

    private static func prepareDestination(for name: String) throws -> (id: String, url: URL) {
        guard let folderURL else { throw SharedImportInboxError.containerUnavailable }
        try FileManager.default.createDirectory(
            at: folderURL,
            withIntermediateDirectories: true
        )
        let id = UUID().uuidString
        return (id, folderURL.appendingPathComponent("\(id)\(separator)\(name)"))
    }

    private static func describe(url: URL, id: String, displayName: String) throws -> SharedImportFile {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let created = attributes[.creationDate] as? Date ?? Date()
        return SharedImportFile(
            id: id,
            displayName: displayName,
            url: url,
            byteCount: size,
            receivedAt: created
        )
    }
}
