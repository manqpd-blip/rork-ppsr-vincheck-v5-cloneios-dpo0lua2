import Foundation

/// The one place the App Group identifier is written down.
///
/// The app, the widget extension, the share extension, the Live Activity pills and
/// the Control Centre controls are all separate processes with no shared memory, so
/// every channel between them runs through this container. It used to be typed out
/// separately in half a dozen files, and that is exactly how the last break
/// happened: one copy drifted from the entitlements and the app quietly lost access
/// to its own data — no crash, no error, just widgets that read as empty.
///
/// Must stay identical to the `com.apple.security.application-groups` entry in
/// `PPSRVINCheckV2.entitlements`, `PPSRRunWidget.entitlements`, and
/// `PPSRImportShare.entitlements` (three targets). `AppGroupTests` asserts the
/// container is genuinely reachable so a mismatch fails loudly.
///
/// The name still carries the project's former title. That is deliberate: the
/// identifier is registered with Apple and renaming it would strand every stored
/// preference behind a container the app no longer has permission to open.
nonisolated enum AppGroup {
    static let identifier = "group.app.rork.ppsr-carcheck-automation-clone"

    /// Defaults shared by every target, or `nil` when the entitlement is missing.
    static var defaults: UserDefaults? {
        UserDefaults(suiteName: identifier)
    }

    /// The shared container on disk, used for files too large for defaults.
    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }
}
