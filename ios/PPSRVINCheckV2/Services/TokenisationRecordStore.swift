import Foundation

/// Persists tokenisation records, newest first, in their own file.
///
/// Separate from the card library on purpose: a tokenisation record must
/// survive whatever happens to a card, and the two are never written in the
/// same breath.
@MainActor
final class TokenisationRecordStore {
    static let shared = TokenisationRecordStore()

    /// How many records are kept before the oldest are dropped.
    static let recordLimit = 500

    /// Where this store's records live. Injectable so a test gets its own file
    /// instead of writing over the one on the device.
    private let fileURL: URL?

    init(fileURL: URL? = TokenisationRecordStore.defaultFileURL(creatingDirectory: false)) {
        self.fileURL = fileURL
    }

    nonisolated static func defaultFileURL(creatingDirectory: Bool) -> URL? {
        let manager = FileManager.default
        guard let directory = try? manager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: creatingDirectory
        ) else { return nil }
        if creatingDirectory {
            try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory.appendingPathComponent("tokenisation_records_v1.json")
    }

    func load() -> [TokenisationRecord] {
        guard let url = fileURL,
              let raw = try? Data(contentsOf: url) else {
            return []
        }
        let data: Data
        do {
            data = try CardVault.open(raw)
        } catch {
            AppLog.failure(AppLog.persistence, "TokenisationRecordStore open failed", error: error)
            return []
        }
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        // Decoded one row at a time, so a single unreadable entry cannot take
        // every record after it down with it.
        return rows.compactMap(TokenisationRecord.init(storage:))
    }

    /// Adds a record to the top of the store.
    func append(_ record: TokenisationRecord) {
        var all = load()
        all.insert(record, at: 0)
        if all.count > Self.recordLimit {
            all = Array(all.prefix(Self.recordLimit))
        }
        save(all)
    }

    /// Replaces the matching record — what a status check does to an
    /// undetermined row.
    func replace(_ record: TokenisationRecord) {
        var all = load()
        guard let index = all.firstIndex(where: { $0.id == record.id }) else {
            append(record)
            return
        }
        all[index] = record
        save(all)
    }

    /// Throws every record away.
    ///
    /// The file is unlinked rather than rewritten, and then checked: if it is
    /// somehow still there it gets overwritten with an empty list, so a purge
    /// can never report success while leaving readable records on disk.
    func removeAll() {
        guard let url = fileURL else { return }
        let manager = FileManager.default
        try? manager.removeItem(at: url)
        guard manager.fileExists(atPath: url.path) else { return }
        try? Data("[]".utf8).write(to: url, options: .atomic)
    }

    private func save(_ records: [TokenisationRecord]) {
        let rows = records.map { $0.storageDictionary() }
        guard let plain = try? JSONSerialization.data(withJSONObject: rows),
              let url = fileURL else {
            AppLog.failure(AppLog.persistence, "TokenisationRecordStore encode failed")
            return
        }
        let directory = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                AppLog.failure(AppLog.persistence, "TokenisationRecordStore mkdir failed", error: error)
                return
            }
        }
        do {
            let sealed = try CardVault.seal(plain)
            try sealed.write(to: url, options: .atomic)
        } catch {
            AppLog.failure(AppLog.persistence, "TokenisationRecordStore seal/write failed", error: error)
        }
    }
}
