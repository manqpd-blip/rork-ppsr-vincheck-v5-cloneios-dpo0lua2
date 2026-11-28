import Foundation
import Security

/// Keychain storage for the secrets the Connection sheet collects.
///
/// The SOCKS5 password and the Mullvad account number never belong in a plist:
/// a settings file travels with backups and device migrations; the Keychain
/// does not. Everything else about the route (mode, hosts, ports, resolver
/// URLs) is not a secret and lives in UserDefaults via `NetworkController`.
nonisolated enum NetworkSecretStore {
    private static let service = "com.ppsr.network"

    // MARK: - SOCKS5 password

    static var socksPassword: String? { load(account: "socks-password") }

    @discardableResult
    static func saveSocksPassword(_ value: String) -> Bool {
        save(value, account: "socks-password")
    }

    // MARK: - Mullvad account number

    static var mullvadAccountNumber: String? { load(account: "mullvad-account") }

    @discardableResult
    static func saveMullvadAccountNumber(_ value: String) -> Bool {
        save(value, account: "mullvad-account")
    }

    // MARK: - Keychain plumbing

    private static func load(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func save(_ value: String, account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return clear(account: account) }
        guard let data = trimmed.data(using: .utf8) else { return false }

        let query = baseQuery(account: account)
        let attributes: [String: Any] = [kSecValueData as String: data]

        // Update first: a plain add on an existing item fails with a duplicate.
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }

        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(insert as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    private static func clear(account: String) -> Bool {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
