import Foundation

/// Owns PayWay / tokenisation money flows still inside `AutomationViewModel`.
///
/// Extracted shell for the migration: result-sheet presentation for batch,
/// tokenisation, and Way summaries; live PayWay page watch minimisation; and
/// hand-off prompts when a person must complete a payment step. The ViewModel
/// still owns the runners and summary values until callers move across.
@MainActor
@Observable
final class MoneyCoordinator {
    var showBatchResult: Bool = false
    var showTokenisationResult: Bool = false
    var showWayResult: Bool = false
    var wayLiveWatchMinimised: Bool = false

    func dismissResults() {
        showBatchResult = false
        showTokenisationResult = false
        showWayResult = false
    }
}
