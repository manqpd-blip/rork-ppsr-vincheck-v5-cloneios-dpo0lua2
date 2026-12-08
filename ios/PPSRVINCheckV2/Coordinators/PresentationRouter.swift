import Foundation

/// Exclusive modal presentation — SwiftUI only reliably shows one sheet at a
/// time, so competing booleans silently drop covers. One active destination
/// replaces the previous.
@MainActor
@Observable
final class PresentationRouter {
    enum Destination: Equatable {
        case oneTapList
        case queue
        case connection
        case batchResult
        case tokenisationResult
        case wayResult
        case boatFactsLiveWatch
        case wayLiveWatch
        case wayPersonHandoff
        case droppedImport
    }

    private(set) var active: Destination?

    func open(_ destination: Destination) {
        active = destination
    }

    func dismiss() {
        active = nil
    }

    /// Clears money/result sheets so a different cover can present cleanly.
    func dismissResults() {
        switch active {
        case .batchResult, .tokenisationResult, .wayResult,
             .boatFactsLiveWatch, .wayLiveWatch, .wayPersonHandoff:
            active = nil
        default:
            break
        }
    }
}
