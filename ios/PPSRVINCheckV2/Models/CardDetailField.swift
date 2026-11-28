import SwiftUI
import UIKit

/// One editable field on a card's detail page.
///
/// Driving the form from a single list keeps the read-only and editing layouts in
/// step: a field added here appears in both without anyone having to remember to
/// update two places.
nonisolated enum CardDetailField: String, CaseIterable, Identifiable, Hashable, Sendable {
    case cardholderName
    case addressLine1
    case city
    case state
    case postcode
    case country
    case phone
    case email
    case bank
    case baseLabel
    case payPrice

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cardholderName: "Name"
        case .addressLine1: "Address"
        case .city: "City"
        case .state: "State"
        case .postcode: "Postcode"
        case .country: "Country"
        case .phone: "Phone"
        case .email: "Email"
        case .bank: "Bank"
        case .baseLabel: "Base"
        case .payPrice: "Pay price"
        }
    }

    var placeholder: String {
        switch self {
        case .cardholderName: "Full name"
        case .addressLine1: "Street address"
        case .city: "City or suburb"
        case .state: "Fills in from postcode"
        case .postcode: "Postcode or ZIP"
        case .country: "Country"
        case .phone: "Phone number"
        case .email: "Email address"
        case .bank: "Issuing bank"
        case .baseLabel: "Batch label"
        case .payPrice: "0.00"
        }
    }

    /// Where the value lives, so one binding helper can serve every field.
    var keyPath: WritableKeyPath<BillingAddress, String> {
        switch self {
        case .cardholderName: \.cardholderName
        case .addressLine1: \.addressLine1
        case .city: \.city
        case .state: \.state
        case .postcode: \.postcode
        case .country: \.country
        case .phone: \.phone
        case .email: \.email
        case .bank: \.bank
        case .baseLabel: \.baseLabel
        case .payPrice: \.payPrice
        }
    }

    var keyboardType: UIKeyboardType {
        switch self {
        // Postcodes are numeric in the exports this app handles, but a letter is
        // legal elsewhere, so the keyboard suggests digits without forbidding text.
        case .postcode: .numbersAndPunctuation
        case .phone: .phonePad
        case .payPrice: .decimalPad
        case .email: .emailAddress
        default: .default
        }
    }

    var textContentType: UITextContentType? {
        switch self {
        case .cardholderName: .name
        case .addressLine1: .fullStreetAddress
        case .city: .addressCity
        case .state: .addressState
        case .postcode: .postalCode
        case .country: .countryName
        case .phone: .telephoneNumber
        case .email: .emailAddress
        default: nil
        }
    }

    var autocapitalization: TextInputAutocapitalization {
        switch self {
        case .email: .never
        case .cardholderName, .addressLine1, .city, .country, .bank: .words
        case .state: .characters
        default: .sentences
        }
    }

    /// True when the value should never be autocorrected into something else.
    var disablesAutocorrection: Bool {
        switch self {
        case .email, .postcode, .phone, .baseLabel, .payPrice, .state: true
        default: false
        }
    }

    /// Values that read better as monospaced, where digits should line up.
    var isMonospaced: Bool {
        switch self {
        case .postcode, .phone, .baseLabel, .payPrice: true
        default: false
        }
    }

    var icon: String {
        switch self {
        case .cardholderName: "person"
        case .addressLine1: "house"
        case .city: "building.2"
        case .state: "map"
        case .postcode: "number"
        case .country: "globe"
        case .phone: "phone"
        case .email: "envelope"
        case .bank: "banknote"
        case .baseLabel: "tag"
        case .payPrice: "dollarsign.circle"
        }
    }
}
