import Foundation

/// Why a card left the library.
nonisolated enum CardRemovalReason: String, Sendable, Codable {
    /// A fail the app photographed and could trace to a real result page.
    case verifiedFail
    /// A fail you looked at and marked yourself.
    case manualFail
    /// Cleared out with the rest of the dead cards.
    case deadSweep
    /// Deleted by hand from the card list.
    case userDeleted
    /// Dropped on launch because its expiry had passed.
    case expired

    var label: String {
        switch self {
        case .verifiedFail: "Fail confirmed by photo"
        case .manualFail: "You marked it failed"
        case .deadSweep: "Cleared with dead cards"
        case .userDeleted: "You deleted it"
        case .expired: "Expired"
        }
    }
}

/// A card taken out of the library, kept so it can be put back.
///
/// Nothing leaves the app on its own any more. A dead card used to be deleted
/// outright the moment a photograph agreed with the verdict — and since the
/// verdict itself could be a footer's stray word, that was a good card gone
/// with no way back. Removal is now a move, not a delete.
@Observable
final class RemovedCard: Identifiable {
    let card: TestCard
    let removedAt: Date
    let reason: CardRemovalReason

    var id: String { card.id }

    /// The removal date as the list writes it.
    var formattedRemovedAt: String {
        removedAt.formatted(date: .abbreviated, time: .shortened)
    }

    init(card: TestCard, reason: CardRemovalReason, removedAt: Date = Date()) {
        self.card = card
        self.reason = reason
        self.removedAt = removedAt
    }
}
