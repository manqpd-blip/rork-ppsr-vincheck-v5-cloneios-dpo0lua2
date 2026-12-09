import Foundation
import UIKit

/// Keeps the pictures that go with $Way payment records.
///
/// Images live beside the records rather than inside them: a JSON history that
/// carries base64 screenshots grows into something that cannot be loaded on a
/// phone, and every read of the list would pay for pictures nobody is looking
/// at. The record stores a file name; this store owns the file.
///
/// Every ending keeps pictures while the runner asks for them — paid included —
/// so a proving run and a later dispute both have DOM-tied frames. Growth is
/// bounded by `imageLimit`, not by dropping successful payments.
@MainActor
final class WayEvidenceStore {
    static let shared = WayEvidenceStore()

    /// How many images are kept. Older ones are dropped oldest-first.
    ///
    /// Well under the record limit on purpose: 500 records of text is nothing,
    /// 500 screenshots is not. A page payment leaves three pictures — the
    /// review page before Confirm, the result, and the drawn receipt — so this
    /// holds two hundred payments' worth of proof before the oldest goes, up
    /// from about a hundred and twenty when a payment kept up to five.
    static let imageLimit = 600

    private let directory: URL?

    init(directory: URL? = WayEvidenceStore.defaultDirectory) {
        self.directory = directory
    }

    nonisolated static var defaultDirectory: URL? {
        let manager = FileManager.default
        guard let support = try? manager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else { return nil }
        return support.appendingPathComponent("way_evidence_v1", isDirectory: true)
    }

    /// Writes one image and returns the name to store on the record, or nil if
    /// it could not be written. A failure here is never fatal: the payment is
    /// still recorded, just without a picture.
    func save(_ image: UIImage) -> String? {
        guard let directory, let data = image.jpegData(compressionQuality: 0.8) else { return nil }
        let name = "\(UUID().uuidString).jpg"
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        } catch {
            return nil
        }
        pruneToLimit()
        return name
    }

    func image(named name: String) -> UIImage? {
        guard let url = url(for: name), let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    func url(for name: String) -> URL? {
        // A name is only ever generated here, so anything carrying a path
        // separator did not come from this store and is not looked up.
        guard let directory, !name.isEmpty, !name.contains("/"), !name.contains("..") else { return nil }
        return directory.appendingPathComponent(name)
    }

    func remove(named name: String) {
        guard let url = url(for: name) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Drops every image not named by a surviving record. Called after the
    /// history is cleared or trimmed, so pictures never outlive their payment.
    func removeAll(except keptNames: Set<String>) {
        guard let directory else { return }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        for url in contents where !keptNames.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Keeps the folder inside its limit, oldest first.
    private func pruneToLimit() {
        guard let directory else { return }
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys
        ), contents.count > Self.imageLimit else { return }

        let dated = contents.map { url -> (URL, Date) in
            let stamp = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate
            return (url, stamp ?? .distantPast)
        }.sorted { $0.1 > $1.1 }

        for (url, _) in dated.dropFirst(Self.imageLimit) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
