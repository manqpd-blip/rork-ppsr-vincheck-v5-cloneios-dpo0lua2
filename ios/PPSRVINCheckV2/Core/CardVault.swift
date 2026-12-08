import CryptoKit
import Foundation
import OSLog
import Security

/// Encrypts card-library payloads at rest with a Keychain-held SymmetricKey.
///
/// Plaintext JSON on disk (and iCloud KVS leftovers) is refused on write. Reads
/// accept legacy plaintext once, then re-seal on the next save.
nonisolated enum CardVault {
    private static let service = "com.ppsr.card-vault"
    private static let account = "library-key-v1"
    private static let sealedMagic = Data("PPSRSEAL1".utf8)

    /// Seals UTF-8 JSON (or any blob) for storage.
    static func seal(_ plaintext: Data) throws(AppError) -> Data {
        let key = try loadOrCreateKey()
        do {
            let box = try AES.GCM.seal(plaintext, using: key)
            guard let combined = box.combined else {
                throw AppError.security("Unable to seal card library.")
            }
            return sealedMagic + combined
        } catch let error as AppError {
            throw error
        } catch {
            AppLog.failure(AppLog.security, "CardVault.seal failed", error: error)
            throw AppError.security("Unable to seal card library.")
        }
    }

    /// Opens a sealed blob, or returns legacy plaintext unchanged.
    static func open(_ stored: Data) throws(AppError) -> Data {
        guard stored.starts(with: sealedMagic) else {
            return stored
        }
        let key = try loadOrCreateKey()
        let combined = stored.dropFirst(sealedMagic.count)
        do {
            let box = try AES.GCM.SealedBox(combined: Data(combined))
            return try AES.GCM.open(box, using: key)
        } catch {
            AppLog.failure(AppLog.security, "CardVault.open failed", error: error)
            throw AppError.security("Unable to open sealed card library.")
        }
    }

    static var isSealedPayload: (Data) -> Bool = { $0.starts(with: sealedMagic) }

    // MARK: - Keychain key

    private static func loadOrCreateKey() throws(AppError) -> SymmetricKey {
        if let existing = loadKeyData() {
            return SymmetricKey(data: existing)
        }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        guard saveKeyData(data) else {
            throw AppError.security("Unable to store card vault key.")
        }
        return key
    }

    private static func loadKeyData() -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              data.count == 32 else {
            return nil
        }
        return data
    }

    private static func saveKeyData(_ data: Data) -> Bool {
        let query = baseQuery()
        let attributes: [String: Any] = [kSecValueData as String: data]
        let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if update == errSecSuccess { return true }
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = KeychainAccessibility.standard
        return SecItemAdd(insert as CFDictionary, nil) == errSecSuccess
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
