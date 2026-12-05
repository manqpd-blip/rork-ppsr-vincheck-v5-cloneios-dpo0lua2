import Foundation

/// Persists $Way payment records, newest first, in their own file.
///
/// Separate from the card library on purpose, mirroring the tokenisation
/// records: money that actually moved is an account nobody should be able to
/// delete by tidying up a card list.
@MainActor
final class WayPaymentRecordStore {
    static let shared = WayPaymentRecordStore()

    /// How many records are kept before the oldest are dropped.
    static let recordLimit = 500

    /// Where this store's records live. Injectable so a test gets its own file
    /// instead of writing over the one on the device.
    private let fileURL: URL?

    init(fileURL: URL? = WayPaymentRecordStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    nonisolated static var defaultFileURL: URL? {
        let manager = FileManager.default
        guard let directory = try? manager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else { return nil }
        return directory.appendingPathComponent("way_payment_records_v1.json")
    }

    func load() -> [WayPaymentRecord] {
        guard let url = fileURL, let raw = try? Data(contentsOf: url) else { return [] }
        let data: Data
        do {
            data = try CardVault.open(raw)
        } catch {
            AppLog.failure(AppLog.persistence, "WayPaymentRecordStore open failed", error: error)
            return []
        }
        do {
            return try JSONDecoder().decode([WayPaymentRecord].self, from: data)
        } catch {
            AppLog.failure(AppLog.persistence, "WayPaymentRecordStore decode failed", error: error)
            return []
        }
    }

    /// Adds a record to the top of the store.
    func append(_ record: WayPaymentRecord) {
        var all = load()
        all.insert(record, at: 0)
        if all.count > Self.recordLimit {
            all = Array(all.prefix(Self.recordLimit))
        }
        save(all)
    }

    /// Empties the history.
    ///
    /// Deliberately explicit and only ever reached through a confirmation: a
    /// payment record is the only proof the app keeps that money moved, so
    /// this can never be something that happens as a side effect of tidying up
    /// somewhere else.
    func clear() {
        save([])
    }

    private func save(_ records: [WayPaymentRecord]) {
        guard let url = fileURL else {
            AppLog.failure(AppLog.persistence, "WayPaymentRecordStore missing file URL")
            return
        }
        let plain: Data
        do {
            plain = try JSONEncoder().encode(records)
        } catch {
            AppLog.failure(AppLog.persistence, "WayPaymentRecordStore encode failed", error: error)
            return
        }
        let directory = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                AppLog.failure(AppLog.persistence, "WayPaymentRecordStore mkdir failed", error: error)
                return
            }
        }
        do {
            let sealed = try CardVault.seal(plain)
            try sealed.write(to: url, options: .atomic)
        } catch {
            AppLog.failure(AppLog.persistence, "WayPaymentRecordStore seal/write failed", error: error)
        }
    }
}
