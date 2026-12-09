import Foundation

/// How one $Way payment ended.
nonisolated enum WayPaymentOutcome: String, Sendable, Codable {
    /// The receipt page showed. Money moved.
    case paid = "Paid"
    /// The bank said no.
    case declined = "Declined"
    /// No verdict landed inside the budget. Money may have moved.
    case undetermined = "Unclear"
    /// Nothing was sent.
    case failed = "Failed"

    /// What the row says. `failed` is the one that needs rewording: "Failed"
    /// reads like the payment went wrong, when it means the opposite — the
    /// attempt stopped before anything left the phone.
    var label: String {
        switch self {
        case .paid: "Paid"
        case .declined: "Declined"
        case .undetermined: "Unclear"
        case .failed: "Nothing Sent"
        }
    }

    /// Whether this ending is worth keeping evidence for.
    ///
    /// Every ending is. This used to exclude `paid`, on the reasoning that a
    /// payment which simply worked explains itself — which is true right up
    /// until somebody has to prove to a biller that it happened, and the one
    /// payment with no picture is the one that moved money. The folder is kept
    /// in check by `WayEvidenceStore`'s own limit instead, which is where a
    /// storage decision belongs.
    var keepsEvidence: Bool { true }
}

/// Which way a payment was actually made.
nonisolated enum WayPaymentRoute: String, Sendable, Codable {
    /// Straight to the biller's own service. No page was ever drawn.
    case direct = "Direct"
    /// The visible payment page, driven in a browser.
    case page = "Page"

    var label: String { rawValue }

    var explanation: String {
        switch self {
        case .direct: "Paid through the biller's own service — no page to render"
        case .page: "Paid by driving the biller's payment page"
        }
    }
}

/// One step of an attempt, in the order it happened.
nonisolated struct WayPaymentStep: Identifiable, Sendable, Codable, Equatable {
    let id: String
    let title: String
    let isPass: Bool
    /// What the service said, when it said anything.
    let detail: String?
    let milliseconds: Int

    init(title: String, isPass: Bool, detail: String? = nil, milliseconds: Int) {
        self.id = UUID().uuidString
        self.title = title
        self.isPass = isPass
        self.detail = detail
        self.milliseconds = milliseconds
    }
}

/// What one saved picture shows, and what the page said when it was taken.
///
/// Kept beside the picture's file name rather than inside the image: a
/// caption makes a sequence read as a story, and the page read lets a picture
/// be understood later without squinting at it — which step the page was on,
/// what the boxes held (masked), what it was complaining about.
nonisolated struct WayEvidenceNote: Sendable, Codable, Equatable {
    /// The picture's file name in the evidence store.
    let name: String
    /// What the picture shows, in a sentence.
    let caption: String
    /// What the page said about itself when the shutter fired. Nil for a
    /// drawn receipt, which is not a page.
    let pageRead: PayWayPageRead?

    init(name: String, caption: String, pageRead: PayWayPageRead? = nil) {
        self.name = name
        self.caption = caption
        self.pageRead = pageRead
    }
}

/// One $Way payment, finished.
///
/// The only history a payment keeps, kept apart from the card library for the
/// same reason a tokenisation record is: a payment must survive whatever
/// happens to a card, and the two are never written in the same breath.
nonisolated struct WayPaymentRecord: Identifiable, Sendable, Codable, Equatable {
    let id: String
    let cardID: String
    /// The card number, whole. A payment history that hides the card it paid
    /// with cannot answer the one question it is ever asked — which card was
    /// this — so the number is written as it was sent.
    let number: String
    let brand: String
    /// The amount asked for, exactly as written on the form: "50.00".
    let amount: String
    /// The seven-digit reference the form was given, so two attempts on one
    /// card can always be told apart — and so the biller can be asked about
    /// exactly this payment.
    let reference: String
    /// The name typed into the form: the card's own, or the one made up for
    /// it. Optional because older records were written before it was kept.
    let cardholderName: String?
    let outcome: WayPaymentOutcome
    /// The receipt line, the decline reason, or what went wrong.
    let detail: String?
    let finishedAt: Date

    /// Which route carried this payment. Optional: records written before the
    /// direct route existed cannot answer it, and inventing an answer for them
    /// would be worse than admitting it is not known.
    let route: WayPaymentRoute?

    /// Why the direct route stood down, when it did. Present only on payments
    /// that fell back to the page.
    let fallbackReason: String?

    /// Every step of the attempt, in order.
    let steps: [WayPaymentStep]

    /// How long the whole attempt took.
    let milliseconds: Int?

    /// Every picture this payment left behind, in the order they were taken.
    ///
    /// A list rather than one file because a page payment is worth two
    /// pictures: the review page just before Confirm — the last moment
    /// nothing had been sent — and the result. An attempt that stopped short
    /// keeps one, of where it stopped. The drawn receipt comes last.
    let evidenceNames: [String]

    /// A caption and a page read for each picture, by file name.
    ///
    /// Kept separately from `evidenceNames` so a record written before
    /// captions existed still lists its pictures; a picture with no note is
    /// simply shown without one.
    let evidenceNotes: [WayEvidenceNote]

    /// What went wrong, named. Optional because records written before the
    /// classification existed genuinely do not know.
    let diagnosis: WayDiagnosis?

    /// Everything the attempt said, in order, timed from its own start.
    let trace: [WayTraceLine]

    /// True when this payment was made by "Prove it for real" rather than by
    /// an ordinary run.
    ///
    /// Worth recording rather than inferring. A proving payment is a real
    /// payment of real money and belongs in the history exactly like any
    /// other, but it was made to answer a question rather than to test a card,
    /// and a history that cannot tell the two apart invites somebody to read a
    /// deliberate $50 as an unexplained charge.
    let isProvingPayment: Bool

    init(
        cardID: String,
        number: String,
        brand: String,
        amount: String,
        reference: String,
        cardholderName: String? = nil,
        outcome: WayPaymentOutcome,
        detail: String? = nil,
        route: WayPaymentRoute? = nil,
        fallbackReason: String? = nil,
        steps: [WayPaymentStep] = [],
        milliseconds: Int? = nil,
        evidenceNames: [String] = [],
        evidenceNotes: [WayEvidenceNote] = [],
        diagnosis: WayDiagnosis? = nil,
        trace: [WayTraceLine] = [],
        isProvingPayment: Bool = false
    ) {
        self.id = UUID().uuidString
        self.cardID = cardID
        self.number = number
        self.brand = brand
        self.amount = amount
        self.reference = reference
        self.cardholderName = cardholderName
        self.outcome = outcome
        self.detail = detail
        self.finishedAt = Date()
        self.route = route
        self.fallbackReason = fallbackReason
        self.steps = steps
        self.milliseconds = milliseconds
        self.evidenceNames = evidenceNames
        self.evidenceNotes = evidenceNotes
        self.diagnosis = diagnosis
        self.trace = trace
        self.isProvingPayment = isProvingPayment
    }

    /// The picture a list row means when it says "evidence": the last one
    /// taken, which is the page as the attempt left it.
    var evidenceName: String? { evidenceNames.last }

    /// True when there is more than one frame to look through.
    var hasEvidenceSequence: Bool { evidenceNames.count > 1 }

    /// What one picture shows, or nil for a picture saved before captions.
    func caption(forEvidenceNamed name: String) -> String? {
        evidenceNotes.first { $0.name == name }?.caption
    }

    /// What the page said when one picture was taken, when that was kept.
    func pageRead(forEvidenceNamed name: String) -> PayWayPageRead? {
        evidenceNotes.first { $0.name == name }?.pageRead
    }

    private enum CodingKeys: String, CodingKey {
        case id, cardID, number, brand, amount, reference, cardholderName
        case outcome, detail, finishedAt, route, fallbackReason, steps
        case milliseconds, evidenceName, evidenceNames, evidenceNotes, diagnosis, trace
        case isProvingPayment
    }

    /// Decoded field by field so a record written by an earlier build still
    /// loads. A history that silently empties itself after an update is worse
    /// than one that is missing a column.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        cardID = try container.decode(String.self, forKey: .cardID)
        number = try container.decode(String.self, forKey: .number)
        brand = try container.decode(String.self, forKey: .brand)
        amount = try container.decode(String.self, forKey: .amount)
        reference = try container.decode(String.self, forKey: .reference)
        cardholderName = try container.decodeIfPresent(String.self, forKey: .cardholderName)
        outcome = try container.decode(WayPaymentOutcome.self, forKey: .outcome)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        finishedAt = try container.decode(Date.self, forKey: .finishedAt)
        route = try container.decodeIfPresent(WayPaymentRoute.self, forKey: .route)
        fallbackReason = try container.decodeIfPresent(String.self, forKey: .fallbackReason)
        steps = try container.decodeIfPresent([WayPaymentStep].self, forKey: .steps) ?? []
        milliseconds = try container.decodeIfPresent(Int.self, forKey: .milliseconds)
        // A record written before the sequence existed carries one name under
        // the old key. Read it into the list rather than dropping it: an old
        // payment's only picture is still that payment's only picture.
        if let many = try container.decodeIfPresent([String].self, forKey: .evidenceNames) {
            evidenceNames = many
        } else if let one = try container.decodeIfPresent(String.self, forKey: .evidenceName) {
            evidenceNames = [one]
        } else {
            evidenceNames = []
        }
        // Captions arrived later still. A record without them shows its
        // pictures exactly as it always did.
        evidenceNotes = try container.decodeIfPresent([WayEvidenceNote].self, forKey: .evidenceNotes) ?? []
        diagnosis = try container.decodeIfPresent(WayDiagnosis.self, forKey: .diagnosis)
        trace = try container.decodeIfPresent([WayTraceLine].self, forKey: .trace) ?? []
        // A record written before proving payments existed was an ordinary
        // one, which is the only safe reading: claiming an old payment was
        // deliberate would rewrite history.
        isProvingPayment = try container.decodeIfPresent(Bool.self, forKey: .isProvingPayment) ?? false
    }

    /// Encoded field by field so the old single-name key keeps being written.
    ///
    /// A build that reads this file without knowing about the sequence still
    /// finds the picture it expects under the name it expects.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(cardID, forKey: .cardID)
        try container.encode(number, forKey: .number)
        try container.encode(brand, forKey: .brand)
        try container.encode(amount, forKey: .amount)
        try container.encode(reference, forKey: .reference)
        try container.encodeIfPresent(cardholderName, forKey: .cardholderName)
        try container.encode(outcome, forKey: .outcome)
        try container.encodeIfPresent(detail, forKey: .detail)
        try container.encode(finishedAt, forKey: .finishedAt)
        try container.encodeIfPresent(route, forKey: .route)
        try container.encodeIfPresent(fallbackReason, forKey: .fallbackReason)
        try container.encode(steps, forKey: .steps)
        try container.encodeIfPresent(milliseconds, forKey: .milliseconds)
        try container.encode(evidenceNames, forKey: .evidenceNames)
        try container.encodeIfPresent(evidenceName, forKey: .evidenceName)
        if !evidenceNotes.isEmpty {
            try container.encode(evidenceNotes, forKey: .evidenceNotes)
        }
        try container.encodeIfPresent(diagnosis, forKey: .diagnosis)
        try container.encode(trace, forKey: .trace)
        try container.encode(isProvingPayment, forKey: .isProvingPayment)
    }

    /// The amount as a person reads it: "$50.00".
    var amountLabel: String { "$\(amount)" }

    /// The amount as a number, for totalling a run. Zero when it cannot be
    /// read, which is the only honest answer — guessing would overstate what
    /// was spent, and that is the one number nobody may inflate.
    var amountValue: Double {
        Double(amount.filter { $0.isNumber || $0 == "." }) ?? 0
    }

    /// True when this payment actually moved money.
    var didSpend: Bool { outcome == .paid }

    /// True when the bank gave a definite answer, either way.
    ///
    /// The distinction completion proof turns on: a decline is a definite
    /// answer and proves the path end to end, because the request reached the
    /// bank, the bank decided, and the app read the decision. Only "unclear"
    /// and "nothing sent" prove nothing.
    var hasDefiniteAnswer: Bool { outcome == .paid || outcome == .declined }

    /// What went wrong, falling back to a bare reading of the outcome for
    /// records written before the classification existed.
    var failureKind: WayFailureKind {
        if let diagnosis { return diagnosis.kind }
        switch outcome {
        case .paid: return .paid
        case .declined: return .bankDeclined
        case .undetermined: return .noVerdict
        case .failed: return .unknown
        }
    }

    /// Said on every payment screen and in every report, in these words.
    static let resultDisclaimer =
        "A PayWay charge is not a PPSR search. An ordinary paid charge can mark the card Working; Needs PayWay Verify settle follows its own rule. Declines stay a badge only."

    /// How long the attempt took, as a person reads it.
    var durationLabel: String? {
        guard let milliseconds, milliseconds > 0 else { return nil }
        if milliseconds < 1_000 { return "\(milliseconds)ms" }
        return String(format: "%.1fs", Double(milliseconds) / 1_000)
    }

    /// True when the search term appears in the number's digits, the
    /// reference, or the name used.
    func matches(searchTerm: String) -> Bool {
        let term = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        let termDigits = term.filter(\.isNumber)
        if !termDigits.isEmpty {
            if number.filter(\.isNumber).contains(termDigits) { return true }
            if reference.contains(termDigits) { return true }
        }
        if let cardholderName, cardholderName.localizedStandardContains(term) { return true }
        return brand.localizedStandardContains(term)
    }
}
