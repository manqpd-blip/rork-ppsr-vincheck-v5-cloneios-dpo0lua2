import Foundation

/// What a spreadsheet column contributes to an imported card.
nonisolated enum ColumnRole: String, CaseIterable, Sendable, Identifiable {
    case ignore
    case cardNumber
    case expiry
    case expiryMonth
    case expiryYear
    case cvv
    case cardholderName
    case email
    case phone
    case postcode
    case city
    /// Read for reference only; the stored state is derived from the postcode.
    case stateSource
    case addressLine1
    case bank
    case country
    case base
    case payPrice
    /// Compared against the card number, then discarded.
    case binCrossCheck
    /// Compared against the detected brand, then discarded.
    case brandCrossCheck
    /// One cell holding number, expiry and security code together.
    case combined

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ignore: "Not imported"
        case .cardNumber: "Card number"
        case .expiry: "Expiry"
        case .expiryMonth: "Expiry month"
        case .expiryYear: "Expiry year"
        case .cvv: "Security code"
        case .cardholderName: "Name"
        case .email: "Email"
        case .phone: "Phone"
        case .postcode: "Postcode"
        case .city: "City"
        case .stateSource: "State (reference)"
        case .addressLine1: "Address"
        case .bank: "Bank"
        case .country: "Country"
        case .base: "Base"
        case .payPrice: "Pay price"
        case .binCrossCheck: "BIN (cross-check)"
        case .brandCrossCheck: "Type (cross-check)"
        case .combined: "Combined card details"
        }
    }

    /// Roles offered when reassigning a column by hand.
    static var assignableRoles: [ColumnRole] {
        allCases
    }

    /// True when the column's value never reaches the saved card.
    var isDiscarded: Bool {
        switch self {
        case .ignore, .binCrossCheck, .brandCrossCheck, .stateSource: true
        default: false
        }
    }

    /// True when the role is required to build a usable card.
    var isEssential: Bool {
        switch self {
        case .cardNumber, .combined: true
        default: false
        }
    }
}

/// How sure the detector is about a column's role.
nonisolated enum DetectionConfidence: String, Sendable {
    case certain
    case likely
    case uncertain

    var label: String {
        switch self {
        case .certain: "Certain"
        case .likely: "Likely"
        case .uncertain: "Unsure"
        }
    }
}

/// A column, its assigned role, and why that role was chosen.
nonisolated struct ColumnAssignment: Sendable, Identifiable {
    let index: Int
    let header: String
    var role: ColumnRole
    var confidence: DetectionConfidence
    var reason: String
    let samples: [String]
    /// True once the user has overridden the detected role.
    var isManual: Bool = false

    var id: Int { index }

    /// Column letter as Excel would show it, for orientation in the preview.
    var columnLetter: String {
        var value = index
        var letters = ""
        repeat {
            letters = String(UnicodeScalar(UInt8(65 + value % 26))) + letters
            value = value / 26 - 1
        } while value >= 0
        return letters
    }
}

nonisolated enum ImportSeverity: String, Sendable {
    /// Something was fixed automatically.
    case repaired
    /// Something is suspect and worth your attention.
    case warning
    /// Neutral note about a transformation that was applied.
    case info
}

nonisolated struct ImportFlag: Sendable, Identifiable, Equatable {
    let id: UUID
    let severity: ImportSeverity
    let message: String

    init(severity: ImportSeverity, message: String) {
        self.id = UUID()
        self.severity = severity
        self.message = message
    }
}

/// Which review group a row falls into.
nonisolated enum ImportBucket: String, Sendable, CaseIterable, Identifiable {
    case ready
    case repaired
    case flagged
    case duplicate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ready: "Ready"
        case .repaired: "Repaired"
        case .flagged: "Flagged"
        case .duplicate: "Duplicate"
        }
    }

    var explanation: String {
        switch self {
        case .ready: "Clean rows with nothing to report."
        case .repaired: "Excel had zeroed the last digit. It has been recalculated."
        case .flagged: "Imported, but something looks wrong. Worth checking before spending a search."
        case .duplicate: "Already in your saved cards, or repeated within this file."
        }
    }
}

/// One prospective card, staged for review before anything is saved.
nonisolated struct StagedCard: Sendable, Identifiable {
    let id: UUID
    /// One-based row number in the source, for pointing you at the original.
    let sourceRow: Int
    var number: String
    var expiryMonth: String
    var expiryYear: String
    var cvv: String
    var billing: BillingAddress
    var flags: [ImportFlag]
    /// The damaged number, when a check digit was recomputed.
    var originalNumber: String
    var didRepairCheckDigit: Bool
    var failsChecksum: Bool
    var isDuplicateOfExisting: Bool
    var isDuplicateWithinFile: Bool
    /// The State column's raw value, kept so review can show what was replaced.
    var stateOriginal: String
    var stateReason: String

    init(
        sourceRow: Int,
        number: String,
        expiryMonth: String,
        expiryYear: String,
        cvv: String,
        billing: BillingAddress,
        flags: [ImportFlag] = [],
        originalNumber: String = "",
        didRepairCheckDigit: Bool = false,
        failsChecksum: Bool = false,
        isDuplicateOfExisting: Bool = false,
        isDuplicateWithinFile: Bool = false,
        stateOriginal: String = "",
        stateReason: String = ""
    ) {
        self.id = UUID()
        self.sourceRow = sourceRow
        self.number = number
        self.expiryMonth = expiryMonth
        self.expiryYear = expiryYear
        self.cvv = cvv
        self.billing = billing
        self.flags = flags
        self.originalNumber = originalNumber
        self.didRepairCheckDigit = didRepairCheckDigit
        self.failsChecksum = failsChecksum
        self.isDuplicateOfExisting = isDuplicateOfExisting
        self.isDuplicateWithinFile = isDuplicateWithinFile
        self.stateOriginal = stateOriginal
        self.stateReason = stateReason
    }

    var isDuplicate: Bool { isDuplicateOfExisting || isDuplicateWithinFile }

    var hasWarnings: Bool { flags.contains { $0.severity == .warning } }

    /// Review group, in priority order: duplicates first, then problems, then fixes.
    var bucket: ImportBucket {
        if isDuplicate { return .duplicate }
        if hasWarnings { return .flagged }
        if didRepairCheckDigit { return .repaired }
        return .ready
    }

    /// The number as the review screen shows it: grouped, and never abbreviated.
    ///
    /// This used to hide the middle digits behind bullets, which made checking an
    /// import against its source impossible — the one job this screen has. Grouped
    /// in fours instead, which helps a human compare digits without removing any.
    /// Strict fours including Amex, so the number reads the same shape here as it
    /// does on the card page and on the notch — see `CardDigits.grouped`.
    var groupedNumber: String {
        CardDigits.grouped(number)
    }

    var brand: CardBrand { CardBrand.detect(number) }

    /// Converts to the app's card model, carrying the import record with it.
    ///
    /// Main-actor bound because `TestCard` is observable UI state; every other
    /// stage of the pipeline stays off the main thread.
    @MainActor
    func makeCard(sourceName: String) -> TestCard {
        var info = CardImportInfo()
        info.repairedCheckDigit = didRepairCheckDigit
        info.originalNumber = originalNumber
        info.failsChecksum = failsChecksum
        info.warnings = flags.filter { $0.severity != .info }.map(\.message)
        info.sourceName = sourceName

        return TestCard(
            number: number,
            expiryMonth: expiryMonth,
            expiryYear: expiryYear,
            cvv: cvv,
            billing: billing.isEmpty ? nil : billing,
            importInfo: info
        )
    }
}

/// A row that held no usable card number, and why it could not be read.
///
/// Counting these is not enough: the fix differs every time, so each row is kept
/// with its own reason and its original text, ready to be shown or copied back out.
nonisolated struct UnreadableRow: Sendable, Identifiable, Equatable {
    /// One-based row number in the source, for pointing you at the original.
    let sourceRow: Int
    let text: String
    let issue: CardLineIssue

    var id: Int { sourceRow }
    var reason: String { issue.message }
}

/// Everything the review screen needs about one parsed file.
nonisolated struct ImportPreview: Sendable {
    var sourceName: String
    var sheetName: String
    var columns: [ColumnAssignment]
    var headerRowIndex: Int?
    var cards: [StagedCard]
    /// True when the header row matched the known export layout exactly.
    var matchedKnownLayout: Bool
    /// Rows that held no card number at all, each with its own reason.
    var unreadableRows: [UnreadableRow]
    /// True when the read was abandoned part way through, so this preview is partial.
    var wasCancelled: Bool = false
    /// Cards left out by the import rules (JCB, Discover, expired).
    var excludedCount: Int = 0
    /// Cards left out because the permanent ledger has already seen them fail.
    ///
    /// Counted rather than staged, so the review screen can say how many were
    /// held back and offer to bring them in after all.
    var previouslyFailedCount: Int = 0
    /// Non-card rows (such as `"order:"` headers, section dividers, or blank/summary
    /// rows) excluded automatically rather than flagged as badly formed cards.
    var excludedNonCardCount: Int = 0

    /// Total valid cards parsed from the sheet across staged, rule-excluded, and
    /// previously-failed rows.
    var parsedCardCount: Int {
        cards.count + excludedCount + previouslyFailedCount
    }

    var unreadableRowCount: Int { unreadableRows.count }

    /// The unreadable rows as they were written, for copying back out.
    var unreadableText: String {
        unreadableRows.map(\.text).joined(separator: "\n")
    }

    func cards(in bucket: ImportBucket) -> [StagedCard] {
        cards.filter { $0.bucket == bucket }
    }

    func count(of bucket: ImportBucket) -> Int {
        cards.reduce(into: 0) { total, card in
            if card.bucket == bucket { total += 1 }
        }
    }
}
