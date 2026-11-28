import Foundation

/// The six fields a check fills, with the one unambiguous way to find each.
///
/// Strategy lists are app-defined (never user input), so they are safe to pass
/// into page commands. Values are never in these lists.
nonisolated enum FormField: String, CaseIterable, Sendable {
    case vin, email, cardNumber, expMonth, expYear, cvv

    var displayName: String {
        switch self {
        case .vin: "VIN"
        case .email: "Email"
        case .cardNumber: "Card Number"
        case .expMonth: "Exp Month"
        case .expYear: "Exp Year"
        case .cvv: "CVV"
        }
    }

    /// How a value read back from this field is compared with what was typed.
    var fieldKind: FieldKind {
        switch self {
        case .vin: .vin
        case .email: .email
        case .cardNumber, .cvv: .digits
        case .expMonth, .expYear: .expiry
        }
    }

    /// Ordered, unambiguous strategies. The broad fallbacks — first text field,
    /// any numeric input, last submit button, first form on the page — are gone:
    /// a wrong field costs a paid search.
    var strategies: [[String: String]] {
        switch self {
        case .vin:
            return [
                ["type": "id", "value": "vin"],
                ["type": "id", "value": "vehicleId"],
                ["type": "id", "value": "VIN"],
                ["type": "name", "value": "vin"],
                ["type": "name", "value": "vehicleId"],
                ["type": "name", "value": "VIN"],
                ["type": "placeholder", "value": "Enter VIN"],
                ["type": "placeholder", "value": "Enter Vehicle"],
                ["type": "placeholder", "value": "VIN"],
                ["type": "label", "value": "Enter VIN"],
                ["type": "label", "value": "VIN"],
                ["type": "label", "value": "Vehicle"],
                ["type": "ariaLabel", "value": "VIN"],
                ["type": "ariaLabel", "value": "Vehicle"],
                ["type": "css", "value": "input[data-field='vin']"],
                // Boat hull identifiers (BoatFacts carries the hull number in
                // its address; a box on the page would carry one of these).
                ["type": "id", "value": "hin"],
                ["type": "id", "value": "HIN"],
                ["type": "id", "value": "hullId"],
                ["type": "id", "value": "hullIdentification"],
                ["type": "name", "value": "hin"],
                ["type": "name", "value": "HIN"],
                ["type": "name", "value": "hullId"],
                ["type": "placeholder", "value": "HIN"],
                ["type": "placeholder", "value": "Enter HIN"],
                ["type": "label", "value": "HIN"],
                ["type": "label", "value": "Hull Identification"],
                ["type": "label", "value": "Hull"],
                ["type": "ariaLabel", "value": "HIN"],
                ["type": "css", "value": "input[data-field='hin']"],
            ]
        case .email:
            return [
                // Verified on the live BoatFacts payment page (October 2026).
                ["type": "id", "value": "Email"],
                ["type": "id", "value": "email"],
                ["type": "id", "value": "emailAddress"],
                ["type": "id", "value": "Email"],
                ["type": "name", "value": "email"],
                ["type": "name", "value": "emailAddress"],
                ["type": "placeholder", "value": "Enter your email"],
                ["type": "placeholder", "value": "email address"],
                ["type": "placeholder", "value": "Email"],
                ["type": "label", "value": "email"],
                ["type": "label", "value": "Enter your email"],
                ["type": "ariaLabel", "value": "email"],
                ["type": "css", "value": "input[type='email']"],
                ["type": "css", "value": "input[autocomplete='email']"],
                ["type": "css", "value": "input[data-field='email']"],
            ]
        case .cardNumber:
            return [
                // Verified on the live BoatFacts payment page (October 2026).
                ["type": "id", "value": "CardNum"],
                ["type": "id", "value": "cardNumber"],
                ["type": "id", "value": "card-number"],
                ["type": "id", "value": "ccNumber"],
                ["type": "id", "value": "CardNumber"],
                ["type": "name", "value": "cardNumber"],
                ["type": "name", "value": "card-number"],
                ["type": "name", "value": "ccNumber"],
                ["type": "placeholder", "value": "Enter card number"],
                ["type": "placeholder", "value": "card number"],
                ["type": "placeholder", "value": "Card Number"],
                ["type": "label", "value": "card number"],
                ["type": "label", "value": "Enter card number"],
                ["type": "ariaLabel", "value": "card number"],
                ["type": "css", "value": "input[autocomplete='cc-number']"],
                ["type": "css", "value": "input[data-field='cardNumber']"],
            ]
        case .expMonth:
            return [
                // Verified on the live BoatFacts payment page (October 2026):
                // a select whose option values are "01"–"12".
                ["type": "id", "value": "ExpiryMonth"],
                ["type": "id", "value": "expMonth"],
                ["type": "id", "value": "exp-month"],
                ["type": "id", "value": "expiryMonth"],
                ["type": "id", "value": "ExpMonth"],
                ["type": "name", "value": "expMonth"],
                ["type": "name", "value": "exp-month"],
                ["type": "name", "value": "expiryMonth"],
                ["type": "placeholder", "value": "MM"],
                ["type": "label", "value": "MM"],
                ["type": "label", "value": "month"],
                ["type": "label", "value": "Expiry Month"],
                ["type": "ariaLabel", "value": "MM"],
                ["type": "ariaLabel", "value": "month"],
                ["type": "ariaLabel", "value": "expiry month"],
                ["type": "css", "value": "input[autocomplete='cc-exp-month']"],
                ["type": "css", "value": "select[autocomplete='cc-exp-month']"],
                ["type": "css", "value": "input[data-field='expMonth']"],
            ]
        case .expYear:
            return [
                // Verified on the live BoatFacts payment page (October 2026):
                // a select whose option values are whole years, "2026"–"2041";
                // the fill's full-year fallback matches a two-digit value into
                // them.
                ["type": "id", "value": "ExpiryYear"],
                ["type": "id", "value": "expYear"],
                ["type": "id", "value": "exp-year"],
                ["type": "id", "value": "expiryYear"],
                ["type": "id", "value": "ExpYear"],
                ["type": "name", "value": "expYear"],
                ["type": "name", "value": "exp-year"],
                ["type": "name", "value": "expiryYear"],
                ["type": "placeholder", "value": "YY"],
                ["type": "label", "value": "YY"],
                ["type": "label", "value": "year"],
                ["type": "label", "value": "Expiry Year"],
                ["type": "ariaLabel", "value": "YY"],
                ["type": "ariaLabel", "value": "year"],
                ["type": "ariaLabel", "value": "expiry year"],
                ["type": "css", "value": "input[autocomplete='cc-exp-year']"],
                ["type": "css", "value": "select[autocomplete='cc-exp-year']"],
                ["type": "css", "value": "input[data-field='expYear']"],
            ]
        case .cvv:
            return [
                // Verified on the live BoatFacts payment page (October 2026).
                ["type": "id", "value": "CCV"],
                ["type": "id", "value": "cvv"],
                ["type": "id", "value": "cvc"],
                ["type": "id", "value": "securityCode"],
                ["type": "id", "value": "CVV"],
                ["type": "id", "value": "CVC"],
                ["type": "name", "value": "cvv"],
                ["type": "name", "value": "cvc"],
                ["type": "name", "value": "securityCode"],
                ["type": "placeholder", "value": "Enter card CVV"],
                ["type": "placeholder", "value": "CVV"],
                ["type": "placeholder", "value": "CVC"],
                ["type": "placeholder", "value": "Security"],
                ["type": "label", "value": "CVV"],
                ["type": "label", "value": "CVC"],
                ["type": "label", "value": "Enter card CVV"],
                ["type": "label", "value": "security code"],
                ["type": "ariaLabel", "value": "CVV"],
                ["type": "ariaLabel", "value": "CVC"],
                ["type": "ariaLabel", "value": "security"],
                ["type": "css", "value": "input[autocomplete='cc-csc']"],
                ["type": "css", "value": "input[data-field='cvv']"],
            ]
        }
    }
}

/// How one page load turned out, for the engine to route on.
nonisolated enum LoadOutcome: Sendable {
    case loaded(classification: PageClassification)
    case failed
}

/// One field's verified state, for the pre-submit check.
nonisolated enum FieldCheck: Sendable {
    case verified
    case missing
    case disabled
    case mismatch
}

/// One field's fill attempt.
nonisolated enum FillResult: Sendable, Equatable {
    /// The page's accepted value normalises to what was intended.
    case verified
    /// The field could not be found, visible and enabled.
    case notFound
    /// The page accepted something that does not represent the intended value,
    /// even after a correction attempt.
    case rejected
    /// The page could not be asked at all.
    case failed(String)
}

/// The result of the one armed submit press.
nonisolated enum SubmitPressResult: Sendable, Equatable {
    /// The press command ran and reported which verified element it pressed.
    case pressed(method: String)
    /// The press command's answer was lost because a navigation started —
    /// the request may have been sent.
    case possiblySent
    /// No verified submit element is on the page. Nothing was pressed.
    case notFound
    /// The press could not be attempted.
    case failed(String)
}
