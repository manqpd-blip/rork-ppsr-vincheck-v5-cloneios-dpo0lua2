import Foundation

/// Whether the real app is showing, or the register cover screen is.
///
/// Lives in the App Group rather than `UserDefaults.standard` on purpose. The
/// widget, the Control Centre controls and the Live Activity pills all run in a
/// separate process that cannot see the app's own storage — from over there,
/// `.standard` is a different store entirely and would always read as locked.
/// Putting the flag here is what lets those surfaces go quiet too, instead of the
/// cover screen guarding the front door while the widget carries on announcing the
/// working card count to anyone who glances at the phone.
///
/// The App Group bool is a UX flag only: it decides which root view SwiftUI shows.
/// Real unlock authority is LocalAuthentication (`BiometricUnlock`) — biometrics
/// when available, otherwise the device passcode. Nothing is encrypted by this
/// flag alone; locking still silences surfaces and replaces the in-memory
/// automation graph so a cover cannot leave card state sitting in RAM.
nonisolated enum AppLockState {
    /// Exposed so `@AppStorage` can bind to the very same key. A view that watched
    /// its own private copy would not redraw when an intent changed this.
    static let storageKey = "app_unlocked_v1"

    /// Held rather than rebuilt on each read.
    ///
    /// `@AppStorage` keeps hold of whichever store it was handed at init, and two
    /// views binding to "the same" key through two freshly allocated `UserDefaults`
    /// objects do not observe each other. Returning a new instance every access also
    /// gave the property wrapper a different store on every view rebuild, which is
    /// enough to make SwiftUI tear the view down and put it back — and a text field
    /// that is rebuilt loses first responder, so the keyboard drops the instant it
    /// tries to appear.
    static let store: UserDefaults? = UserDefaults(suiteName: NotchPreferencesStore.suiteName)

    /// Defaults to locked, which is what makes the very first launch show the
    /// cover screen without anything having to run first.
    static var isUnlocked: Bool {
        store?.bool(forKey: storageKey) ?? false
    }

    static var isLocked: Bool { !isUnlocked }

    static func set(unlocked: Bool) {
        store?.set(unlocked, forKey: storageKey)
    }

    #if DEBUG
    /// DEBUG-only phrase fallback for simulator / engineering unlock.
    ///
    /// Production unlock goes through `BiometricUnlock`; this never ships as
    /// authority outside DEBUG builds.
    private static let phrase = "sitch"

    /// True when what was typed is the DEBUG unlock word rather than a VIN.
    ///
    /// Trims and lowercases here so no caller has to remember to; the word works
    /// in any mix of upper and lower case.
    static func matches(_ input: String) -> Bool {
        input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == phrase
    }
    #endif
}
