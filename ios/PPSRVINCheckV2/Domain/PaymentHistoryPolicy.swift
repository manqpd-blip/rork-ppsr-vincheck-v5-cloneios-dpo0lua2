import Foundation

/// Keeps payment history durable when the headline badge is cleared.
nonisolated enum PaymentHistoryPolicy {
    /// Sync badge → history. Clearing the badge must NOT wipe history — a card
    /// that paid twice stays twice proven even if the row no longer shows a badge.
    static func syncedHistory(
        badge: CardPaymentBadge?,
        existing: [CardPaymentBadge]
    ) -> [CardPaymentBadge] {
        guard let badge else { return existing }
        if existing.first == badge { return existing }
        var next = existing
        next.insert(badge, at: 0)
        return next
    }
}
