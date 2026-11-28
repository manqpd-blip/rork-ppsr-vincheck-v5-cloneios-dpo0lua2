import Foundation

/// The import rules both import paths apply to every card that arrives.
///
/// JCB and Discover are user settings, both on by default. Expiry is not a
/// setting: a paid search on a card whose expiry has passed has a known answer,
/// so an expired card is always left out.
///
/// A value type handed to the readers rather than read back from the view
/// model, because the readers run off the main thread and must not reach back
/// into observable state while they do.
nonisolated struct ImportExclusions: Sendable, Equatable {
    var excludeJCB: Bool = true
    var excludeDiscover: Bool = true

    static let `default` = ImportExclusions()

    /// The warning a card carries when a rule excludes it, or `nil` when it is
    /// allowed in. Expiry is checked first so one card never needs two reasons.
    func warning(forNumber number: String, month: String, year: String, referenceDate: Date) -> CardLineWarning? {
        if Self.expiryWarning(month: month, year: year, referenceDate: referenceDate) != nil {
            return .alreadyExpired
        }
        switch CardBrand.detect(number) {
        case .jcb where excludeJCB: return .excludedJCB
        case .discover where excludeDiscover: return .excludedDiscover
        default: return nil
        }
    }

    /// Whether this brand is excluded by the brand rules alone.
    func excludesBrand(_ brand: CardBrand) -> Bool {
        switch brand {
        case .jcb: excludeJCB
        case .discover: excludeDiscover
        default: false
        }
    }

    /// Whether a card with this expiry has already passed its final day.
    ///
    /// The rule itself lives in `CardExpiry`, which the card model and the screen
    /// reader also use. It used to be written out again here, and the copy
    /// carried the same `2000 + Int(year)` bug as the original.
    static func expiryWarning(month: String, year: String, referenceDate: Date) -> CardLineWarning? {
        CardExpiry.hasPassed(month: month, year: year, on: referenceDate) ? .alreadyExpired : nil
    }
}
