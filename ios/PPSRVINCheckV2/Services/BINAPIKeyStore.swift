import Foundation
import Security

/// Keychain storage for the optional BIN lookup key.
///
/// The primary provider works without an account, but its keyless quota runs out
/// after a dozen or so requests and then answers with a throttle notice — fine for
/// browsing, not for a freshly imported list of thousands. A key removes that
/// ceiling. It goes in the Keychain rather than the settings file so it is never
/// written to a plist, never included in a backup of the app's documents, and
/// never leaves the device.
nonisolated enum BINAPIKeyStore {
    private static let service = "com.ppsr.bin-lookup"
    private static let account = "handyapi"

    /// The stored key, or `nil` when the app is running on the free sources.
    static func load() -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Saves a key, or clears the stored one when handed something empty.
    @discardableResult
    static func save(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return clear() }
        guard let data = trimmed.data(using: .utf8) else { return false }

        let query = baseQuery()
        let attributes: [String: Any] = [kSecValueData as String: data]

        // Update first: a plain add on an existing item fails with a duplicate.
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }

        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(insert as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func clear() -> Bool {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    static var hasKey: Bool { load() != nil }

    /// The stored key as the settings row shows it: in full, or empty when unset.
    ///
    /// It is the user's own key, typed by them into this app, and a row that
    /// shows three characters and six dots cannot be checked against the place
    /// they copied it from — which is the only reason anyone looks at it.
    static func display() -> String {
        load() ?? ""
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
