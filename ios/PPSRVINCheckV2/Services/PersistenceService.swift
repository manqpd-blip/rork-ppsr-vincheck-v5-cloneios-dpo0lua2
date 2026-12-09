import Foundation
import CoreGraphics

/// Everything `loadSettings()` hands back.
///
/// A named type rather than the eleven-element tuple this used to be. Two other
/// files spelled that tuple out in full to take it as a parameter, so adding one
/// setting meant editing three signatures and getting an error in a fourth place
/// that had nothing to do with the change.
nonisolated struct StoredSettings: Sendable {
    var email: String
    var maxConcurrency: Int
    var debugMode: Bool
    var appearanceMode: String
    var useEmailRotation: Bool
    var screenshotCropRect: CGRect?
    var testTimeout: TimeInterval
    var liveActivityEnabled: Bool
    /// How many cards one wave of a run may cover.
    var batchCap: Int
    /// Whether a finished import rolls straight into a run.
    var startsTestingAfterImport: Bool
    /// How long a card gets on the last step before the app steps in.
    var stallPolicy: StallPolicy
    /// The screen reader's two user-owned choices.
    var screenReaderPolicy: ScreenReaderPolicy
    /// Import rules, all on by default: JCB, Discover, and screenshot-verified purges.
    var excludeJCB: Bool
    var excludeDiscover: Bool
    var autoPurgeVerifiedDead: Bool
    /// Whether every report's browser session is destroyed with the report
    /// rather than reset and handed the next card.
    var freshSessionPerReport: Bool
    /// Whether card actions tokenise with Pay Advantage instead of running a
    /// PPSR report. Off by default — an absent key reads as false, so an
    /// update can never change what a run means by itself.
    var tokeniseModeEnabled: Bool
    /// Whether card actions pay the PayWay biller page instead. Off by
    /// default — an absent key reads as false, so an update can never turn
    /// spending on by itself.
    var wayModeEnabled: Bool = false
    /// The amount every $Way payment asks for, as its raw dollar figure.
    var wayAmount: Int = 50
    /// Whether the PayWay page is shown while a $Way run is going. On by
    /// default — an absent key reads as true.
    var wayLiveViewEnabled: Bool = true
    /// Whether card actions buy the BoatFacts hull report instead. Off by
    /// default — an absent key reads as false, so an update can never turn
    /// spending on by itself.
    var boatFactsCheckEnabled: Bool = false
    /// Whether a BoatFacts run drives the page invisibly: no live watch pane,
    /// no live watch sheet (proof screenshots still kept). Off by default — an absent key
    /// reads as false, so runs stay visible out of the box.
    var boatFactsHeadless: Bool = false
    /// Whether a failed PPSR report is put to the payment service for a second
    /// opinion. On by default, and while it is on the payment service does
    /// nothing else.
    var doubleCheckFailedWithTokenise: Bool
    /// When those second opinions happen.
    var doubleCheckTiming: DoubleCheckTiming
    /// The payment service address and the one customer code every card is
    /// stored against. Not secrets; editable in Settings.
    var payBaseURL: String
    var payCustomerCode: String
}

/// Why the stored library could not be used as it was found.
nonisolated enum CardStorageFault: Sendable, Equatable {
    /// Stored data exists but cannot be read as a library.
    ///
    /// The dangerous one. This used to read as "no cards", and the next save
    /// wrote that emptiness over the real file.
    case unreadableLibrary
    /// The library could not be turned into JSON, so nothing was written.
    case encodeFailed

    var message: String {
        switch self {
        case .unreadableLibrary:
            "The saved cards file could not be read. Saving is paused so it cannot be overwritten."
        case .encodeFailed:
            "The card library could not be prepared for saving, so the last change was not written."
        }
    }
}

@MainActor
final class PersistenceService {
    static let shared = PersistenceService()

    /// The last thing that went wrong with card storage, if anything.
    ///
    /// While this is `.unreadableLibrary` every write is refused: the file on
    /// disk is the only copy of the real library, and an app that could not read
    /// it has nothing worth putting in its place.
    private(set) var storageFault: CardStorageFault?

    /// Where an earlier build kept the whole card library.
    ///
    /// Still read on launch and still the marker that identifies an install
    /// predating file storage, but no longer written: a multi-megabyte blob in
    /// the preferences plist was re-encoded and flushed on the main thread on
    /// every small change.
    nonisolated static let cardsStorageKey = "saved_cards_v2"
    nonisolated static let settingsStorageKey = "app_settings_v3"
    /// The full library an earlier build pushed to iCloud. Read-only now — see
    /// `writeCloudSummary(count:working:)`.
    nonisolated static let legacyCloudCardsKey = "icloud_saved_cards_v2"
    /// The small counts record that replaced it.
    nonisolated static let cloudSummaryKey = "icloud_cards_summary_v1"
    /// The one-shot record of what "fresh session per report" defaulted to on
    /// this install, resolved the first time the question was asked.
    nonisolated static let freshSessionDefaultKey = "run.freshsession.default.v1"
    /// Cards with an open two-register death certificate awaiting the second register's say.
    nonisolated static let pendingDeathCertificatesKey = "pending_death_certificate_ids_v1"

    private let cardsKey = PersistenceService.cardsStorageKey
    private let settingsKey = PersistenceService.settingsStorageKey
    private let iCloudCardsKey = PersistenceService.legacyCloudCardsKey

    /// How long changes settle before they are written.
    private static let saveDebounce: Duration = .milliseconds(700)

    /// The library waiting to be written, if any.
    private var cardsAwaitingSave: [TestCard]?
    private var saveDebounceTask: Task<Void, Never>?

    /// One-shot migration that switches email rotation, retry-on-unclear and
    /// screenshot capture on for installs that predate them being default.
    ///
    /// Changing the fallback values alone would not reach anyone who had already
    /// saved settings, because the previous build always wrote all three keys as
    /// false. Bumping `settingsKey` would work but would also discard the user's
    /// email, concurrency and appearance, so only these three are migrated.
    private let defaultsMigrationKey = "settings_defaults_on_by_default_v1"

    /// One-shot migration that moves the old default of 8 concurrent sessions to 4.
    ///
    /// Lowering the fallback alone would never reach an install that already saved
    /// 8, and 8 was the previous default rather than a deliberate choice — so only
    /// exactly 8 is rewritten. Any other stored value was picked on purpose.
    private let concurrencyMigrationKey = "settings_default_concurrency_four_v1"

    /// One-shot migration that moves the old 90s per-card limit to 60s.
    ///
    /// Same reasoning as the concurrency migration beside it: lowering the fallback
    /// alone would never reach an install that had already saved 90, and 90 was the
    /// previous default rather than a decision anybody made.
    private let timeoutMigrationKey = "settings_default_timeout_sixty_v1"

    /// The number of concurrent sessions a fresh install starts with.
    static let defaultConcurrency: Int = 4

    private let store = NSUbiquitousKeyValueStore.default

    /// Whether this device already carries data written by an earlier build.
    ///
    /// Used to tell an install that predates a changed default from a genuinely
    /// new one. Checks every place the library has ever lived, so it stays true
    /// no matter which of them has been migrated yet.
    nonisolated static var hasExistingInstallData: Bool {
        let defaults = UserDefaults.standard
        if defaults.data(forKey: cardsStorageKey) != nil { return true }
        if defaults.object(forKey: settingsStorageKey) != nil { return true }
        if let url = cardsFileURL(creatingDirectory: false),
           FileManager.default.fileExists(atPath: url.path) {
            return true
        }
        return false
    }

    /// What "fresh session per report" defaults to on an install that never
    /// stored the choice.
    ///
    /// A genuinely new install starts with the strongest separation on. An
    /// install carrying data from an earlier build keeps the pooled behaviour
    /// it already had, so an update never changes how someone's runs behave
    /// without them opting in. The answer is resolved once and remembered, so
    /// the data that proved an existing install can disappear later without
    /// the default flipping on afterwards.
    nonisolated static func resolveFreshSessionDefault() -> Bool {
        let defaults = UserDefaults.standard
        if let stored = defaults.object(forKey: freshSessionDefaultKey) as? Bool {
            return stored
        }
        let resolved = !hasExistingInstallData
        defaults.set(resolved, forKey: freshSessionDefaultKey)
        return resolved
    }

    /// The card library's file on disk.
    nonisolated static func cardsFileURL(creatingDirectory: Bool) -> URL? {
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
        return directory.appendingPathComponent("saved_cards_v2.json")
    }

    /// The previous good copy of the library, kept for one generation.
    nonisolated static func cardsBackupFileURL(creatingDirectory: Bool) -> URL? {
        cardsFileURL(creatingDirectory: creatingDirectory)?
            .deletingLastPathComponent()
            .appendingPathComponent("saved_cards_v2.backup.json")
    }

    /// Where cards go when they are removed rather than deleted.
    nonisolated static func removedCardsFileURL(creatingDirectory: Bool) -> URL? {
        cardsFileURL(creatingDirectory: creatingDirectory)?
            .deletingLastPathComponent()
            .appendingPathComponent("removed_cards_v1.json")
    }

    /// How many removed cards are kept before the oldest are dropped.
    static let removedCardLimit = 500

    /// A card library already serialised, ready to be written.
    ///
    /// Serialisation happens on the main actor beside the flattening, so a value
    /// JSON cannot represent is caught where it can be reported instead of
    /// vanishing inside a detached write. Carrying `Data` rather than
    /// `[[String: Any]]` also makes this genuinely `Sendable`.
    private struct EncodedCards: Sendable {
        let data: Data
        let count: Int
        let workingCount: Int
    }

    /// Queues the library to be written once changes settle.
    ///
    /// Every card change ends here, and a run reaches this many times a second.
    /// Writing on the spot meant encoding the entire library and flushing it to
    /// the preferences plist and to iCloud, on the main thread, between frames.
    /// The work is now coalesced and moved off the main thread; anything still
    /// waiting is forced out by `flushCardSaves()` before the app can lose it.
    func saveCards(_ cards: [TestCard], allowingEmptyLibrary: Bool = false) {
        guard permitsWrite(of: cards, allowingEmptyLibrary: allowingEmptyLibrary) else { return }
        cardsAwaitingSave = cards
        saveDebounceTask?.cancel()
        saveDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDebounce)
            guard !Task.isCancelled else { return }
            self?.writePendingInBackground()
        }
    }

    /// Writes the library immediately, without waiting for changes to settle.
    ///
    /// For callers that may not be alive a moment from now — an intent handling
    /// a single tap, or the app being told it is about to be suspended.
    func saveCardsNow(_ cards: [TestCard], allowingEmptyLibrary: Bool = false) {
        guard permitsWrite(of: cards, allowingEmptyLibrary: allowingEmptyLibrary) else { return }
        cardsAwaitingSave = cards
        flushCardSaves()
    }

    /// Whether this library may be written over the one already stored.
    ///
    /// Two refusals, both about the same accident. An install whose file could
    /// not be read holds no library worth saving, and an empty library is only
    /// ever written when someone deliberately emptied it — anywhere else, zero
    /// cards means something upstream lost them.
    private func permitsWrite(of cards: [TestCard], allowingEmptyLibrary: Bool) -> Bool {
        Self.permitsWrite(
            isEmpty: cards.isEmpty,
            allowingEmptyLibrary: allowingEmptyLibrary,
            hasStoredCards: Self.hasStoredCards(),
            fault: storageFault
        )
    }

    /// The refusal rule on its own, with no storage behind it.
    nonisolated static func permitsWrite(
        isEmpty: Bool,
        allowingEmptyLibrary: Bool,
        hasStoredCards: Bool,
        fault: CardStorageFault?
    ) -> Bool {
        if fault == .unreadableLibrary { return false }
        if isEmpty && !allowingEmptyLibrary && hasStoredCards { return false }
        return true
    }

    /// Whether a non-empty library is currently on disk.
    private nonisolated static func hasStoredCards() -> Bool {
        guard case .rows(let rows) = readStoredRows() else { return false }
        return !rows.isEmpty
    }

    /// Forces out anything waiting. Safe to call when nothing is pending.
    /// Also flushes CardLedger so a kill between the two 700ms debounces cannot
    /// leave Working cards with a Failed ledger row (or the reverse).
    func flushCardSaves() {
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        guard let cards = cardsAwaitingSave else {
            CardLedger.shared.flush()
            return
        }
        cardsAwaitingSave = nil
        guard let encoded = Self.encode(cards) else {
            storageFault = .encodeFailed
            AppLog.failure(AppLog.persistence, "Card library encode failed during flush")
            CardLedger.shared.flush()
            return
        }
        Self.write(encoded)
        CardLedger.shared.flush()
    }

    /// The debounce firing: encode here, write off the main thread.
    ///
    /// SAFETY: only one detached card-library write is in flight at a time
    /// because `saveDebounceTask` coalesces callers and clears
    /// `cardsAwaitingSave` before hopping off MainActor. Overlapping
    /// generations are not actor-serialised; `lastWriteFailure` is the
    /// single shared outcome string readers observe after save returns.
    private func writePendingInBackground() {
        saveDebounceTask = nil
        guard let cards = cardsAwaitingSave else { return }
        cardsAwaitingSave = nil
        guard let encoded = Self.encode(cards) else {
            storageFault = .encodeFailed
            AppLog.failure(AppLog.persistence, "Card library encode failed before detached write")
            return
        }
        Task.detached(priority: .utility) {
            Self.write(encoded)
        }
    }

    private nonisolated static func write(_ encoded: EncodedCards) {
        // One generation of rollback, taken before the file is replaced, so a
        // library that later reads as unreadable has somewhere to fall back to
        // instead of being mistaken for no cards at all.
        backUpCurrentLibrary()

        let sealed: Data
        do {
            sealed = try CardVault.seal(encoded.data)
        } catch {
            AppLog.failure(AppLog.persistence, "Card library seal failed", error: error)
            lastWriteFailure = "The card library could not be sealed for storage."
            return
        }

        guard let url = cardsFileURL(creatingDirectory: true) else {
            AppLog.failure(AppLog.persistence, "Card library write failed: no file URL")
            lastWriteFailure = "The card library could not be saved to disk. "
                + "Recent changes are only in memory — free some space and try again."
            writeCloudSummary(count: encoded.count, working: encoded.workingCount)
            return
        }
        do {
            try sealed.write(to: url, options: .atomic)
            // The file is the record now, so the plist copy is dead weight —
            // several megabytes read into memory at every launch.
            UserDefaults.standard.removeObject(forKey: cardsStorageKey)
            // The blob an even earlier build pushed to iCloud is dead weight too,
            // and worse: it sat in the key-value store forever, holding a stale
            // copy of the library that a reinstall would happily read back as if
            // it were current. Cleared once the file write has succeeded, so the
            // fallback chain is never cut before there is something to fall back
            // to.
            clearLegacyCloudLibrary()
            lastWriteFailure = nil
        } catch {
            // Deliberately not the plist. A library of any size lands in the
            // preferences file, which is re-encoded and flushed on the main
            // thread on every small change — a save that "succeeded" this way
            // was trading a lost library for a frozen app. It fails where
            // somebody can see it instead.
            AppLog.failure(AppLog.persistence, "Card library disk write failed", error: error)
            lastWriteFailure = "The card library could not be saved to disk. "
                + "Recent changes are only in memory — free some space and try again."
        }
        writeCloudSummary(count: encoded.count, working: encoded.workingCount)
    }

    /// Set when the library could not be written, so the app can say so rather
    /// than carrying on as if it had saved.
    /// SAFETY: published from a single detached writer generation at a time;
    /// readers only display the string on the main actor after save returns.
    nonisolated(unsafe) private(set) static var lastWriteFailure: String?

    /// Drops the whole-library blob an early build pushed to iCloud.
    ///
    /// It is only ever read as a last resort, so removing it once the file has
    /// been written costs nothing and stops a stale copy of the library living
    /// in the key-value store indefinitely.
    private nonisolated static func clearLegacyCloudLibrary() {
        let store = NSUbiquitousKeyValueStore.default
        guard store.data(forKey: legacyCloudCardsKey) != nil else { return }
        store.removeObject(forKey: legacyCloudCardsKey)
    }

    /// Copies the current library aside, if there is a readable one.
    private nonisolated static func backUpCurrentLibrary() {
        guard case .rows(let rows) = readStoredRows(), !rows.isEmpty else { return }
        guard let source = cardsFileURL(creatingDirectory: false),
              let backup = cardsBackupFileURL(creatingDirectory: true) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: source)
        } catch {
            AppLog.failure(AppLog.persistence, "Card library backup read failed", error: error)
            return
        }
        do {
            try data.write(to: backup, options: .atomic)
        } catch {
            AppLog.failure(AppLog.persistence, "Card library backup write failed", error: error)
        }
    }

    /// Publishes counts to iCloud instead of the whole library.
    ///
    /// The key-value store caps a value at 1MB and the account at 1MB, and it
    /// fails silently past either — so a library of any size was being "synced"
    /// to nothing at all. Counts always fit.
    private nonisolated static func writeCloudSummary(count: Int, working: Int) {
        let summary: [String: Any] = [
            "count": count,
            "working": working,
            "updatedAt": Date().timeIntervalSince1970,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: summary) else { return }
        // No `synchronize()`. The key-value store schedules its own upload, and
        // the call only forces a write to the local on-disk copy — which happens
        // anyway. Apple documents it as unnecessary in normal use.
        NSUbiquitousKeyValueStore.default.set(data, forKey: cloudSummaryKey)
    }

    /// Main-actor by necessity: reading a `TestCard` is main-actor work. Only the
    /// serialised result crosses over to be written.
    ///
    /// Returns `nil` when the library cannot be turned into JSON. That used to be
    /// a discarded `try?` inside the write, so one card holding a value JSON
    /// cannot represent silently threw away the save for every card.
    private static func encode(_ cards: [TestCard]) -> EncodedCards? {
        let rows = rows(for: cards)
        guard let data = try? JSONSerialization.data(withJSONObject: rows) else { return nil }
        return EncodedCards(
            data: data,
            count: cards.count,
            workingCount: cards.reduce(into: 0) { total, card in
                if card.status == .working { total += 1 }
            }
        )
    }

    private static func rows(for cards: [TestCard]) -> [[String: Any]] {
        cards.map { card -> [String: Any] in
            var dict: [String: Any] = [
                "id": card.id,
                "number": card.number,
                "expiryMonth": card.expiryMonth,
                "expiryYear": card.expiryYear,
                "cvv": card.cvv,
                "brand": card.brand.rawValue,
                "addedAt": card.addedAt.timeIntervalSince1970,
                "status": card.status.rawValue,
            ]

            let results = card.testResults.map { result -> [String: Any] in
                var r: [String: Any] = [
                    "id": result.id.uuidString,
                    "timestamp": result.timestamp.timeIntervalSince1970,
                    "success": result.success,
                    "vin": result.vin,
                    "duration": result.duration,
                    "requeued": result.requeued,
                ]
                if let err = result.errorMessage {
                    r["errorMessage"] = err
                }
                if let route = result.route {
                    r["routeMode"] = route.mode.rawValue
                    r["routePreferred"] = route.isPreferred
                    r["routeLabel"] = route.label
                }
                if let timeline = result.timeline {
                    r["timeline"] = timeline.storageDictionary()
                }
                if let outcome = result.outcome {
                    r["outcome"] = outcome
                }
                return r
            }
            dict["testResults"] = results

            if let billing = card.billing, !billing.isEmpty {
                dict["billing"] = [
                    "cardholderName": billing.cardholderName,
                    "addressLine1": billing.addressLine1,
                    "city": billing.city,
                    "state": billing.state,
                    "postcode": billing.postcode,
                    "country": billing.country,
                    "phone": billing.phone,
                    "email": billing.email,
                    "bank": billing.bank,
                    "baseLabel": billing.baseLabel,
                    "baseOriginal": billing.baseOriginal,
                    "payPrice": billing.payPrice,
                    "notes": billing.notes,
                ]
            }

            if let info = card.importInfo, info.hasAnything || !info.sourceName.isEmpty {
                dict["importInfo"] = [
                    "repairedCheckDigit": info.repairedCheckDigit,
                    "originalNumber": info.originalNumber,
                    "failsChecksum": info.failsChecksum,
                    "warnings": info.warnings,
                    "sourceName": info.sourceName,
                ]
            }

            if let binData = card.binData {
                dict["binData"] = binData.storageDictionary
            }

            if let tokenisation = card.tokenisation {
                dict["tokenisation"] = tokenisation.storageDictionary()
            }

            if let mark = card.retestMark {
                dict["retestMark"] = mark.storageDictionary()
            }

            if let settlement = card.failSettlement {
                dict["failSettlement"] = settlement.storageDictionary()
            }

            if let payment = card.paymentBadge {
                dict["paymentBadge"] = payment.storageDictionary()
            }

            // The whole payment history, so a card that paid several times is
            // counted several times. The badge stays too: older app versions
            // and the migration path read it.
            if !card.paymentHistory.isEmpty {
                dict["paymentHistory"] = card.paymentHistory.map { $0.storageDictionary() }
            }

            // The BoatFacts register's own history, same shape, same reason:
            // a card that has bought several $15 reports is counted several
            // times, and the record outlives the card list.
            if !card.boatFactsHistory.isEmpty {
                dict["boatFactsHistory"] = card.boatFactsHistory.map { $0.storageDictionary() }
            }

            if card.needsPayWayVerify {
                dict["needsPayWayVerify"] = true
            }

            // Only ever set while a payment or tokenise holds the spinner. It
            // has to be on disk, because the kill it guards against takes the
            // closure that would otherwise have put the card back.
            if let busyRestore = card.busyRestoreStatus {
                dict["busyRestoreStatus"] = busyRestore.rawValue
            }

            return dict
        }
    }

    func loadCards() -> [TestCard] {
        switch Self.readStoredRows() {
        case .none:
            storageFault = nil
            return []

        case .rows(let array):
            storageFault = nil
            return Self.decode(array)

        case .unreadable:
            // Stored data exists but cannot be read. Try the rolling backup
            // before concluding anything, and if that fails too, refuse every
            // write until the user has been told — handing back an empty list
            // and letting the next save flush it to disk is how a whole library
            // disappears.
            if let rows = Self.readBackupRows(), !rows.isEmpty {
                storageFault = nil
                return Self.decode(rows)
            }
            storageFault = .unreadableLibrary
            return []
        }
    }

    /// What was found where the library is stored.
    private nonisolated enum StoredRows {
        /// Nothing has ever been written here.
        case none
        /// A readable library, possibly an empty one.
        case rows([[String: Any]])
        /// Data is present but is not a library.
        case unreadable
    }

    private nonisolated static func readStoredRows() -> StoredRows {
        guard let data = storedCardData() else { return .none }
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return .unreadable
        }
        return .rows(array)
    }

    private nonisolated static func readBackupRows() -> [[String: Any]]? {
        guard let url = cardsBackupFileURL(creatingDirectory: false),
              let data = try? Data(contentsOf: url),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        return array
    }

    /// The newest copy of the library, wherever it happens to live.
    ///
    /// In order: the file, the plist an earlier build wrote, then the full blob
    /// an even earlier build pushed to iCloud. The first save afterwards writes
    /// the file and clears the plist, so this settles on the file for good.
    private nonisolated static func storedCardData() -> Data? {
        if let url = cardsFileURL(creatingDirectory: false),
           let data = try? Data(contentsOf: url) {
            do {
                return try CardVault.open(data)
            } catch {
                AppLog.failure(AppLog.persistence, "Card library open failed", error: error)
                return nil
            }
        }
        if let data = UserDefaults.standard.data(forKey: cardsStorageKey) {
            // Legacy plaintext plist — accepted once; next save re-seals to file.
            return data
        }
        // Legacy iCloud KVS blob deliberately ignored: it may hold plaintext CHD.
        // clearLegacyCloudLibrary() still runs after a successful sealed write.
        if NSUbiquitousKeyValueStore.default.data(forKey: legacyCloudCardsKey) != nil {
            AppLog.security.warning("Ignoring legacy iCloud card blob; will clear after next sealed save")
        }
        return nil
    }

    private static func decode(_ array: [[String: Any]]) -> [TestCard] {
        array.compactMap { dict -> TestCard? in
            guard let number = dict["number"] as? String,
                  let expiryMonth = dict["expiryMonth"] as? String,
                  let expiryYear = dict["expiryYear"] as? String,
                  let cvv = dict["cvv"] as? String else { return nil }

            let card = TestCard(number: number, expiryMonth: expiryMonth, expiryYear: expiryYear, cvv: cvv)

            if let id = dict["id"] as? String {
                card.overrideId(id)
            }
            if let statusRaw = dict["status"] as? String {
                if let status = CardStatus(rawValue: statusRaw) {
                    card.status = status
                } else if CardResultMigration.isRetiredStoredStatus(statusRaw) {
                    // Written by a build in which being stored with the payment
                    // service was a result. It is a badge now, and the card is
                    // untested — which is what it always actually was, since a
                    // tokenisation never asked PPSR anything.
                    card.status = .untested
                }
            }
            if let addedTs = dict["addedAt"] as? TimeInterval {
                card.overrideAddedAt(Date(timeIntervalSince1970: addedTs))
            }

            if let results = dict["testResults"] as? [[String: Any]] {
                card.testResults = results.compactMap { r in
                    guard let success = r["success"] as? Bool,
                          let vin = r["vin"] as? String,
                          let duration = r["duration"] as? TimeInterval,
                          let ts = r["timestamp"] as? TimeInterval else { return nil }
                    // An attempt stored before routes were recorded keeps a nil
                    // stamp: "not known" is the truth, and inventing today's mode
                    // for a month-old result would be the one dishonest option.
                    var route: RouteStamp?
                    if let modeRaw = r["routeMode"] as? String,
                       let mode = NetworkMode(rawValue: modeRaw) {
                        route = RouteStamp(
                            mode: mode,
                            isPreferred: r["routePreferred"] as? Bool ?? true,
                            label: r["routeLabel"] as? String ?? mode.shortName
                        )
                    }
                    var timeline: AttemptTimeline?
                    if let timelineDict = r["timeline"] as? [String: Any] {
                        timeline = AttemptTimeline(storageDictionary: timelineDict)
                    }
                    return CardTestResult(
                        success: success,
                        vin: vin,
                        duration: duration,
                        errorMessage: r["errorMessage"] as? String,
                        requeued: r["requeued"] as? Bool ?? false,
                        route: route,
                        timeline: timeline,
                        outcome: r["outcome"] as? String,
                        timestamp: Date(timeIntervalSince1970: ts)
                    )
                }
            }

            // Billing details arrived after the first cards were saved, so their
            // absence is normal and must never invalidate a stored card.
            if let billingDict = dict["billing"] as? [String: Any] {
                card.billing = BillingAddress(
                    cardholderName: billingDict["cardholderName"] as? String ?? "",
                    addressLine1: billingDict["addressLine1"] as? String ?? "",
                    city: billingDict["city"] as? String ?? "",
                    state: billingDict["state"] as? String ?? "",
                    postcode: billingDict["postcode"] as? String ?? "",
                    country: billingDict["country"] as? String ?? "",
                    phone: billingDict["phone"] as? String ?? "",
                    email: billingDict["email"] as? String ?? "",
                    bank: billingDict["bank"] as? String ?? "",
                    baseLabel: billingDict["baseLabel"] as? String ?? "",
                    baseOriginal: billingDict["baseOriginal"] as? String ?? "",
                    payPrice: billingDict["payPrice"] as? String ?? "",
                    notes: billingDict["notes"] as? String ?? ""
                )
            }

            if let infoDict = dict["importInfo"] as? [String: Any] {
                card.importInfo = CardImportInfo(
                    repairedCheckDigit: infoDict["repairedCheckDigit"] as? Bool ?? false,
                    originalNumber: infoDict["originalNumber"] as? String ?? "",
                    failsChecksum: infoDict["failsChecksum"] as? Bool ?? false,
                    warnings: infoDict["warnings"] as? [String] ?? [],
                    sourceName: infoDict["sourceName"] as? String ?? ""
                )
            }

            if let binDict = dict["binData"] as? [String: Any] {
                card.binData = BINDetails.from(storage: binDict)
            }

            if let tokenisationDict = dict["tokenisation"] as? [String: Any],
               let tokenisation = TokenisationRecord(storage: tokenisationDict) {
                card.tokenisation = tokenisation
            }

            if let markDict = dict["retestMark"] as? [String: Any],
               let mark = RetestMark(storage: markDict) {
                card.retestMark = mark
            }

            if let settlementDict = dict["failSettlement"] as? [String: Any],
               let settlement = FailSettlement(storage: settlementDict) {
                card.failSettlement = settlement
            }

            // History first: assigning the badge keeps it in step, and an old
            // library with no history array is seeded from the badge itself.
            if let historyDicts = dict["paymentHistory"] as? [[String: Any]] {
                card.paymentHistory = historyDicts.compactMap { CardPaymentBadge(storage: $0) }
            }

            if let boatFactsDicts = dict["boatFactsHistory"] as? [[String: Any]] {
                card.boatFactsHistory = boatFactsDicts.compactMap { CardPaymentBadge(storage: $0) }
            }

            if let paymentDict = dict["paymentBadge"] as? [String: Any],
               let payment = CardPaymentBadge(storage: paymentDict) {
                card.paymentBadge = payment
            }

            card.needsPayWayVerify = dict["needsPayWayVerify"] as? Bool ?? false

            if let busyRaw = dict["busyRestoreStatus"] as? String,
               let busyRestore = CardStatus(rawValue: busyRaw) {
                card.busyRestoreStatus = busyRestore
            }

            return card
        }
    }

    // MARK: - Removed cards

    /// Writes the Removed list, newest first, keeping the most recent
    /// `removedCardLimit` entries.
    ///
    /// Its own file: a removed card must survive whatever happens to the live
    /// library, and the two are never written in the same breath.
    func saveRemovedCards(_ removed: [RemovedCard]) {
        let trimmed = Array(removed.prefix(Self.removedCardLimit))
        let cardRows = Self.rows(for: trimmed.map(\.card))
        let rows = zip(trimmed, cardRows).map { entry, row -> [String: Any] in
            var row = row
            row["removedAt"] = entry.removedAt.timeIntervalSince1970
            row["removedReason"] = entry.reason.rawValue
            return row
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rows),
              let url = Self.removedCardsFileURL(creatingDirectory: true) else { return }
        do {
            let sealed = try CardVault.seal(data)
            try sealed.write(to: url, options: .atomic)
        } catch {
            AppLog.failure(AppLog.persistence, "Removed cards seal failed", error: error)
        }
    }

    func loadRemovedCards() -> [RemovedCard] {
        guard let url = Self.removedCardsFileURL(creatingDirectory: false),
              let stored = try? Data(contentsOf: url) else {
            return []
        }
        let data: Data
        do {
            let wasPlaintext = !CardVault.isSealedPayload(stored)
            // Sealed blob, or legacy plaintext accepted once and re-sealed below.
            data = try CardVault.open(stored)
            if wasPlaintext, let sealed = try? CardVault.seal(data) {
                try? sealed.write(to: url, options: .atomic)
            }
        } catch {
            AppLog.failure(AppLog.persistence, "Removed cards open failed", error: error)
            return []
        }
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        // Decoded a row at a time so one unreadable entry cannot shift the
        // reasons and dates of every entry after it.
        return rows.compactMap { row -> RemovedCard? in
            guard let card = Self.decode([row]).first else { return nil }
            let reason = (row["removedReason"] as? String)
                .flatMap(CardRemovalReason.init(rawValue:)) ?? .userDeleted
            let removedAt = (row["removedAt"] as? TimeInterval)
                .map { Date(timeIntervalSince1970: $0) } ?? Date()
            return RemovedCard(card: card, reason: reason, removedAt: removedAt)
        }
    }

    func saveSettings(
        email: String,
        maxConcurrency: Int,
        debugMode: Bool,
        appearanceMode: String,
        useEmailRotation: Bool,
        screenshotCropRect: CGRect = .zero,
        testTimeout: TimeInterval = AutomationEngine.defaultTimeout,
        liveActivityEnabled: Bool = true,
        batchCap: Int = BatchCap.default.rawValue,
        startsTestingAfterImport: Bool = false,
        stallPolicy: StallPolicy = .default,
        screenReaderPolicy: ScreenReaderPolicy = .default,
        excludeJCB: Bool = true,
        excludeDiscover: Bool = true,
        autoPurgeVerifiedDead: Bool = true,
        freshSessionPerReport: Bool = true,
        tokeniseModeEnabled: Bool = false,
        wayModeEnabled: Bool = false,
        wayAmount: Int = 50,
        wayLiveViewEnabled: Bool = true,
        boatFactsCheckEnabled: Bool = false,
        boatFactsHeadless: Bool = false,
        doubleCheckFailedWithTokenise: Bool = true,
        doubleCheckTiming: DoubleCheckTiming = .endOfRun,
        payBaseURL: String = PayAdvantageStore.defaultBaseURL,
        payCustomerCode: String = PayAdvantageStore.defaultCustomerCode
    ) {
        var dict: [String: Any] = [
            "email": email,
            "maxConcurrency": maxConcurrency,
            "debugMode": debugMode,
            "appearanceMode": appearanceMode,
            "useEmailRotation": useEmailRotation,
            "testTimeout": testTimeout,
            "liveActivityEnabled": liveActivityEnabled,
            "batchCap": batchCap,
            "startsTestingAfterImport": startsTestingAfterImport,
            "stuckRescueEnabled": stallPolicy.isEnabled,
            "stuckRescueResubmitAfter": stallPolicy.resubmitAfter,
            "stuckRescueRequeueAfter": stallPolicy.requeueAfter,
            "cloudReaderEnabled": screenReaderPolicy.allowsCloudTier,
            "confirmsRepairedNumber": screenReaderPolicy.confirmsRepairedNumber,
            "excludeJCB": excludeJCB,
            "excludeDiscover": excludeDiscover,
            "autoPurgeVerifiedDead": autoPurgeVerifiedDead,
            "freshSessionPerReport": freshSessionPerReport,
            "tokeniseModeEnabled": tokeniseModeEnabled,
            "wayModeEnabled": wayModeEnabled,
            "wayAmount": wayAmount,
            "wayLiveViewEnabled": wayLiveViewEnabled,
            "boatFactsCheckEnabled": boatFactsCheckEnabled,
            "boatFactsHeadless": boatFactsHeadless,
            "doubleCheckFailedWithTokenise": doubleCheckFailedWithTokenise,
            "doubleCheckTiming": doubleCheckTiming.rawValue,
            "payBaseURL": payBaseURL,
            "payCustomerCode": payCustomerCode,
        ]
        if screenshotCropRect != .zero {
            dict["cropX"] = Double(screenshotCropRect.origin.x)
            dict["cropY"] = Double(screenshotCropRect.origin.y)
            dict["cropW"] = Double(screenshotCropRect.size.width)
            dict["cropH"] = Double(screenshotCropRect.size.height)
        }
        UserDefaults.standard.set(dict, forKey: settingsKey)
    }

    func savePendingDeathCertificates(_ ids: Set<String>) {
        if ids.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.pendingDeathCertificatesKey)
        } else {
            UserDefaults.standard.set(Array(ids).sorted(), forKey: Self.pendingDeathCertificatesKey)
        }
    }

    func loadPendingDeathCertificates() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: Self.pendingDeathCertificatesKey) ?? [])
    }

    func loadSettings() -> StoredSettings? {
        guard let dict = UserDefaults.standard.dictionary(forKey: settingsKey) else { return nil }

        var cropRect: CGRect?
        if let x = dict["cropX"] as? Double,
           let y = dict["cropY"] as? Double,
           let w = dict["cropW"] as? Double,
           let h = dict["cropH"] as? Double {
            cropRect = CGRect(x: x, y: y, width: w, height: h)
        }

        let hasMigratedDefaults = UserDefaults.standard.bool(forKey: defaultsMigrationKey)
        if !hasMigratedDefaults {
            UserDefaults.standard.set(true, forKey: defaultsMigrationKey)
        }

        var concurrency = dict["maxConcurrency"] as? Int ?? Self.defaultConcurrency
        if !UserDefaults.standard.bool(forKey: concurrencyMigrationKey) {
            UserDefaults.standard.set(true, forKey: concurrencyMigrationKey)
            if concurrency == 8 {
                concurrency = Self.defaultConcurrency
            }
        }

        // A stored timeout shorter than the engine's own retry budget can never
        // complete a check, so an old 30s value is raised rather than honoured.
        let storedTimeout = dict["testTimeout"] as? TimeInterval ?? AutomationEngine.defaultTimeout
        var usableTimeout = max(storedTimeout, AutomationEngine.minimumViableTimeout)

        // The old 90s default existed to outlast a stalled card. The stall is now
        // handled where it happens, so exactly 90 — the previous default rather than
        // a deliberate choice — is moved to the new one. Any other stored figure was
        // picked on purpose and is left alone.
        if !UserDefaults.standard.bool(forKey: timeoutMigrationKey) {
            UserDefaults.standard.set(true, forKey: timeoutMigrationKey)
            if usableTimeout == 90 {
                usableTimeout = AutomationEngine.defaultTimeout
            }
        }

        return StoredSettings(
            email: dict["email"] as? String ?? "dev@test.ppsr.gov.au",
            maxConcurrency: concurrency,
            debugMode: hasMigratedDefaults ? (dict["debugMode"] as? Bool ?? true) : true,
            appearanceMode: dict["appearanceMode"] as? String ?? "Dark",
            useEmailRotation: hasMigratedDefaults ? (dict["useEmailRotation"] as? Bool ?? true) : true,
            screenshotCropRect: cropRect,
            testTimeout: usableTimeout,
            liveActivityEnabled: dict["liveActivityEnabled"] as? Bool ?? true,
            batchCap: dict["batchCap"] as? Int ?? BatchCap.default.rawValue,
            // Defaults to off, and stays off for everyone who has ever run this
            // app before: an absent key reads as false, so an update can never
            // switch spending on by itself.
            startsTestingAfterImport: dict["startsTestingAfterImport"] as? Bool ?? false,
            // The one default here that is deliberately on for an existing install
            // as well as a new one. It starts nothing: it rescues a search that has
            // already been paid for and is about to be thrown away, so an absent key
            // reading as "on" cannot cost anybody anything.
            stallPolicy: StallPolicy(
                isEnabled: dict["stuckRescueEnabled"] as? Bool ?? StallPolicy.default.isEnabled,
                resubmitAfter: dict["stuckRescueResubmitAfter"] as? TimeInterval
                    ?? StallPolicy.default.resubmitAfter,
                requeueAfter: dict["stuckRescueRequeueAfter"] as? TimeInterval
                    ?? StallPolicy.default.requeueAfter
            ),
            // Both absent keys read as the shipped default, which is what an
            // install predating these switches gets: the cloud tier on exactly as
            // it already was, and the second look on because it only ever prevents
            // spending rather than causing any.
            screenReaderPolicy: ScreenReaderPolicy(
                allowsCloudTier: dict["cloudReaderEnabled"] as? Bool
                    ?? ScreenReaderPolicy.default.allowsCloudTier,
                confirmsRepairedNumber: dict["confirmsRepairedNumber"] as? Bool
                    ?? ScreenReaderPolicy.default.confirmsRepairedNumber
            ),
            // All three read as on when absent: they are the new defaults, and
            // none of them can start anything or spend anything.
            excludeJCB: dict["excludeJCB"] as? Bool ?? true,
            excludeDiscover: dict["excludeDiscover"] as? Bool ?? true,
            autoPurgeVerifiedDead: dict["autoPurgeVerifiedDead"] as? Bool ?? true,
            // Not a plain on-by-default: resolved once per install, as on for a
            // genuinely new install and off for one that predates the switch —
            // see `resolveFreshSessionDefault()`.
            freshSessionPerReport: dict["freshSessionPerReport"] as? Bool
                ?? Self.resolveFreshSessionDefault(),
            tokeniseModeEnabled: dict["tokeniseModeEnabled"] as? Bool ?? false,
            wayModeEnabled: dict["wayModeEnabled"] as? Bool ?? false,
            wayAmount: dict["wayAmount"] as? Int ?? 50,
            wayLiveViewEnabled: dict["wayLiveViewEnabled"] as? Bool ?? true,
            boatFactsCheckEnabled: dict["boatFactsCheckEnabled"] as? Bool ?? false,
            // Off when absent: watching a run cost nothing and hid nothing, so
            // an install that predates the switch keeps its visible runs.
            boatFactsHeadless: dict["boatFactsHeadless"] as? Bool ?? false,
            // On when absent, for a new install and an old one alike. It cannot
            // start a run or spend a PPSR search; it only questions a fail that
            // has already been paid for, which is money already gone.
            doubleCheckFailedWithTokenise: dict["doubleCheckFailedWithTokenise"] as? Bool ?? true,
            doubleCheckTiming: (dict["doubleCheckTiming"] as? String)
                .flatMap(DoubleCheckTiming.init(rawValue:)) ?? .endOfRun,
            payBaseURL: dict["payBaseURL"] as? String ?? PayAdvantageStore.defaultBaseURL,
            // Read through the store's own filter rather than straight out of
            // the file: anybody who opened Settings before the bad default was
            // retired has `customer_1` saved here, and handing it back would
            // put every card in front of a service certain to refuse it.
            payCustomerCode: Self.usableCustomerCode(dict["payCustomerCode"] as? String)
        )
    }

    /// A saved customer code, or nothing when the saved one cannot work.
    private static func usableCustomerCode(_ saved: String?) -> String {
        let trimmed = (saved ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != PayAdvantageStore.retiredCustomerCode else {
            return PayAdvantageStore.defaultCustomerCode
        }
        return trimmed
    }

    /// Legacy iCloud full-library sync is retired.
    ///
    /// Older builds pushed the whole card library (including CHD) into the
    /// key-value store. This build never decodes that blob — it clears it and
    /// relies on the sealed on-device file plus the summary-only cloud key.
    func syncFromiCloud() -> [TestCard]? {
        store.synchronize()
        if store.data(forKey: iCloudCardsKey) != nil {
            Self.clearLegacyCloudLibrary()
        }
        return nil
    }

    /// What iCloud last heard about the library, for display.
    func cloudSummary() -> (count: Int, working: Int, updatedAt: Date)? {
        guard let data = store.data(forKey: Self.cloudSummaryKey),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let count = dict["count"] as? Int,
              let working = dict["working"] as? Int,
              let updated = dict["updatedAt"] as? TimeInterval else {
            return nil
        }
        return (count, working, Date(timeIntervalSince1970: updated))
    }
}
