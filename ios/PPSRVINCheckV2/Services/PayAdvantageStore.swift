import Foundation
import Security

/// Storage for the card tokenisation setup.
///
/// The login details live in the Keychain — never in a settings file, never in a
/// backup of the app's documents, never on screen beyond the field being edited,
/// and never in a log. The service address and customer code are not secrets and
/// live in the preferences beside every other setting.
///
/// The alias, username and password start prefilled with the owner's sandbox
/// credentials so the mode works out of the box, and the Keychain takes over the
/// moment any of them is edited.
nonisolated enum PayAdvantageStore {
    /// Sandbox only. A live account is pointed at by editing the address in
    /// Settings — nothing in the app hard-switches to production on its own.
    static let defaultBaseURL = "https://api.test.payadvantage.com.au/v3"

    /// The sandbox's own first customer, "Test Customer1".
    ///
    /// This used to ship as `customer_1`, which cannot be a Pay Advantage
    /// customer code — they are exactly six capitals or digits. Every request
    /// carrying it would have been refused before reaching a bank, and a
    /// refused request used to be filed as the *card* being declined, so one
    /// bad default could mark an entire library dead.
    ///
    /// It was then emptied, which was safe but meant a fresh install could not
    /// run anything until somebody went and found a code by hand. This one was
    /// read off the live customer list, so it works out of the box against the
    /// sandbox and is still overridden by anything typed in Settings.
    static let defaultCustomerCode = PayAdvantageTestCards.customerCode

    /// The value that used to ship, and must never be sent again.
    static let retiredCustomerCode = "customer_1"

    /// The shape every customer code has: exactly six capitals or digits.
    static let customerCodeLength = 6

    /// True when this could be a real customer code.
    static func isValidCustomerCode(_ raw: String) -> Bool {
        customerCodeComplaint(raw) == nil
    }

    /// What is wrong with a customer code, in words, or `nil` when it is fine.
    static func customerCodeComplaint(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "No customer code is set. Add the six-character code from your Pay Advantage "
                + "customer in Settings before running any cards."
        }
        guard trimmed.count == customerCodeLength else {
            return "The customer code “\(trimmed)” is \(trimmed.count) characters. Pay Advantage "
                + "customer codes are exactly \(customerCodeLength), like \(customerCodeExample)."
        }
        let allowed = trimmed.allSatisfy { character in
            character.isASCII && (character.isNumber || (character.isLetter && character.isUppercase))
        }
        guard allowed else {
            return "The customer code “\(trimmed)” has characters that cannot appear in one. Pay "
                + "Advantage customer codes are six capitals or digits, like \(customerCodeExample)."
        }
        return nil
    }

    /// The code shown when explaining what a good one looks like.
    ///
    /// A real one rather than an invented example, so anybody who copies what
    /// they are shown ends up with something that actually resolves.
    static let customerCodeExample = PayAdvantageTestCards.customerCode

    /// Sandbox prefills — DEBUG only. Release builds fail closed without Keychain.
    #if DEBUG
    static let prefilledAlias = "Testing0"
    static let prefilledUsername = "test_74054842097843918b8cf6e31256051e"
    static let prefilledPassword = "e24696d5cc5d48f182017d17114f803f"
    #else
    static let prefilledAlias = ""
    static let prefilledUsername = ""
    static let prefilledPassword = ""
    #endif

    /// The address as a person reads it: just the host, no scheme, no version.
    ///
    /// Shown wherever something is about to move money, so which server is being
    /// hit is never a thing anybody has to go and look up.
    static func hostLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URL(string: trimmed)?.host, !host.isEmpty else {
            return trimmed.isEmpty ? "the payment service" : trimmed
        }
        return host
    }

    /// True when the address is Pay Advantage's sandbox rather than a live one.
    static func isSandbox(_ raw: String) -> Bool {
        hostLabel(raw).lowercased().contains("api.test.")
    }

    /// Refuse money ops when the host is live but credentials were never saved
    /// for that host (still on empty/DEBUG sandbox prefills).
    static func liveHostWithSandboxLoginComplaint(baseURL: String) -> String? {
        guard !isSandbox(baseURL) else { return nil }
        let alias = load(account: "alias")
        let user = load(account: "username")
        let pass = load(account: "password")
        // No Keychain values at all on a live host — do not silently use DEBUG prefills.
        if (alias == nil || alias?.isEmpty == true)
            && (user == nil || user?.isEmpty == true)
            && (pass == nil || pass?.isEmpty == true) {
            return "This is a live payment host. Save login credentials for it in Settings before moving money."
        }
        return nil
    }

    private static let service = "com.ppsr.payadvantage"
    private static let baseURLKey = "payadvantage.baseurl.v1"
    private static let customerCodeKey = "payadvantage.customer.v1"

    // MARK: - Keychain login

    static var alias: String { load(account: "alias") ?? debugPrefill(prefilledAlias) }

    static var username: String { load(account: "username") ?? debugPrefill(prefilledUsername) }

    static var password: String { load(account: "password") ?? debugPrefill(prefilledPassword) }

    private static func debugPrefill(_ value: String) -> String {
        #if DEBUG
        value
        #else
        ""
        #endif
    }

    static var credentials: PayAdvantageCredentials {
        PayAdvantageCredentials(alias: alias, username: username, password: password)
    }

    @discardableResult
    static func saveAlias(_ value: String) -> Bool { save(value, account: "alias") }

    @discardableResult
    static func saveUsername(_ value: String) -> Bool { save(value, account: "username") }

    @discardableResult
    static func savePassword(_ value: String) -> Bool { save(value, account: "password") }

    // MARK: - Configuration

    static var baseURL: String {
        get {
            let stored = UserDefaults.standard.string(forKey: baseURLKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stored.isEmpty ? defaultBaseURL : stored
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: baseURLKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: baseURLKey)
            }
        }
    }

    static var customerCode: String {
        get {
            let stored = UserDefaults.standard.string(forKey: customerCodeKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // The bad default was persisted for anybody who opened Settings
            // before this was fixed. Refusing to hand it back turns a silent
            // library-wide decline into a clear "set your customer code".
            guard !stored.isEmpty, stored != retiredCustomerCode else { return defaultCustomerCode }
            return stored
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: customerCodeKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: customerCodeKey)
            }
        }
    }

    // MARK: - Keychain plumbing (same pattern as NetworkSecretStore)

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
        insert[kSecAttrAccessible as String] = KeychainAccessibility.standard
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
