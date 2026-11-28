import Foundation
import WebKit

/// What one shred actually erased.
///
/// Counts and durations only. A record's name is a hostname, which is browsing
/// history, so nothing here carries one — and nothing carries card details,
/// page wording, or field values either.
nonisolated struct ShredReceipt: Sendable, Equatable {
    /// Which session this was, for the log line. A lane number, never a host.
    let label: String
    /// Site records present before the erase.
    let recordCount: Int
    /// How many data types were asked for.
    let dataTypeCount: Int
    /// How long WebKit took to acknowledge.
    let durationMs: Int
    /// True when a re-read found nothing left behind.
    let didConfirm: Bool

    /// Nothing to erase: a session that never stored anything, or a store that
    /// some earlier ending already took ownership of.
    static let nothingToDo = ShredReceipt(
        label: "session",
        recordCount: 0,
        dataTypeCount: 0,
        durationMs: 0,
        didConfirm: true
    )

    /// A log-safe one-liner.
    var summary: String {
        guard didConfirm else {
            return "Incognito: \(label) erase could not be confirmed — \(recordCount) record(s) may remain"
        }
        if recordCount == 0 {
            return "Incognito: \(label) ended with nothing stored"
        }
        return "Incognito: \(label) erased \(recordCount) site record(s) across \(dataTypeCount) data type(s) in \(durationMs)ms"
    }
}

/// Erases a browsing session's stored data and confirms it is gone.
///
/// A non-persistent `WKWebsiteDataStore` is expected to die with its WebView,
/// but "expected to" is not "proven to". The store is owned by WebKit's network
/// process and torn down asynchronously, so releasing the last reference asks
/// for a wipe rather than performing one — and if the app is being suspended at
/// that moment, the ask can be the last thing that happens. This performs the
/// wipe, waits for WebKit to acknowledge it, re-reads to check, and reports what
/// went.
///
/// The store is retained here for the duration of the erase. That is what lets a
/// caller which cannot await — a synchronous teardown, the app suspending — still
/// get a completed wipe instead of a cancelled one.
@MainActor
final class IncognitoShredder {
    static let shared = IncognitoShredder()

    /// Stores mid-erase, retained so an erase started from a synchronous call
    /// site cannot be cut short by its store being released underneath it.
    private var inFlight: [WKWebsiteDataStore] = []

    /// Reports every completed erase, awaited or detached, so the run log can
    /// confirm the wipe actually happened. Counts only.
    var onReceipt: ((ShredReceipt) -> Void)?

    private init() {}

    /// Erases everything in `store` and waits for WebKit to acknowledge.
    @discardableResult
    func shred(_ store: WKWebsiteDataStore, label: String) async -> ShredReceipt {
        let stopwatch = Stopwatch()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()

        inFlight.append(store)
        defer { inFlight.removeAll { $0 === store } }

        let before = await store.dataRecords(ofTypes: types)
        await store.removeData(ofTypes: types, modifiedSince: .distantPast)

        // Deliberately *not* `URLCache.shared.removeAllCachedResponses()`. A lane
        // browses in a non-persistent store, which does not use the shared cache
        // at all — so clearing it erased nothing of the lane's and threw away the
        // app's own unrelated lookups, on every lane teardown in a run.

        // Proof rather than assumption: ask again and see what answers.
        let after = await store.dataRecords(ofTypes: types)

        let receipt = ShredReceipt(
            label: label,
            recordCount: before.count,
            dataTypeCount: types.count,
            durationMs: stopwatch.elapsedMs,
            didConfirm: after.isEmpty
        )
        onReceipt?(receipt)
        return receipt
    }

    /// Starts an erase that outlives its caller.
    ///
    /// For the endings that cannot await — a synchronous teardown, the app
    /// suspending — the store stays retained here until WebKit acknowledges.
    func shredDetached(_ store: WKWebsiteDataStore, label: String) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.shred(store, label: label)
        }
    }
}
