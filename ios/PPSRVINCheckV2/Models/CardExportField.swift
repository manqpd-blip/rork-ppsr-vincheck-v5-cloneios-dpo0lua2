import Foundation

/// Which part of a card a field belongs to, for grouping the tick-boxes.
nonisolated enum CardExportGroup: String, CaseIterable, Identifiable, Sendable {
    case essentials
    case card
    case bank
    case origin
    case billing
    case testing
    case record

    var id: String { rawValue }

    var title: String {
        switch self {
        case .essentials: "Always included"
        case .card: "The card"
        case .bank: "Bank"
        case .origin: "Where it is from"
        case .billing: "Billing details"
        case .testing: "Testing"
        case .record: "Import record"
        }
    }

    var icon: String {
        switch self {
        case .essentials: "lock.fill"
        case .card: "creditcard"
        case .bank: "building.columns"
        case .origin: "globe"
        case .billing: "person.text.rectangle"
        case .testing: "chart.bar"
        case .record: "tray.and.arrow.down"
        }
    }
}

/// One detail a custom export can carry.
///
/// Gathered from both places a card's information comes from — the detail page and
/// the spreadsheet import layout — with the overlaps resolved once here rather than
/// offered twice and left for the user to work out. The bank a user typed and the
/// bank the lookup found are one field; the cardholder's phone and the bank's phone
/// are two, because they are two different numbers.
nonisolated enum CardExportField: String, CaseIterable, Identifiable, Sendable, Codable {
    // Always included.
    case number
    case expiry
    case cvv

    // The card.
    case cardType
    case bin
    case funding
    case tier
    case scheme
    case numberLength
    case dateAdded
    case status

    // Bank.
    case bank
    case bankCity
    case bankPhone
    case bankWebsite

    // Where it is from.
    case country
    case countryCode
    case currency
    case continent

    // Billing details.
    case cardholderName
    case addressLine1
    case city
    case state
    case postcode
    case cardholderPhone
    case email
    case baseLabel
    case payPrice
    case notes

    // Testing.
    case attempts
    case passes
    case failures
    case requeues
    case successRate
    case lastTested
    case lastPass

    // Import record.
    case sourceFile
    case warnings

    var id: String { rawValue }

    /// The three fields every export carries, in the order they are written.
    static let essentials: [CardExportField] = [.number, .expiry, .cvv]

    /// Everything that is a tick-box, in catalogue order.
    static var optionalFields: [CardExportField] {
        allCases.filter { !$0.isAlwaysIncluded }
    }

    var isAlwaysIncluded: Bool {
        switch self {
        case .number, .expiry, .cvv: true
        default: false
        }
    }

    var title: String {
        switch self {
        case .number: "Card number"
        case .expiry: "Expiry"
        case .cvv: "CVV"
        case .cardType: "Card type"
        case .bin: "BIN"
        case .funding: "Credit or debit"
        case .tier: "Tier"
        case .scheme: "Scheme"
        case .numberLength: "Number length"
        case .dateAdded: "Date added"
        case .status: "Status"
        case .bank: "Bank"
        case .bankCity: "Bank city"
        case .bankPhone: "Bank phone"
        case .bankWebsite: "Bank website"
        case .country: "Country"
        case .countryCode: "Country code"
        case .currency: "Currency"
        case .continent: "Continent"
        case .cardholderName: "Name"
        case .addressLine1: "Address"
        case .city: "City"
        case .state: "State"
        case .postcode: "Postcode"
        case .cardholderPhone: "Cardholder phone"
        case .email: "Email"
        case .baseLabel: "Batch label"
        case .payPrice: "Pay price"
        case .notes: "Notes"
        case .attempts: "Attempts"
        case .passes: "Passes"
        case .failures: "Failures"
        case .requeues: "Requeues"
        case .successRate: "Success rate"
        case .lastTested: "Last tested"
        case .lastPass: "Last successful pass"
        case .sourceFile: "Source file"
        case .warnings: "Warnings"
        }
    }

    /// The spreadsheet header for this field.
    var columnName: String {
        switch self {
        case .number: "number"
        case .expiry: "expiry"
        case .cvv: "cvv"
        case .cardType: "card_type"
        case .bin: "bin"
        case .funding: "funding"
        case .tier: "tier"
        case .scheme: "scheme"
        case .numberLength: "number_length"
        case .dateAdded: "date_added"
        case .status: "status"
        case .bank: "bank"
        case .bankCity: "bank_city"
        case .bankPhone: "bank_phone"
        case .bankWebsite: "bank_website"
        case .country: "country"
        case .countryCode: "country_code"
        case .currency: "currency"
        case .continent: "continent"
        case .cardholderName: "name"
        case .addressLine1: "address"
        case .city: "city"
        case .state: "state"
        case .postcode: "postcode"
        case .cardholderPhone: "cardholder_phone"
        case .email: "email"
        case .baseLabel: "base_label"
        case .payPrice: "pay_price"
        case .notes: "notes"
        case .attempts: "attempts"
        case .passes: "passes"
        case .failures: "failures"
        case .requeues: "requeues"
        case .successRate: "success_rate"
        case .lastTested: "last_tested"
        case .lastPass: "last_pass"
        case .sourceFile: "source_file"
        case .warnings: "warnings"
        }
    }

    var group: CardExportGroup {
        switch self {
        case .number, .expiry, .cvv:
            .essentials
        case .cardType, .bin, .funding, .tier, .scheme, .numberLength, .dateAdded, .status:
            .card
        case .bank, .bankCity, .bankPhone, .bankWebsite:
            .bank
        case .country, .countryCode, .currency, .continent:
            .origin
        case .cardholderName, .addressLine1, .city, .state, .postcode,
             .cardholderPhone, .email, .baseLabel, .payPrice, .notes:
            .billing
        case .attempts, .passes, .failures, .requeues, .successRate, .lastTested, .lastPass:
            .testing
        case .sourceFile, .warnings:
            .record
        }
    }

    /// A one-line note for the fields whose meaning could be mistaken.
    var footnote: String {
        switch self {
        case .cardType: "Visa, Mastercard, Amex"
        case .bank: "Yours if entered, otherwise the looked-up issuer"
        case .country: "Yours if entered, otherwise the issuing country"
        case .cardholderPhone: "The cardholder's number, not the bank's"
        case .bankPhone: "The bank's number, not the cardholder's"
        case .funding: "Credit, debit or prepaid"
        case .tier: "Classic, gold, platinum, world, business"
        case .numberLength: "How many digits this range expects"
        default: ""
        }
    }

    /// The value for one card, or an empty string when the card has nothing.
    ///
    /// Empty rather than skipped on purpose: a missing value has to hold its place
    /// or every column after it shifts left and the whole file misreads.
    func value(from source: CardExportSource) -> String {
        // Written as statements rather than one switch expression on purpose: a
        // thirty-eight case expression full of optional chains has to be
        // type-checked as a single unit, and that alone costs seconds per build.
        switch self {
        case .number:
            return source.number
        case .expiry:
            return source.expiry
        case .cvv:
            return source.cvv
        case .cardType:
            return source.brand
        case .bin:
            return source.bin
        case .funding:
            guard let details = source.details else { return "" }
            return details.type.capitalized
        case .tier:
            guard let details = source.details else { return "" }
            return details.category.capitalized
        case .scheme:
            guard let details = source.details else { return "" }
            return details.scheme.capitalized
        case .numberLength:
            guard let details = source.details else { return "" }
            return Self.number(details.numberLength)
        case .dateAdded:
            return source.addedAt.formatted(DateFormatting.exportDate)
        case .status:
            return source.status
        case .bank:
            return source.bank
        case .bankCity:
            guard let details = source.details else { return "" }
            return details.issuerCity
        case .bankPhone:
            guard let details = source.details else { return "" }
            return details.issuerPhone
        case .bankWebsite:
            guard let details = source.details else { return "" }
            return details.issuerURL
        case .country:
            return source.country
        case .countryCode:
            guard let details = source.details else { return "" }
            return details.countryCode
        case .currency:
            guard let details = source.details else { return "" }
            return details.currency
        case .continent:
            guard let details = source.details else { return "" }
            return details.continentName
        case .cardholderName:
            guard let billing = source.billing else { return "" }
            return billing.cardholderName
        case .addressLine1:
            guard let billing = source.billing else { return "" }
            return billing.addressLine1
        case .city:
            guard let billing = source.billing else { return "" }
            return billing.city
        case .state:
            guard let billing = source.billing else { return "" }
            return billing.state
        case .postcode:
            guard let billing = source.billing else { return "" }
            return billing.postcode
        case .cardholderPhone:
            guard let billing = source.billing else { return "" }
            return billing.phone
        case .email:
            guard let billing = source.billing else { return "" }
            return billing.email
        case .baseLabel:
            guard let billing = source.billing else { return "" }
            return billing.baseLabel
        case .payPrice:
            guard let billing = source.billing else { return "" }
            return billing.formattedPayPrice
        case .notes:
            guard let billing = source.billing else { return "" }
            return billing.notes
        case .attempts:
            return String(source.attempts)
        case .passes:
            return String(source.passes)
        case .failures:
            return String(source.failures)
        case .requeues:
            return String(source.requeues)
        case .successRate:
            return source.formattedSuccessRate
        case .lastTested:
            return Self.stamp(source.lastTestedAt)
        case .lastPass:
            return Self.stamp(source.lastPassAt)
        case .sourceFile:
            guard let info = source.importInfo else { return "" }
            return info.sourceName
        case .warnings:
            guard let info = source.importInfo else { return "" }
            return info.warnings.joined(separator: "; ")
        }
    }

    private static func number(_ value: Int) -> String {
        value > 0 ? "\(value)" : ""
    }

    private static func stamp(_ date: Date?) -> String {
        guard let date else { return "" }
        return date.formatted(DateFormatting.exportDateTime)
    }
}

/// A card's exportable facts, lifted out of the observable model.
///
/// Snapshotting first is what lets a five-thousand-card export be built away from
/// the main thread: the copy here is cheap, and every string after it is formatted
/// off-screen instead of on the tap that started it.
nonisolated struct CardExportSource: Sendable {
    var number: String = ""
    var expiry: String = ""
    var cvv: String = ""
    var brand: String = ""
    var bin: String = ""
    var status: String = ""
    var addedAt: Date = Date()
    var details: BINDetails?
    var billing: BillingAddress?
    var importInfo: CardImportInfo?
    var attempts: Int = 0
    var passes: Int = 0
    var failures: Int = 0
    var requeues: Int = 0
    var conclusive: Int = 0
    var lastTestedAt: Date?
    var lastPassAt: Date?

    /// The bank, preferring what the user typed over what the lookup found.
    var bank: String {
        let typed = billing?.bank ?? ""
        if !typed.isEmpty { return typed }
        return details?.issuer ?? ""
    }

    /// The country, preferring the user's entry over the issuing country.
    var country: String {
        let typed = billing?.country ?? ""
        if !typed.isEmpty { return typed }
        return details?.country ?? ""
    }

    /// Rounded to whole percent, and blank when nothing conclusive has happened —
    /// an untested card reading "0%" looks like a card that failed.
    var formattedSuccessRate: String {
        guard conclusive > 0 else { return "" }
        let rate = Double(passes) / Double(conclusive) * 100
        return "\(Int(rate.rounded()))%"
    }
}

extension CardExportSource {
    /// Lifts one card's facts out of the observable model.
    ///
    /// Main-actor bound because `TestCard` is UI state; everything downstream of
    /// this is a plain value and can be formatted anywhere.
    @MainActor
    init(card: TestCard) {
        self.init()
        number = card.number
        expiry = card.formattedExpiry
        cvv = card.cvv
        brand = card.brand.rawValue
        bin = card.binPrefix
        status = card.status.rawValue
        addedAt = card.addedAt
        details = card.binData
        billing = card.billing
        importInfo = card.importInfo
        attempts = card.totalTests
        passes = card.successCount
        failures = card.failureCount
        requeues = card.requeueCount
        conclusive = card.conclusiveCount
        lastTestedAt = card.lastTestedAt
        lastPassAt = card.testResults.first(where: \.success)?.timestamp
    }
}
