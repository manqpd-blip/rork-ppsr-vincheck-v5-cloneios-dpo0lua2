import Foundation

/// Tracks PPSR (and similar) failure rates keyed by exit IP.
///
/// When a wave finishes with a near-100% fail rate on a stable non-Australian
/// (or unknown) exit IP, the Dashboard / Connection surfaces suggest switching
/// to an Australian VPN. Separate from `PPSRBanStore`, which is BIN-range memory.
nonisolated enum ExitIPFailureStore {
    struct Snapshot: Sendable, Equatable {
        let ip: String
        let attempts: Int
        let failures: Int
        let countryCode: String
        let updatedAt: Date

        var failureRate: Double {
            guard attempts > 0 else { return 0 }
            return Double(failures) / Double(attempts)
        }

        /// True when enough samples exist and every attempt failed.
        var looksLikeIPBan: Bool {
            attempts >= 5 && failures == attempts
        }

        /// Australian exits failing every check are usually dead cards, not an IP ban.
        var isAustralia: Bool {
            countryCode.uppercased() == "AU"
        }
    }

    private static let defaultsKey = "exit_ip_failure_v1"
    private static let lock = NSLock()

    /// Records one finished wave against the exit reading that carried it.
    static func recordWave(
        ip: String,
        countryCode: String,
        attempts: Int,
        failures: Int,
        defaults: UserDefaults = .standard
    ) {
        let trimmedIP = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIP.isEmpty, attempts > 0 else { return }

        lock.lock()
        defer { lock.unlock() }

        var all = loadAll(defaults: defaults)
        var current = all[trimmedIP] ?? Snapshot(
            ip: trimmedIP,
            attempts: 0,
            failures: 0,
            countryCode: countryCode,
            updatedAt: .distantPast
        )
        current = Snapshot(
            ip: trimmedIP,
            attempts: current.attempts + attempts,
            failures: current.failures + failures,
            countryCode: countryCode.isEmpty ? current.countryCode : countryCode,
            updatedAt: Date()
        )
        all[trimmedIP] = current
        saveAll(all, defaults: defaults)
    }

    static func snapshot(for ip: String, defaults: UserDefaults = .standard) -> Snapshot? {
        let trimmed = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return loadAll(defaults: defaults)[trimmed]
    }

    /// Best current IP-ban suggestion, if any.
    ///
    /// Australian exits are excluded — a 100% fail rate there is almost always
    /// the cards, not the address, so nudging to "switch VPN" would be wrong.
    static func banSuggestion(defaults: UserDefaults = .standard) -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        return loadAll(defaults: defaults)
            .values
            .filter { $0.looksLikeIPBan && !$0.isAustralia }
            .sorted { $0.updatedAt > $1.updatedAt }
            .first
    }

    static func clear(defaults: UserDefaults = .standard) {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: defaultsKey)
    }

    private static func loadAll(defaults: UserDefaults) -> [String: Snapshot] {
        guard let data = defaults.data(forKey: defaultsKey),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
            return [:]
        }
        var out: [String: Snapshot] = [:]
        for (ip, dict) in raw {
            out[ip] = Snapshot(
                ip: ip,
                attempts: dict["attempts"] as? Int ?? 0,
                failures: dict["failures"] as? Int ?? 0,
                countryCode: dict["countryCode"] as? String ?? "",
                updatedAt: Date(timeIntervalSince1970: dict["updatedAt"] as? Double ?? 0)
            )
        }
        return out
    }

    private static func saveAll(_ all: [String: Snapshot], defaults: UserDefaults) {
        var raw: [String: [String: Any]] = [:]
        for (ip, snap) in all {
            raw[ip] = [
                "attempts": snap.attempts,
                "failures": snap.failures,
                "countryCode": snap.countryCode,
                "updatedAt": snap.updatedAt.timeIntervalSince1970,
            ]
        }
        if let data = try? JSONSerialization.data(withJSONObject: raw) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}
