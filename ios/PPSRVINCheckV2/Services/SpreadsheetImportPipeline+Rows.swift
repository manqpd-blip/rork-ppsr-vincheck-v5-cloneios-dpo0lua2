import Foundation

/// Row-level normalisation: one spreadsheet row becomes one staged card.
///
/// `nonisolated` to match the pipeline's own declaration: a long import runs off
/// the main actor so the UI keeps reporting progress while it reads.
nonisolated extension SpreadsheetImportPipeline {
    /// The cards and the failures from one sheet, kept together.
    nonisolated struct RowReading: Sendable {
        var cards: [StagedCard] = []
        var unreadable: [UnreadableRow] = []
        /// True when the read was abandoned part way through.
        var wasCancelled: Bool = false
        /// Cards left out by the import rules (JCB, Discover, expired).
        var excludedCount: Int = 0
        /// Cards left out because they have failed a check before.
        var previouslyFailedCount: Int = 0
        /// Non-card rows (such as `"order:"` headers or non-card metadata) excluded
        /// cleanly without flagging them as badly formed cards.
        var excludedNonCardCount: Int = 0

        var parsedCardCount: Int {
            cards.count + excludedCount + previouslyFailedCount
        }
    }

    /// Builds a staged card for every readable row, naming every failure.
    ///
    /// Nothing is discarded for being suspect. A row missing a card number cannot
    /// become a card at all, and those come back with their own reason and their
    /// original text rather than being quietly dropped.
    static func readRows(
        dataRows: [[SpreadsheetCell]],
        columns: [ColumnAssignment],
        headerRowIndex: Int?,
        existingNumbers: Set<String>,
        failedNumbers: Set<String> = [],
        keptRows: Set<Int>? = nil,
        exclusions: ImportExclusions = .default,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) -> RowReading {
        var indexByRole: [ColumnRole: Int] = [:]
        for column in columns where column.role != .ignore {
            if indexByRole[column.role] == nil {
                indexByRole[column.role] = column.index
            }
        }

        var reading = RowReading()
        var seenNumbers: Set<String> = []
        let total = keptRows?.count ?? dataRows.count
        reading.cards.reserveCapacity(total)
        // The bounds of the chosen window, so an unreadable row from four thousand
        // lines outside it is not dragged into a "latest 500" import. Rows inside the
        // window are kept even when they hold no card, because those are exactly the
        // rows the user needs to see and fix. Both bounds rather than just the start:
        // a window taken from the top of the file has four thousand lines below it,
        // and junk down there is no more part of this import than junk above it.
        let windowStart = keptRows?.min()
        let windowEnd = keptRows?.max()
        var read = 0

        for (offset, row) in dataRows.enumerated() {
            // Abandoning a five-thousand-row read has to actually stop the work, not
            // just hide its result.
            if Task.isCancelled {
                reading.wasCancelled = true
                return reading
            }
            // Reported every so often rather than every row: a progress note that
            // updates five thousand times costs more than the reading it describes.
            let sourceRow = headerRowIndex.map { $0 + offset + 2 } ?? (offset + 1)
            guard row.contains(where: { !$0.isEmpty }) else { continue }

            if let keptRows, !keptRows.contains(offset) {
                // Outside the chosen window entirely, or a row the size gate
                // excluded. Skipped before the expensive normalisation, which is the
                // whole reason the gate exists.
                guard let windowStart, let windowEnd, offset >= windowStart, offset <= windowEnd else { continue }
                guard case .unreadable = makeStagedCard(
                    row: row,
                    indexByRole: indexByRole,
                    sourceRow: sourceRow
                ) else { continue }
            }

            read += 1
            // Reported every so often rather than every row: a progress note that
            // updates five thousand times costs more than the reading it describes.
            if let onProgress, read % Self.progressStride == 0 {
                onProgress(read, total)
            }

            switch makeStagedCard(row: row, indexByRole: indexByRole, sourceRow: sourceRow) {
            case .unreadable:
                reading.excludedNonCardCount += 1
            case .card(var card):
                // The import rules are absolute: whatever the window kept, a JCB,
                // Discover or expired card is left out and counted, so the review
                // can say how many rather than silently importing fewer.
                if let ruleWarning = exclusions.warning(
                    forNumber: card.number,
                    month: card.expiryMonth,
                    year: card.expiryYear,
                    referenceDate: Date()
                ) {
                    reading.excludedCount += 1
                    _ = ruleWarning
                    continue
                }
                // A number the ledger has already seen fail is left out and
                // counted. Checked after the format rules so one row never has
                // two reasons, and before the duplicate marks because a card
                // that is not being imported cannot be a duplicate of anything.
                if failedNumbers.contains(card.number) {
                    reading.previouslyFailedCount += 1
                    continue
                }
                if existingNumbers.contains(card.number) {
                    card.isDuplicateOfExisting = true
                }
                if seenNumbers.contains(card.number) {
                    card.isDuplicateWithinFile = true
                }
                seenNumbers.insert(card.number)
                reading.cards.append(card)
            }
        }

        onProgress?(total, total)
        return reading
    }

    /// How many rows are read between progress reports.
    private static let progressStride = 200

    /// What became of one row.
    private enum RowOutcome {
        case card(StagedCard)
        case unreadable(CardLineIssue)
    }

    /// A row written back out as one line, for reporting and copying.
    static func rowText(_ row: [SpreadsheetCell]) -> String {
        row.map(\.text)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
    }

    /// Reads one row into a staged card, applying every format rule.
    private static func makeStagedCard(
        row: [SpreadsheetCell],
        indexByRole: [ColumnRole: Int],
        sourceRow: Int
    ) -> RowOutcome {
        func cell(_ role: ColumnRole) -> SpreadsheetCell? {
            guard let index = indexByRole[role], index < row.count else { return nil }
            let value = row[index]
            return value.isEmpty ? nil : value
        }
        func text(_ role: ColumnRole) -> String {
            cell(role)?.text ?? ""
        }

        var flags: [ImportFlag] = []

        // A combined cell supplies everything at once; separate columns win when
        // both are present, since they are less ambiguous.
        var combined: CombinedCardValues?
        if let combinedCell = cell(.combined) {
            combined = parseCombined(combinedCell.text)
        }

        let directCellText = text(.cardNumber)
        let rawNumber: String
        if !directCellText.isEmpty, !CardLineParser.isNonCardMetadataText(directCellText) {
            rawNumber = directCellText
        } else {
            rawNumber = combined?.number ?? ""
        }
        var number = NumericText.digitsPreservingLength(from: rawNumber)

        // No column gave a usable number, but the row itself may still hold a whole
        // card line in one cell. Reading the row the way a paste is read recovers it
        // instead of throwing the row away.
        var salvaged: ParsedCardLine?
        let line = rowText(row)
        if number.count < 12 || number.count > maximumCardDigitsAllowed {
            salvaged = CardLineParser.card(in: line)
            if let salvaged {
                number = salvaged.number
                flags.append(ImportFlag(
                    severity: .info,
                    message: "Read from the whole row, since no column held a card number."
                ))
            }
        }

        guard number.count >= 12, number.count <= maximumCardDigitsAllowed else {
            let longest = CardLineParser.longestDigitRun(in: line)
            return .unreadable(longest == 0 ? .noCardNumber : .numberWrongLength(longest))
        }

        // MARK: Excel truncation repair & Luhn validation

        var originalNumber = ""
        var didRepair = false
        let failsChecksum = false

        switch Luhn.repairExcelTruncation(number) {
        case .notNeeded:
            break
        case let .repaired(repaired, from):
            originalNumber = from
            number = repaired
            didRepair = true
            flags.append(ImportFlag(
                severity: .repaired,
                message: "Excel had zeroed the last digit. Recalculated to \u{2026}\(repaired.suffix(4))."
            ))
        case .checksumFailed, .unrecoverable:
            // If a misaligned column held a non-Luhn reference/order ID while
            // another cell in the row holds a valid card, recover it; otherwise
            // automatically exclude the non-Luhn row.
            if salvaged == nil, let recovered = CardLineParser.card(in: line) {
                salvaged = recovered
                number = recovered.number
                flags.append(ImportFlag(
                    severity: .info,
                    message: "Read from the whole row, since the number column failed the card checksum."
                ))
            } else {
                return .unreadable(.failsChecksum)
            }
        }

        // MARK: Expiry

        var month = ""
        var year = ""
        if let expiryCell = cell(.expiry), let parsed = ExpiryParser.parse(expiryCell) {
            month = parsed.month
            year = parsed.year
            if let note = parsed.note {
                flags.append(ImportFlag(severity: .info, message: note))
            }
        } else if cell(.expiryMonth) != nil || cell(.expiryYear) != nil,
                  let parsed = ExpiryParser.parse(monthText: text(.expiryMonth), yearText: text(.expiryYear)) {
            month = parsed.month
            year = parsed.year
        } else if let fromCombined = combined, !fromCombined.month.isEmpty {
            month = fromCombined.month
            year = fromCombined.year
        } else if let salvaged {
            month = salvaged.month
            year = salvaged.year
        }

        if let salvaged, salvaged.didReorderExpiry, !month.isEmpty {
            flags.append(ImportFlag(
                severity: .info,
                message: "Expiry was written year first, so it was read as \(month)/\(year)."
            ))
        }

        if month.isEmpty || year.isEmpty {
            flags.append(ImportFlag(
                severity: .warning,
                message: "No expiry could be read from this row."
            ))
        }

        // MARK: Security code

        let brand = CardBrand.detect(number)
        var cvv = text(.cvv).filter(\.isNumber)
        if cvv.isEmpty, let fromCombined = combined { cvv = fromCombined.cvv }
        if cvv.isEmpty, let salvaged { cvv = salvaged.cvv }
        cvv = String(cvv.prefix(4))

        // A row carrying neither expiry nor CVV that reads as non-card metadata is
        // an order/batch/reference row, never a card — exclude it automatically.
        if salvaged == nil,
           month.isEmpty,
           year.isEmpty,
           cvv.isEmpty,
           CardLineParser.isNonCardMetadataText(line) {
            return .unreadable(.noCardNumber)
        }

        let expectedCVVLength = brand == .amex ? 4 : 3
        if cvv.isEmpty {
            flags.append(ImportFlag(severity: .warning, message: "No security code in this row."))
        } else if cvv.count != expectedCVVLength {
            flags.append(ImportFlag(
                severity: .warning,
                message: "\(brand.rawValue) expects a \(expectedCVVLength)-digit security code "
                    + "but this row has \(cvv.count)."
            ))
        }

        // MARK: Billing details, all sanitised

        var billing = BillingAddress()
        billing.cardholderName = TextSanitizer.clean(text(.cardholderName))
        billing.city = TextSanitizer.clean(text(.city))
        billing.postcode = TextSanitizer.clean(text(.postcode))
        billing.country = TextSanitizer.clean(text(.country))
        billing.phone = TextSanitizer.clean(text(.phone))
        billing.email = TextSanitizer.clean(text(.email))
        billing.bank = TextSanitizer.clean(text(.bank))
        billing.payPrice = PriceText.sanitize(text(.payPrice))

        let rawBase = text(.base)
        billing.baseOriginal = TextSanitizer.clean(rawBase)
        billing.baseLabel = BaseLabel.shorten(rawBase)

        billing.addressLine1 = trimTrailingDuplicates(
            from: TextSanitizer.clean(text(.addressLine1)),
            city: billing.city,
            postcode: billing.postcode,
            country: billing.country
        )

        // MARK: State, derived rather than trusted

        let stateOriginal = TextSanitizer.clean(text(.stateSource))
        let resolution = PostcodeState.resolve(postcode: billing.postcode, country: billing.country)
        billing.state = resolution.state

        var stateReason = resolution.reason
        if !stateOriginal.isEmpty {
            let repeatsCity = !billing.city.isEmpty
                && TextSanitizer.comparisonKey(stateOriginal) == TextSanitizer.comparisonKey(billing.city)
            if repeatsCity {
                stateReason = "Source value repeated the city. \(resolution.reason)."
            } else if PostcodeState.looksLikeUSState(stateOriginal), resolution.region == .australia {
                stateReason = "Source value was a US state on an Australian address. \(resolution.reason)."
            }
        }
        if billing.state.isEmpty, !billing.postcode.isEmpty {
            flags.append(ImportFlag(
                severity: .info,
                message: "State left blank: \(resolution.reason.lowercased())."
            ))
        }

        // MARK: Cross-checks against the discarded columns

        appendCrossCheckFlags(
            binText: text(.binCrossCheck),
            typeText: text(.brandCrossCheck),
            number: number,
            brand: brand,
            didRepair: didRepair,
            flags: &flags
        )

        // MARK: Expiry sanity

        if !month.isEmpty, !year.isEmpty,
           CardExpiry.hasPassed(month: month, year: year, on: Date()) {
            flags.append(ImportFlag(
                severity: .warning,
                message: "Already expired (\(month)/\(year)). A check on this would be wasted."
            ))
        }

        // MARK: Chinese characters

        let scriptFields = removableScriptFields(row: row, indexByRole: indexByRole)
        if !scriptFields.isEmpty {
            flags.append(ImportFlag(
                severity: .info,
                message: "Chinese characters removed from \(listPhrase(scriptFields))."
            ))
        }

        return .card(StagedCard(
            sourceRow: sourceRow,
            number: number,
            expiryMonth: month,
            expiryYear: year,
            cvv: cvv,
            billing: billing,
            flags: flags,
            originalNumber: originalNumber,
            didRepairCheckDigit: didRepair,
            failsChecksum: failsChecksum,
            stateOriginal: stateOriginal,
            stateReason: stateReason
        ))
    }

    /// Upper bound on card digits, kept separate from the private parse constant.
    private static var maximumCardDigitsAllowed: Int { 19 }

    /// Values pulled from a single combined cell such as `number|mm|yy|cvv`.
    private struct CombinedCardValues {
        var number = ""
        var month = ""
        var year = ""
        var cvv = ""
    }

    /// Parses a one-cell card record.
    ///
    /// Deliberately independent of the model's own parser, which is main-actor
    /// bound; this keeps the whole pipeline runnable off the main thread.
    private static func parseCombined(_ text: String) -> CombinedCardValues? {
        let separators: Set<Character> = ["|", ":", ";", ",", "\t", "/", " "]
        let parts = text
            .split(whereSeparator: { separators.contains($0) })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard parts.count >= 3 else { return nil }

        var values = CombinedCardValues()
        values.number = NumericText.digitsPreservingLength(from: parts[0])
        guard values.number.count >= 12 else { return nil }

        let rest = parts.dropFirst().map { $0.filter(\.isNumber) }.filter { !$0.isEmpty }
        if rest.count >= 3 {
            values.month = rest[0]
            values.year = String(rest[1].suffix(2))
            values.cvv = rest[2]
        } else if rest.count == 2 {
            // A four-digit MMYY followed by the security code.
            if rest[0].count == 4 {
                values.month = String(rest[0].prefix(2))
                values.year = String(rest[0].suffix(2))
                values.cvv = rest[1]
            }
        }

        if let month = Int(values.month), !(1...12).contains(month) { values.month = "" }
        if values.month.count == 1 { values.month = "0" + values.month }
        return values
    }

    /// Flags disagreement between the card number and the redundant columns.
    private static func appendCrossCheckFlags(
        binText: String,
        typeText: String,
        number: String,
        brand: CardBrand,
        didRepair: Bool,
        flags: inout [ImportFlag]
    ) {
        let binDigits = NumericText.digitsPreservingLength(from: binText)
        if binDigits.count >= 6, !number.hasPrefix(String(binDigits.prefix(6))) {
            flags.append(ImportFlag(
                severity: .warning,
                message: "The BIN column says \(binDigits.prefix(6)) but the card number starts "
                    + "\(number.prefix(6)). One of the columns may be misaligned."
            ))
        }

        let declared = TextSanitizer.comparisonKey(typeText)
        guard !declared.isEmpty else { return }
        let detected = TextSanitizer.comparisonKey(brand.rawValue)
        let aliases: [String: String] = [
            "mc": "mastercard", "master": "mastercard", "mastercard": "mastercard",
            "visa": "visa", "amex": "amex", "americanexpress": "amex",
            "discover": "discover", "jcb": "jcb", "dinersclub": "diners",
            "diners": "diners", "unionpay": "unionpay", "cup": "unionpay",
        ]
        let normalisedDeclared = aliases[declared] ?? declared
        // Debit/credit values describe funding rather than brand, so they say
        // nothing about a mismatch.
        let fundingWords: Set<String> = ["debit", "credit", "prepaid", "charge"]
        guard !fundingWords.contains(normalisedDeclared) else { return }

        if normalisedDeclared != detected, brand != .unknown {
            flags.append(ImportFlag(
                severity: .warning,
                message: "The Type column says \(typeText) but the number is a \(brand.rawValue)."
            ))
        }
    }

    /// Removes a trailing repetition of the other address columns.
    static func trimTrailingDuplicates(
        from address: String,
        city: String,
        postcode: String,
        country: String
    ) -> String {
        guard !address.isEmpty else { return "" }

        let removableKeys = [city, postcode, country]
            .map(TextSanitizer.comparisonKey)
            .filter { !$0.isEmpty }
        guard !removableKeys.isEmpty else { return address }

        // Comma-separated addresses are handled component by component.
        if address.contains(",") {
            var components = address.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            while let last = components.last, components.count > 1 {
                let key = TextSanitizer.comparisonKey(last)
                // A trailing component that is only the city, postcode, state or a
                // combination of them is redundant.
                let isRedundant = removableKeys.contains(key)
                    || (!key.isEmpty && removableKeys.contains { !$0.isEmpty && key == $0 })
                    || isCombinationOfKeys(key, keys: removableKeys)
                guard isRedundant else { break }
                components.removeLast()
            }
            return components.joined(separator: ", ")
        }

        // Without commas, only an exact tail repetition is safe to strip, since a
        // street name may legitimately contain the city's name.
        var result = address
        for value in [postcode, city] where !value.isEmpty {
            let suffix = " " + value
            if result.lowercased().hasSuffix(suffix.lowercased()), result.count > suffix.count {
                result = String(result.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return TextSanitizer.tidy(result)
    }

    /// True when a key is made up entirely of the removable values run together.
    private static func isCombinationOfKeys(_ key: String, keys: [String]) -> Bool {
        guard !key.isEmpty else { return false }
        var remainder = key
        var didConsume = false
        var madeProgress = true

        while madeProgress, !remainder.isEmpty {
            madeProgress = false
            for candidate in keys where !candidate.isEmpty && remainder.hasPrefix(candidate) {
                remainder = String(remainder.dropFirst(candidate.count))
                didConsume = true
                madeProgress = true
                break
            }
        }
        return didConsume && remainder.isEmpty
    }

    /// Names the imported fields that contained Chinese characters.
    private static func removableScriptFields(
        row: [SpreadsheetCell],
        indexByRole: [ColumnRole: Int]
    ) -> [String] {
        let inspected: [ColumnRole] = [
            .cardholderName, .addressLine1, .city, .country, .bank, .base, .email, .phone,
        ]
        var names: [String] = []
        for role in inspected {
            guard let index = indexByRole[role], index < row.count else { continue }
            let value = row[index].text
            guard TextSanitizer.containsRemovableScript(value) else { continue }
            names.append(role.displayName.lowercased())
        }
        return names
    }

    /// Joins names into readable prose.
    private static func listPhrase(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default:
            return items.dropLast().joined(separator: ", ") + " and " + (items.last ?? "")
        }
    }

}
