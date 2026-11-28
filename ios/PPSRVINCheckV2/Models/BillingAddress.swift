import Foundation

/// Optional reference details carried by a card.
///
/// Every field is optional and editable in the app; a spreadsheet import merely
/// pre-fills them. None of it is ever submitted to the vehicle check, which
/// continues to use the card number, expiry and security code together with the
/// email from the rotation list. The type deliberately exposes no way to map
/// itself onto a web form, so that boundary stays structural rather than a
/// convention someone has to remember.
nonisolated struct BillingAddress: Sendable, Equatable {
    var cardholderName: String = ""
    var addressLine1: String = ""
    var city: String = ""
    /// Derived from the postcode, never copied from the source column.
    var state: String = ""
    var postcode: String = ""
    var country: String = ""
    var phone: String = ""
    /// Recorded for reference. The check always uses the rotation list instead.
    var email: String = ""
    var bank: String = ""
    /// Condensed batch label, for example `07_25_US_TR_CA(wan)`.
    var baseLabel: String = ""
    /// The untouched original of `baseLabel`, kept so nothing is truly lost.
    var baseOriginal: String = ""
    /// What the card cost, stored as text so an exact figure is never rounded.
    var payPrice: String = ""
    /// Free-text scratch space for anything the fixed fields do not cover.
    var notes: String = ""

    /// True when the card carries nothing at all worth storing.
    ///
    /// Notes count here: a card with only a note still has something to persist.
    var isEmpty: Bool {
        !hasDetailFields && notes.isEmpty
    }

    /// True when any of the structured fields is filled, ignoring notes.
    ///
    /// Drives whether the Details section shows values or its empty invitation,
    /// which is a separate question from whether there is anything to save.
    var hasDetailFields: Bool {
        !(cardholderName.isEmpty && addressLine1.isEmpty && city.isEmpty && state.isEmpty
            && postcode.isEmpty && country.isEmpty && phone.isEmpty && email.isEmpty
            && bank.isEmpty && baseLabel.isEmpty && payPrice.isEmpty)
    }

    /// Pay price rendered for display, or an empty string when unset.
    var formattedPayPrice: String {
        PriceText.display(payPrice)
    }

    /// A short label for this card in a list, preferring a name over a batch.
    var listSubtitle: String {
        if !cardholderName.isEmpty { return cardholderName }
        if !baseLabel.isEmpty { return baseLabel }
        return bank
    }

    /// Every field trimmed, with the pay price normalised.
    ///
    /// Applied on save rather than on every keystroke, so a trailing space typed
    /// mid-word does not fight the keyboard.
    func tidied() -> BillingAddress {
        var copy = self
        copy.cardholderName = Self.trim(cardholderName)
        copy.addressLine1 = Self.trim(addressLine1)
        copy.city = Self.trim(city)
        copy.state = Self.trim(state)
        copy.postcode = Self.trim(postcode)
        copy.country = Self.trim(country)
        copy.phone = Self.trim(phone)
        copy.email = Self.trim(email)
        copy.bank = Self.trim(bank)
        copy.baseLabel = Self.trim(baseLabel)
        copy.payPrice = PriceText.sanitize(payPrice)
        copy.notes = Self.trim(notes)
        return copy
    }

    private static func trim(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Address lines joined for display, skipping anything missing.
    var singleLine: String {
        [addressLine1, city, state, postcode, country]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// City, state and postcode on one line, in postal order.
    var localityLine: String {
        let head = [city, state].filter { !$0.isEmpty }.joined(separator: " ")
        return [head, postcode].filter { !$0.isEmpty }.joined(separator: "  ")
    }
}

/// How a card's number and fields fared on the way in.
///
/// Persisted so a repaired number stays visibly repaired long after the import
/// screen has gone, rather than silently blending in with clean data.
nonisolated struct CardImportInfo: Sendable, Equatable {
    /// True when Excel's zeroed check digit was recomputed.
    var repairedCheckDigit: Bool = false
    /// The damaged number, kept for comparison when `repairedCheckDigit` is set.
    var originalNumber: String = ""
    /// True when the number fails its checksum, so the card is likely a dud.
    var failsChecksum: Bool = false
    /// Advisory notes shown on the card's detail screen.
    var warnings: [String] = []
    /// Source file the card came from.
    var sourceName: String = ""

    var hasAnything: Bool {
        repairedCheckDigit || failsChecksum || !warnings.isEmpty
    }
}
