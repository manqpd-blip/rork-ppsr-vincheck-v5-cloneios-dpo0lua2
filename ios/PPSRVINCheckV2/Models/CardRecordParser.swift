import Foundation

/// A labelled field this app knows how to read out of a pasted block.
nonisolated enum CardRecordKey: Sendable, Hashable {
    case number
    case expiry
    case expiryMonth
    case expiryYear
    case cvv
    case bin
    case bank
    case brand
    case country
    case address
    case city
    case state
    case postcode
    case name
    case phone
    case email
    case dateOfBirth
    case orderNumber
    case checkResult
    case price

    /// Fields that appear exactly once per card, so a repeat means a new card.
    ///
    /// Address deliberately is not here: a second `ADDRESS:` line is a second
    /// address line far more often than it is a second person, and splitting
    /// there would tear one card in half.
    var isRecordIdentity: Bool {
        switch self {
        case .number, .expiry, .cvv, .bin, .orderNumber: true
        default: false
        }
    }
}

/// Reads pastes written as labelled blocks rather than as one card per line.
///
/// This is the shape card data actually arrives in from a shop or a bot: a
/// stack of `LABEL: value` lines, one block per card, frequently with an emoji
/// on the front and blank labels left in. The line reader could never see it —
/// it reads a line at a time, and here the card is spread over seventeen of
/// them — so a paste like that came back as seventeen unreadable lines and the
/// user was left to retype the whole thing.
///
/// Two decisions worth stating, because both look arbitrary until they are not:
///
/// 1. **Records are split on a repeated identity field, not on blank lines.**
///    Blank lines are honoured when they are there, but plenty of these pastes
///    have none at all — one block runs straight into the next. What is always
///    true is that a card has exactly one number, one expiry and one code, so
///    the second `CCNUM:` is the second card by definition.
/// 2. **An unrecognised label is kept, not discarded.** It goes to the card's
///    notes. A label this app has never seen is still something the user chose
///    to paste, and silently dropping it is how data goes missing without
///    anybody noticing.
///
/// Every member is `nonisolated`: this is pure string work, run off the main
/// thread on a long paste, and holding any of it to the main actor would strand
/// the read behind the UI.
nonisolated enum CardRecordParser {
    /// How many recognised labels a paste needs before it is read as blocks.
    ///
    /// Three is deliberately low. A block with a number, an expiry and a code
    /// and nothing else is still a labelled block, and it is the minimum that
    /// could possibly be a card. The stronger half of the guard is below: there
    /// also has to be a real card number, so three stray words cannot trip it.
    private static let minimumRecognisedLabels = 3

    /// True when this paste is a set of labelled blocks rather than card lines.
    ///
    /// Kept cheap and decisive. It is checked before every read, so it must not
    /// cost a second parse, and it must never claim a normal `number|mm|yy|cvv`
    /// paste — those have no labels at all, so they cannot reach the threshold.
    static func looksLikeRecords(_ text: String) -> Bool {
        var recognised = 0
        var hasNumberLabel = false

        for raw in text.components(separatedBy: .newlines) {
            guard let field = field(in: raw), let key = field.key.asKnown else { continue }
            recognised += 1
            if key == .number, hasCardLengthDigits(in: field.value) {
                hasNumberLabel = true
            }
            if hasNumberLabel, recognised >= minimumRecognisedLabels { return true }
        }
        return false
    }

    /// Every block in a paste, read into cards and reasons.
    ///
    /// - Parameters:
    ///   - existingNumbers: Numbers already saved, so repeats can be flagged
    ///     rather than silently added again.
    ///   - failedNumbers: Numbers the permanent ledger has already seen fail, so
    ///     a card that was tested and did not work is not bought again. Empty
    ///     when the import screen's own switch says to let them through.
    ///   - referenceDate: What "expired" is measured against. Injected so the
    ///     tests do not drift as the calendar moves.
    ///   - exclusions: The Settings rules (JCB, Discover, expiry) each block is
    ///     checked against.
    static func read(
        _ text: String,
        existingNumbers: Set<String> = [],
        failedNumbers: Set<String> = [],
        referenceDate: Date = Date(),
        exclusions: ImportExclusions = .default
    ) -> [CardLineReading] {
        readWithExclusions(
            text,
            existingNumbers: existingNumbers,
            failedNumbers: failedNumbers,
            referenceDate: referenceDate,
            exclusions: exclusions
        ).readings
    }

    /// Reads labelled blocks into valid card readings while counting any non-card
    /// blocks (such as standalone `"Order:"` headers or incomplete stubs) as excluded
    /// rather than flagging them as badly formed cards.
    static func readWithExclusions(
        _ text: String,
        existingNumbers: Set<String> = [],
        failedNumbers: Set<String> = [],
        referenceDate: Date = Date(),
        exclusions: ImportExclusions = .default
    ) -> (readings: [CardLineReading], excludedNonCardCount: Int) {
        let blocks = split(text)
        var readings: [CardLineReading] = []
        var excludedNonCards = 0
        var seenInPaste = Set<String>()

        for (index, block) in blocks.enumerated() {
            let position = index + 1
            switch build(from: block, referenceDate: referenceDate) {
            case .card(let card):
                var warnings: [CardLineWarning] = []
                if card.didReorderExpiry { warnings.append(.expiryReordered(card.formattedExpiry)) }
                if let exclusion = exclusions.warning(
                    forNumber: card.number,
                    month: card.month,
                    year: card.year,
                    referenceDate: referenceDate
                ) {
                    warnings.append(exclusion)
                }
                if existingNumbers.contains(card.number) { warnings.append(.alreadySaved) }
                if failedNumbers.contains(card.number) { warnings.append(.previouslyFailed) }
                if !seenInPaste.insert(card.number).inserted { warnings.append(.repeatedInPaste) }
                readings.append(CardLineReading(
                    lineNumber: position,
                    text: block.raw,
                    card: card,
                    issue: nil,
                    warnings: warnings
                ))
            case .issue:
                excludedNonCards += 1
            }
        }
        return (readings, excludedNonCards)
    }

    /// Rebuilds a paste with whole blocks taken out.
    ///
    /// The line reader removes lines by number; here a "line" in the report is a
    /// seventeen-line block, so removing by line number would shred the paste
    /// rather than tidy it.
    static func removing(records numbers: Set<Int>, from text: String) -> String {
        let blocks = split(text)
        var kept: [String] = []
        for (index, block) in blocks.enumerated() where !numbers.contains(index + 1) {
            kept.append(block.raw)
        }
        return kept.joined(separator: "\n\n")
    }

    /// How many readable card blocks a paste holds.
    static func recordCount(_ text: String) -> Int {
        split(text).reduce(into: 0) { count, block in
            if case .card = build(from: block, referenceDate: Date()) {
                count += 1
            }
        }
    }

    // MARK: - Blocks

    /// One recognised field and what it said.
    nonisolated struct KnownField: Sendable, Equatable {
        let key: CardRecordKey
        let value: String
    }

    /// A label this app does not recognise, kept rather than dropped.
    nonisolated struct ExtraField: Sendable, Equatable {
        let label: String
        let value: String
    }

    /// One block of labelled lines, in the order they were written.
    nonisolated struct Block: Sendable, Equatable {
        var fields: [KnownField] = []
        var extras: [ExtraField] = []
        /// The block exactly as it was pasted.
        var raw: String = ""

        var isEmpty: Bool { fields.isEmpty && extras.isEmpty }

        /// The first value given for a field, ignoring blank ones.
        ///
        /// Blank-skipping matters: these blocks routinely carry `Dob:` with
        /// nothing after it, and a block that states a field twice \u{2014} once empty,
        /// once filled \u{2014} should be read as the filled one.
        func first(_ key: CardRecordKey) -> String {
            fields.first { $0.key == key && !$0.value.isEmpty }?.value ?? ""
        }

        /// True when the field was written at all, blank or not.
        func has(_ key: CardRecordKey) -> Bool {
            fields.contains { $0.key == key }
        }

        /// True once the block carries a candidate card number, so an `"Order:"`
        /// header before the card fields cannot split off as a cardless stub, while
        /// a block carrying a non-Luhn `CCNUM:` still separates cleanly from the next block.
        var hasCardCandidate: Bool {
            if CardRecordParser.hasCardLengthDigits(in: first(.number)) { return true }
            return CardRecordParser.fallbackNumber(in: self) != nil
        }
    }

    /// Cuts a paste into one block per card.
    static func split(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var current = Block()
        var currentLines: [String] = []
        /// Set by a blank line, honoured at the next label.
        var boundaryPending = false

        func closeCurrent() {
            guard !current.isEmpty else {
                currentLines = []
                return
            }
            current.raw = currentLines.joined(separator: "\n")
            blocks.append(current)
            current = Block()
            currentLines = []
        }

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else {
                // A blank line only separates blocks once the block it closes
                // holds a card number. Pastes are full of blank lines between an
                // `"Order:"` heading and the first card field.
                if current.hasCardCandidate { boundaryPending = true }
                continue
            }

            guard let parsed = field(in: line) else {
                // An unlabelled line inside a block is kept with it, so the raw
                // text a user copies back out matches what they pasted in.
                if !current.isEmpty { currentLines.append(line) }
                continue
            }

            let known = parsed.key.asKnown
            // A card has one number, one expiry and one code, so meeting one of
            // those a second time once a block already holds a card number means
            // meeting the next card. Repeated `"Order:"` headers before any card
            // number has appeared stay attached rather than splitting off a
            // cardless stub block.
            let repeatsIdentity = known.map {
                $0.isRecordIdentity && current.has($0) && current.hasCardCandidate
            } ?? false
            if boundaryPending || repeatsIdentity {
                closeCurrent()
                boundaryPending = false
            }

            if let known {
                current.fields.append(KnownField(key: known, value: parsed.value))
            } else {
                current.extras.append(ExtraField(label: parsed.label, value: parsed.value))
            }
            currentLines.append(line)
        }

        closeCurrent()
        return blocks
    }

    // MARK: - One block into a card

    private enum Outcome {
        case card(ParsedCardLine)
        case issue(CardLineIssue)
    }

    private static func build(from block: Block, referenceDate: Date) -> Outcome {
        guard let number = cardNumber(in: block.first(.number)) ?? fallbackNumber(in: block) else {
            if hasCardLengthDigits(in: block.first(.number)) {
                return .issue(.failsChecksum)
            }
            let longest = longestDigitRun(in: block)
            if longest == 0 { return .issue(.noCardNumber) }
            return .issue(.numberWrongLength(longest))
        }

        guard let expiry = expiry(in: block) else {
            let written = block.first(.expiry)
            if written.isEmpty, !block.has(.expiryMonth) { return .issue(.noExpiry) }
            return .issue(.monthOutOfRange(written.isEmpty ? block.first(.expiryMonth) : written))
        }

        let cvv = block.first(.cvv).filter(\.isNumber)
        guard cvv.count >= 3, cvv.count <= 4 else {
            return .issue(.cvvWrongLength(cvv.count))
        }

        return .card(ParsedCardLine(
            number: number,
            month: expiry.month,
            year: expiry.year,
            cvv: cvv,
            didReorderExpiry: expiry.didReorder,
            billing: billing(in: block, number: number)
        ))
    }

    /// The card number, if the labelled one is missing or unusable.
    ///
    /// A block whose `CCNUM` line is blank but which carries the number under a
    /// label this app does not know is still a readable card, so the whole block
    /// is swept for a run of digits that passes as one.
    fileprivate static func fallbackNumber(in block: Block) -> String? {
        for extra in block.extras {
            if let number = cardNumber(in: extra.value) { return number }
        }
        return nil
    }

    /// A Luhn-valid card number found in a value, ignoring the spaces people type it with.
    static func cardNumber(in value: String) -> String? {
        let digits = value.filter(\.isNumber)
        guard digits.count >= 13, digits.count <= 19, Luhn.isValid(digits) else { return nil }
        return digits
    }

    /// True when a labelled number field holds 13–19 digits (valid checksum or not),
    /// used only for block splitting and shape detection so a non-Luhn block is
    /// isolated and excluded cleanly without merging into a neighbouring valid block.
    fileprivate static func hasCardLengthDigits(in value: String) -> Bool {
        let digits = value.filter(\.isNumber)
        return digits.count >= 13 && digits.count <= 19
    }

    private static func expiry(in block: Block) -> ExpiryParser.Reading? {
        let combined = block.first(.expiry)
        if !combined.isEmpty, let reading = ExpiryParser.resolveCombined(combined) {
            return reading
        }
        let month = block.first(.expiryMonth)
        let year = block.first(.expiryYear)
        guard !month.isEmpty, !year.isEmpty else { return nil }
        return ExpiryParser.resolve(first: month, second: year)
    }

    private static func longestDigitRun(in block: Block) -> Int {
        var longest = 0
        var current = 0
        for character in block.raw {
            if character.isNumber {
                current += 1
                longest = max(longest, current)
            } else {
                current = 0
            }
        }
        return longest
    }

    /// The reference details carried alongside the card.
    ///
    /// The state is derived from the postcode rather than copied from the block,
    /// which is the same rule the spreadsheet importer follows: a postcode maps
    /// to exactly one state by definition, where a State column is frequently
    /// the city, an abbreviation from the wrong country, or empty. The written
    /// value is kept only when nothing can be derived.
    private static func billing(in block: Block, number: String) -> BillingAddress? {
        var billing = BillingAddress()
        billing.cardholderName = block.first(.name)
        billing.addressLine1 = block.first(.address)
        billing.city = block.first(.city)
        billing.postcode = block.first(.postcode)
        billing.country = block.first(.country)
        billing.phone = block.first(.phone)
        billing.email = block.first(.email)
        billing.bank = block.first(.bank)
        billing.payPrice = block.first(.price)

        let derived = PostcodeState.resolve(postcode: billing.postcode, country: billing.country)
        billing.state = derived.state.isEmpty ? block.first(.state) : derived.state

        billing.notes = notes(in: block, number: number)

        let tidied = billing.tidied()
        return tidied.isEmpty ? nil : tidied
    }

    /// Everything in the block that has nowhere structured to go.
    ///
    /// Order number, date of birth and whatever the source called its own check
    /// result all end up here, along with any label this app does not recognise.
    /// None of them has a field of its own and all of them were deliberately
    /// pasted, so the choice is notes or the bin.
    private static func notes(in block: Block, number: String) -> String {
        var lines: [String] = []

        let order = block.first(.orderNumber)
        if !order.isEmpty { lines.append("Order number: \(order)") }

        let dob = block.first(.dateOfBirth)
        if !dob.isEmpty { lines.append("Date of birth: \(dob)") }

        let result = block.first(.checkResult)
        if !result.isEmpty { lines.append("Source check result: \(result)") }

        // Only worth recording when it disagrees with the number itself, which
        // is a sign the block was assembled from two different cards.
        let bin = block.first(.bin).filter(\.isNumber)
        if !bin.isEmpty, !number.hasPrefix(bin) {
            lines.append("Stated BIN \(bin) does not match this number")
        }

        let brand = block.first(.brand)
        if !brand.isEmpty {
            let detected = CardBrand.detect(number).rawValue.lowercased()
            let stated = brand.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !stated.isEmpty, stated != detected {
                lines.append("Stated brand: \(brand)")
            }
        }

        for extra in block.extras where !extra.value.isEmpty {
            lines.append("\(extra.label): \(extra.value)")
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - Reading one labelled line

    /// A label and its value, whether or not the label is one this app knows.
    nonisolated struct Field: Sendable, Equatable {
        let label: String
        let key: FieldKey
        let value: String
    }

    /// Either a field this app understands or one it is only keeping.
    nonisolated enum FieldKey: Sendable, Equatable {
        case known(CardRecordKey)
        case unknown

        var asKnown: CardRecordKey? {
            if case .known(let key) = self { return key }
            return nil
        }

        var isRecordIdentity: Bool {
            asKnown?.isRecordIdentity ?? false
        }
    }

    /// Splits `LABEL: value` on the first colon, or returns nothing.
    ///
    /// The first colon only, which matters more than it looks: a bank line reads
    /// `BANK: ING BANK (AUSTRALIA), LTD.` and a time reads `12:45`. Splitting on
    /// every colon would turn both into nonsense.
    static func field(in line: String) -> Field? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let separator = trimmed.firstIndex(of: ":") else { return nil }

        let rawLabel = String(trimmed[trimmed.startIndex..<separator])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let value = String(trimmed[trimmed.index(after: separator)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let key = normalise(rawLabel)
        guard !key.isEmpty else { return nil }
        // A label has to read as a label. Without this, a card line written as
        // `4111111111111111:12:28:123` would be taken for a field whose name is
        // sixteen digits long.
        guard key.count <= 24, !key.allSatisfy(\.isNumber) else { return nil }

        // The emoji people put on the front of these blocks is not part of the
        // name, and neither is the punctuation. Strip both before matching.
        let cleaned = cleanLabel(rawLabel)

        guard let known = labels[key] else {
            // An unknown label is only worth keeping when it actually names
            // something. A whole sentence with a colon in it is prose.
            guard cleaned.count <= 32, !value.isEmpty else { return nil }
            return Field(label: cleaned, key: .unknown, value: value)
        }
        return Field(label: cleaned, key: .known(known), value: value)
    }

    /// Reduces a label to letters and digits so spacing and case stop mattering.
    private static func normalise(_ label: String) -> String {
        String(label.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// The label as a human would write it, with decoration taken off.
    private static func cleanLabel(_ label: String) -> String {
        let stripped = label.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "_" || $0 == "-" }
        return stripped
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: " ")
    }

    /// Every spelling of every label this app has actually seen in the wild.
    ///
    /// A flat table rather than prefix matching on purpose. `exp` has to mean
    /// the expiry while `expected` must not, and `code` has to mean the security
    /// code while `country` must not — prefixes get both of those wrong.
    private static let labels: [String: CardRecordKey] = [
        // The number
        "ccnum": .number, "ccnumber": .number, "cc": .number, "ccn": .number,
        "card": .number, "cardnum": .number, "cardnumber": .number, "cardno": .number,
        "creditcard": .number, "creditcardnumber": .number, "pan": .number,
        "number": .number, "num": .number, "cardnumbers": .number, "ccnumbers": .number,

        // Expiry, whole or in halves
        "exp": .expiry, "expdate": .expiry, "expiry": .expiry, "expirydate": .expiry,
        "expiration": .expiry, "expirationdate": .expiry, "expires": .expiry,
        "expiredate": .expiry, "expireson": .expiry, "validthru": .expiry,
        "validuntil": .expiry, "validthrough": .expiry, "mmyy": .expiry,
        "mmyyyy": .expiry, "expmmyy": .expiry, "expiremonthyear": .expiry,
        "expmonth": .expiryMonth, "month": .expiryMonth, "mm": .expiryMonth,
        "expyear": .expiryYear, "year": .expiryYear, "yy": .expiryYear, "yyyy": .expiryYear,

        // The security code
        "cvv": .cvv, "cvv2": .cvv, "cvc": .cvv, "cvc2": .cvv, "csc": .cvv,
        "cid": .cvv, "cvn": .cvv, "securitycode": .cvv, "seccode": .cvv, "code": .cvv,
        "cvvcvc": .cvv, "ccv": .cvv,

        // Everything else
        "bin": .bin,
        "bank": .bank, "issuer": .bank, "issuingbank": .bank, "issuerbank": .bank,
        "brand": .brand, "scheme": .brand, "network": .brand, "cardtype": .brand,
        "type": .brand,
        "country": .country, "countryname": .country, "nation": .country,
        "address": .address, "address1": .address, "addressline1": .address,
        "streetaddress": .address, "street": .address, "billingaddress": .address,
        "city": .city, "town": .city, "suburb": .city,
        "state": .state, "province": .state, "region": .state, "county": .state,
        "zipcode": .postcode, "zip": .postcode, "postcode": .postcode,
        "postalcode": .postcode, "postal": .postcode, "pincode": .postcode,
        "fullname": .name, "name": .name, "cardholder": .name, "holder": .name,
        "cardholdername": .name, "nameoncard": .name, "accountholder": .name,
        "phone": .phone, "phonenumber": .phone, "mobile": .phone, "tel": .phone,
        "telephone": .phone, "cell": .phone, "contact": .phone,
        "email": .email, "emailaddress": .email, "mail": .email, "emailid": .email,
        "dob": .dateOfBirth, "dateofbirth": .dateOfBirth, "birthdate": .dateOfBirth,
        "birthday": .dateOfBirth,
        "ordernumber": .orderNumber, "order": .orderNumber, "orderid": .orderNumber,
        "orderno": .orderNumber, "externalorderid": .orderNumber, "externalorder": .orderNumber,
        "reference": .orderNumber, "ref": .orderNumber,
        "checkresults": .checkResult, "checkresult": .checkResult, "result": .checkResult,
        "results": .checkResult, "status": .checkResult,
        "price": .price, "cost": .price, "paid": .price, "payprice": .price,
        "amount": .price,
    ]
}
