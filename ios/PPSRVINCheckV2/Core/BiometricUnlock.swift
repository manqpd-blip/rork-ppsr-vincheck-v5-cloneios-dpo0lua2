import Foundation
import LocalAuthentication

/// Device-owner authentication used as the real unlock authority for the cover gate.
///
/// Prefers biometrics when enrolled; otherwise falls back to the device passcode via
/// `.deviceOwnerAuthentication`. The App Group unlock bool remains a UX flag only —
/// success here is what actually opens the app.
enum BiometricUnlock {
    /// True when the device can prompt for biometrics or passcode.
    static var canAuthenticate: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    /// Biometric type the system would offer, when available (for tests / diagnostics).
    static var biometryType: LABiometryType {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        return context.biometryType
    }

    /// Prompts for biometrics when available, otherwise the device passcode.
    ///
    /// - Returns: `true` only when the owner authenticated successfully.
    @discardableResult
    static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return false
        }
        do {
            return try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: reason
            )
        } catch {
            return false
        }
    }
}
