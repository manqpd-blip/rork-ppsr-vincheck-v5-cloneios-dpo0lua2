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
        self.automation = automation ?? AutomationViewModel()
    }

    /// Test / preview seam: replace the automation coordinator without rebuilding the graph.
    func replaceAutomation(_ value: AutomationViewModel) {
        automation = value
    }
}
