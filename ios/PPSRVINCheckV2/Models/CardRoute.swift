import Foundation

/// The address of one card's page.
///
/// A type of its own rather than the card's bare `String` id, and that is the
/// entire point of it. All three card lists bind `List(selection:)` to a
/// `Set<String>` of card ids, and when a `NavigationLink`'s value is the same
/// type as the enclosing list's selection, the link doubles as that row's
/// selection tag — the press is consumed as a selection change instead of a
/// push, and the row simply sits there looking broken.
///
/// A dedicated route type cannot collide with a list selection, with a search
/// suggestion, or with any other string value something in the app hands to a
/// link. It also means the destination is registered for a type only this app
/// creates, so an unrelated string route can never resolve to a card page.
nonisolated struct CardRoute: Hashable, Sendable, Identifiable {
    let cardId: String

    var id: String { cardId }

    init(_ cardId: String) {
        self.cardId = cardId
    }
}
