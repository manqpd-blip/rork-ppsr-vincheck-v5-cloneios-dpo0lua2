import Foundation
import Security

/// Single Keychain accessibility policy for every secret in the app.
nonisolated enum KeychainAccessibility {
    /// Secrets stay on this device and are available after first unlock.
    static let standard = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
}
