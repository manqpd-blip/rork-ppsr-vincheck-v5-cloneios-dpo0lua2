import Foundation

/// Settings snapshot ownership extracted from the god-object ViewModel.
/// `wayModeEnabled` is intentionally absent — it was a zombie always forced false.
@MainActor
@Observable
final class SettingsStore {
    var debugMode: Bool
    var freshSessionPerReport: Bool
    var tokeniseModeEnabled: Bool
    var boatFactsModeEnabled: Bool
    var autoRemoveDuplicates: Bool

    init(
        debugMode: Bool = false,
        freshSessionPerReport: Bool = PersistenceService.resolveFreshSessionDefault(),
        tokeniseModeEnabled: Bool = false,
        boatFactsModeEnabled: Bool = false,
        autoRemoveDuplicates: Bool = false
    ) {
        self.debugMode = debugMode
        self.freshSessionPerReport = freshSessionPerReport
        self.tokeniseModeEnabled = tokeniseModeEnabled
        self.boatFactsModeEnabled = boatFactsModeEnabled
        self.autoRemoveDuplicates = autoRemoveDuplicates
    }
}
