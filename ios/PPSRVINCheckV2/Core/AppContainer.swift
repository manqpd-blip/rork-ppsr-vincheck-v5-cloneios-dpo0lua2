import Foundation
import Observation

/// Explicit dependency root. Views and coordinators read services from here
/// instead of fanning out to dozens of `.shared` singletons.
@MainActor
@Observable
final class AppContainer {
    static let shared = AppContainer()

    let persistence: PersistenceService
    let network: NetworkController
    let notifications: NotificationService
    let emailRotation: EmailRotationService
    let diagnostics: ConnectionDiagnosticService
    let backgroundActivity: BackgroundActivityService
    let runActivity: RunActivityController
    let standbyActivity: StandbyActivityController
    let copiedCardActivity: CopiedCardActivityController
    let cardLedger: CardLedger
    let moneyLedger: MoneyLedger

    private(set) var automation: AutomationViewModel

    init(
        persistence: PersistenceService = .shared,
        network: NetworkController = .shared,
        notifications: NotificationService = .shared,
        emailRotation: EmailRotationService = .shared,
        diagnostics: ConnectionDiagnosticService = .shared,
        backgroundActivity: BackgroundActivityService = .shared,
        runActivity: RunActivityController = .shared,
        standbyActivity: StandbyActivityController = .shared,
        copiedCardActivity: CopiedCardActivityController = .shared,
        cardLedger: CardLedger = .shared,
        moneyLedger: MoneyLedger = .shared,
        automation: AutomationViewModel? = nil
    ) {
        self.persistence = persistence
        self.network = network
        self.notifications = notifications
        self.emailRotation = emailRotation
        self.diagnostics = diagnostics
        self.backgroundActivity = backgroundActivity
        self.runActivity = runActivity
        self.standbyActivity = standbyActivity
        self.copiedCardActivity = copiedCardActivity
        self.cardLedger = cardLedger
        self.moneyLedger = moneyLedger
        self.automation = automation ?? AutomationViewModel(
            persistence: persistence,
            network: network,
            notifications: notifications,
            emailRotation: emailRotation,
            diagnostics: diagnostics,
            backgroundActivity: backgroundActivity,
            runActivity: runActivity,
            standbyActivity: standbyActivity,
            copiedCardActivity: copiedCardActivity
        )
    }

    /// Builds a fresh automation graph wired to this container's services.
    func makeAutomation() -> AutomationViewModel {
        AutomationViewModel(
            persistence: persistence,
            network: network,
            notifications: notifications,
            emailRotation: emailRotation,
            diagnostics: diagnostics,
            backgroundActivity: backgroundActivity,
            runActivity: runActivity,
            standbyActivity: standbyActivity,
            copiedCardActivity: copiedCardActivity
        )
    }

    /// Test / lock seam: replace the automation coordinator without rebuilding the graph.
    ///
    /// Pass `nil` (or call with no argument) to install a fresh empty instance —
    /// used when locking so ContentView's next unlock does not reuse card state
    /// left in memory behind the cover.
    func replaceAutomation(_ value: AutomationViewModel? = nil) {
        automation = value ?? makeAutomation()
    }
}
