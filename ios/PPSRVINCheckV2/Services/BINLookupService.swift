import Foundation

/// Looks up what is known about a card range, deciding between several providers.
///
/// The old arrangement asked three sources in order and let the first answer for a
/// field win. That quietly turned whichever endpoint happened to be fastest into
/// the truth, and one of those endpoints has since stopped being an API at all —
/// it now serves a Cloudflare challenge page, which decoded as "no data" and was
/// indistinguishable from a range nobody knows. This version asks a primary and
/// two backups together, votes each field separately, records who said what, and
/// sidelines a source that starts failing.
actor BINLookupService {
    static let shared = BINLookupService()

    private var cache: [String: BINDetails] = [:]
    private var cacheLoaded = false
    private var failureTimestamps: [String: ContinuousClock.Instant] = [:]

    /// One task per BIN, shared by every caller waiting on the same range.
    ///
    /// Forty rows of the same issuer used to fire forty identical requests, which
    /// is the fastest way to be rate-limited by a free API.
    private var inFlight: [String: Task<BINDetails, Never>] = [:]

    /// When the last request went out, for pacing.
    private var lastRequestAt: ContinuousClock.Instant?

    /// Consecutive failures per provider name.
    private var providerFailures: [String: Int] = [:]

    /// When a sidelined provider may be tried again.
    private var sidelinedUntil: [String: ContinuousClock.Instant] = [:]

    /// The optional key for the primary, read from the Keychain once.
    private var apiKey: String?
    private var apiKeyLoaded = false

    private var cacheDirty = false
    /// Bumped on every dirtying mutation so a successful write only clears
    /// dirty when nothing newer arrived mid-flight.
    private var cacheWriteGeneration = 0
    private var pendingSave: Task<Void, Never>?

    /// Smallest gap between outgoing requests.
    ///
    /// A freshly imported list of five thousand cards would otherwise issue
    /// thousands of requests in a few seconds and get the device blocked for an
    /// hour. Paced like this the same list trickles through in the background while
    /// the app stays completely usable.
    private static let minimumRequestGap: Duration = .milliseconds(150)

    /// How long a failed lookup is remembered before it will be retried.
    private static let failureRetryDelay: Duration = .seconds(300)

    /// Consecutive failures before a provider is set aside.
    private static let sidelineThreshold = 3

    /// How long a failing provider is left alone.
    private static let sidelineDuration: Duration = .seconds(600)

    /// How many providers are asked in the first round.
    ///
    /// Three, because two is the minimum for a majority and a third breaks the tie
    /// when the first two contradict each other.
    private static let quorum = 3

    /// Ranges kept on disk. A five-thousand-card list holds well under this many
    /// distinct ranges, so a big import is never half-cached.
    private static let diskCacheLimit = 6000

    private static let cacheFileName = "bin_cache_v3.json"

    /// The key an earlier build wrote its cache under, adopted once on first run so
    /// nothing already looked up has to be looked up again.
    private static let legacyDefaultsKey = "bin_details_cache_v2"

    // MARK: - Reading

    /// Whatever is already known about a BIN, without going near the network.
    ///
    /// List rows read through this. Rows used to each start their own lookup, and
    /// every answer that landed mutated a card and rebuilt the list — which is what
    /// made an open card page slam shut mid-edit.
    func cached(bin: String) -> BINDetails? {
        loadCacheIfNeeded()
        return cache[Self.key(for: bin)]
    }

    /// How many ranges are held in the cache. Shown in settings.
    func cachedRangeCount() -> Int {
        loadCacheIfNeeded()
        return cache.count
    }

    /// Looks a BIN up: cache first, then a vote between the providers.
    ///
    /// - Parameters:
    ///   - bin: Card number or prefix; only the leading digits are used.
    ///   - forceRefresh: Ignores the cache, any remembered failure and any
    ///     sidelined provider, for the Refresh button on the card page.
    func lookup(bin: String, forceRefresh: Bool = false) async -> BINDetails {
        loadCacheIfNeeded()
        let key = Self.key(for: bin)
        guard key.count >= 6 else { return .empty(bin: key) }

        if !forceRefresh, let cached = cache[key], cached.isLoaded {
            return cached
        }

        if let existing = inFlight[key] {
            return await existing.value
        }

        if forceRefresh {
            failureTimestamps[key] = nil
            // A deliberate refresh should ask everyone again, including whoever was
            // set aside — otherwise the button cannot recover from a bad spell.
            sidelinedUntil.removeAll()
            providerFailures.removeAll()
        } else if let failedAt = failureTimestamps[key],
                  ContinuousClock.now - failedAt < Self.failureRetryDelay {
            return cache[key] ?? .empty(bin: key)
        }

        let task = Task<BINDetails, Never> { [weak self] in
            guard let self else { return .empty(bin: key) }
            return await self.fetchAndDecide(key: key)
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    /// Warms the cache for a freshly imported list, in the background.
    ///
    /// Distinct ranges only, already-known ones skipped, and paced by the same gap
    /// as everything else so a five-thousand-card import cannot get the app blocked.
    /// Cancellable: leaving the import behind stops the trickle.
    func warm(bins: [String]) async {
        loadCacheIfNeeded()
        var seen: Set<String> = []
        for bin in bins {
            if Task.isCancelled { return }
            let key = Self.key(for: bin)
            guard key.count >= 6, seen.insert(key).inserted else { continue }
            if let known = cache[key], known.isLoaded { continue }
            _ = await lookup(bin: key)
        }
        flushCacheNow()
    }

    /// Re-reads the stored key after settings changed it.
    func apiKeyChanged() {
        apiKey = BINAPIKeyStore.load()
        apiKeyLoaded = true
        // A new key means the primary's quota is no longer exhausted.
        providerFailures.removeAll()
        sidelinedUntil.removeAll()
    }

    /// Forgets every cached range, for the Clear button in settings.
    func clearCache() {
        cache.removeAll()
        failureTimestamps.removeAll()
        cacheDirty = true
        flushCacheNow()
    }

    // MARK: - Deciding

    private func fetchAndDecide(key: String) async -> BINDetails {
        loadKeyIfNeeded()
        var answers: [BINProviderAnswer] = []
        var asked: Set<String> = []

        // Round one: the primary and its two backups together. Asking them at once
        // means a majority exists for every field, and a throttled or unreachable
        // primary costs nothing extra rather than delaying the whole lookup.
        let opening = availableProviders(limit: Self.quorum, excluding: asked)
        answers += await ask(opening, key: key)
        for provider in opening { asked.insert(provider.name) }

        var decided = BINVote.decide(bin: key, answers: answers)

        // Round two, one at a time: only when nobody could be outvoted or the
        // answer is still thin. Usually skipped entirely.
        while needsAnotherOpinion(decided) {
            guard let next = availableProviders(limit: 1, excluding: asked).first else { break }
            asked.insert(next.name)
            answers += await ask([next], key: key)
            decided = BINVote.decide(bin: key, answers: answers)
        }

        guard decided.isLoaded, decided.hasAnyDetail else {
            failureTimestamps[key] = ContinuousClock.now
            return cache[key] ?? .empty(bin: key)
        }

        cache[key] = decided
        failureTimestamps[key] = nil
        scheduleSave()
        return decided
    }

    /// True when it is worth spending another request on this range.
    ///
    /// A single respondent cannot be checked against anything, and a missing bank
    /// or currency is the difference between a useful card page and a bare one.
    private func needsAnotherOpinion(_ details: BINDetails) -> Bool {
        details.respondents < 2 || details.issuer.isEmpty || details.currency.isEmpty
    }

    /// Fires a round of providers together and folds in the breaker bookkeeping.
    private func ask(_ providers: [BINProvider], key: String) async -> [BINProviderAnswer] {
        guard !providers.isEmpty else { return [] }
        let currentKey = apiKey

        var tasks: [(BINProvider, Int, Task<BINDetails?, Never>)] = []
        for provider in providers {
            // Paced on the way out, but left to overlap in flight, so a round of
            // three costs one request's worth of waiting rather than three.
            await pace()
            let rank = Self.rank(of: provider.name)
            tasks.append((provider, rank, Task { await provider.fetch(key, currentKey) }))
        }

        var answers: [BINProviderAnswer] = []
        for (provider, rank, task) in tasks {
            if let details = await task.value {
                recordSuccess(provider.name)
                answers.append(BINProviderAnswer(source: provider.name, rank: rank, details: details))
            } else {
                recordFailure(provider.name)
            }
        }
        return answers
    }

    /// The most trusted providers that are not currently set aside.
    private func availableProviders(limit: Int, excluding asked: Set<String>) -> [BINProvider] {
        let now = ContinuousClock.now
        var picked: [BINProvider] = []
        for provider in BINProvider.all where !asked.contains(provider.name) {
            if let until = sidelinedUntil[provider.name], now < until { continue }
            picked.append(provider)
            if picked.count == limit { break }
        }
        // Everything sidelined usually means the network went away rather than that
        // every provider broke, so the primary is still worth one attempt — that is
        // what lets lookups recover the moment the connection returns.
        if picked.isEmpty, asked.isEmpty, let primary = BINProvider.all.first {
            return [primary]
        }
        return picked
    }

    private func recordSuccess(_ name: String) {
        providerFailures[name] = 0
        sidelinedUntil[name] = nil
    }

    /// Sidelines a provider after a run of failures.
    ///
    /// Without this, a provider that has started refusing every request is still
    /// asked once per card — thousands of pointless requests during an import, each
    /// one adding its timeout to the wait.
    private func recordFailure(_ name: String) {
        let failures = (providerFailures[name] ?? 0) + 1
        providerFailures[name] = failures
        if failures >= Self.sidelineThreshold {
            sidelinedUntil[name] = ContinuousClock.now.advanced(by: Self.sidelineDuration)
        }
    }

    private static func rank(of name: String) -> Int {
        BINProvider.all.firstIndex { $0.name == name } ?? BINProvider.all.count
    }

    /// Holds each outgoing request at least `minimumRequestGap` after the last.
    private func pace() async {
        if let last = lastRequestAt {
            let elapsed = ContinuousClock.now - last
            if elapsed < Self.minimumRequestGap {
                try? await Task.sleep(for: Self.minimumRequestGap - elapsed)
            }
        }
        lastRequestAt = ContinuousClock.now
    }

    private func loadKeyIfNeeded() {
        guard !apiKeyLoaded else { return }
        apiKeyLoaded = true
        apiKey = BINAPIKeyStore.load()
    }

    private static func key(for bin: String) -> String {
        String(bin.filter(\.isNumber).prefix(8))
    }

    // MARK: - Disk cache

    /// Loaded on first use rather than in `init`, so a six-thousand-entry decode
    /// happens on the actor's own executor and never on the main thread.
    private func loadCacheIfNeeded() {
        guard !cacheLoaded else { return }
        cacheLoaded = true

        if let url = Self.cacheURL(),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: BINDetails].self, from: data) {
            cache = decoded
            return
        }

        // Nothing already looked up should have to be looked up again, so a cache
        // written by the previous build is adopted once and then retired.
        if let data = UserDefaults.standard.data(forKey: Self.legacyDefaultsKey),
           let decoded = try? JSONDecoder().decode([String: BINDetails].self, from: data) {
            cache = decoded
            UserDefaults.standard.removeObject(forKey: Self.legacyDefaultsKey)
            cacheDirty = true
            flushCacheNow()
        }
    }

    /// Coalesces writes, so an import that resolves hundreds of ranges writes the
    /// file a handful of times instead of once per range.
    private func scheduleSave() {
        cacheDirty = true
        cacheWriteGeneration &+= 1
        guard pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            await self?.flushCacheNow()
        }
    }

    private func flushCacheNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard cacheDirty else { return }
        // Leave dirty set until the write reports success. Concurrent cache
        // mutations keep scheduling via `scheduleSave`; a failed write must
        // not leave the actor believing disk is current.

        var toStore = cache.filter(\.value.isLoaded)
        if toStore.count > Self.diskCacheLimit {
            // Nothing distinguishes one entry's usefulness from another's, so an
            // arbitrary but stable trim keeps the file bounded.
            let keep = Set(toStore.keys.sorted().prefix(Self.diskCacheLimit))
            toStore = toStore.filter { keep.contains($0.key) }
        }

        guard let url = Self.cacheURL() else {
            AppLog.failure(AppLog.persistence, "BIN cache write skipped: no file URL")
            return
        }
        let snapshot = toStore
        let generation = cacheWriteGeneration
        // Encoding thousands of entries is real work; it has no business holding up
        // the next lookup, so it happens away from the actor entirely.
        Task { [weak self] in
            let wrote: Bool = await Task.detached(priority: .utility) {
                do {
                    let data = try JSONEncoder().encode(snapshot)
                    try data.write(to: url, options: .atomic)
                    return true
                } catch {
                    AppLog.failure(AppLog.persistence, "BIN cache write failed", error: error)
                    return false
                }
            }.value
            await self?.finishCacheWrite(succeeded: wrote, generation: generation)
        }
    }

    private func finishCacheWrite(succeeded: Bool, generation: Int) {
        if succeeded {
            if generation == cacheWriteGeneration {
                cacheDirty = false
            }
            return
        }
        cacheDirty = true
        scheduleSave()
    }

    private static func cacheURL() -> URL? {
        guard let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        if !FileManager.default.fileExists(atPath: support.path) {
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        }
        return support.appendingPathComponent(cacheFileName)
    }
}
