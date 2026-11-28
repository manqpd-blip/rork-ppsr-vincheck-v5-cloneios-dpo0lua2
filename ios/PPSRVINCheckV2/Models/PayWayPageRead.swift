import Foundation

// MARK: - The seven boxes

/// The seven boxes on the PayWay details form, and the rule for finding each.
///
/// Two kinds of box. The money boxes — card number, expiry, security code and
/// amount — must be exactly where the page has always put them: a card number
/// typed into a box found by guesswork is a card number sent somewhere nobody
/// checked. The name and the reference are allowed to move, and may be found by
/// their label or purpose when their box is not where it was.
nonisolated enum PayWayFormField: String, Sendable, Codable, CaseIterable {
    case reference
    case amount
    case cardholderName
    case cardNumber
    case expiryMonth
    case expiryYear
    case securityCode

    /// The box as a person names it.
    var label: String {
        switch self {
        case .reference: "reference"
        case .amount: "amount"
        case .cardholderName: "cardholder name"
        case .cardNumber: "card number"
        case .expiryMonth: "expiry month"
        case .expiryYear: "expiry year"
        case .securityCode: "security code"
        }
    }

    /// The id the page's own bundle renders for this box (`id:s.name`).
    var pageID: String {
        switch self {
        case .reference: "paymentReference"
        case .amount: "paymentAmount"
        case .cardholderName: "cardholderName"
        case .cardNumber: "cardNumber"
        case .expiryMonth: "expiryDateMonth"
        case .expiryYear: "expiryDateYear"
        case .securityCode: "cvn"
        }
    }

    /// Where the page has always put this box: its own id, inside the mounted app.
    var exactSelector: String { "#app #\(pageID)" }

    /// True when the box must be exactly at `exactSelector` or the attempt stops.
    var isStrict: Bool {
        switch self {
        case .cardNumber, .expiryMonth, .expiryYear, .securityCode, .amount: true
        case .reference, .cardholderName: false
        }
    }

    /// Other ways of finding a box that is allowed to move. Empty for the
    /// strict boxes, by construction rather than by convention.
    var fallbacks: [[String: String]] {
        switch self {
        case .reference:
            return [
                ["type": "name", "value": "paymentReference"],
                ["type": "label", "value": "reference"],
                ["type": "placeholder", "value": "reference"],
                ["type": "css", "value": "input[id*=\"reference\" i], input[name*=\"reference\" i]"],
            ]
        case .cardholderName:
            return [
                ["type": "name", "value": "cardholderName"],
                ["type": "autocomplete", "value": "cc-name"],
                ["type": "label", "value": "name on card"],
                ["type": "label", "value": "cardholder"],
                ["type": "css", "value": "input[id*=\"holder\" i], input[name*=\"holder\" i]"],
            ]
        case .amount, .cardNumber, .expiryMonth, .expiryYear, .securityCode:
            return []
        }
    }

    /// What the page-side locator is handed for this box, as JSON-ready data.
    var locatorSpec: [String: Any] {
        ["key": rawValue, "exact": exactSelector, "strict": isStrict, "fallbacks": fallbacks]
    }

    /// Which box an element on the page is, from what the page says about it.
    ///
    /// The page's own ids first, then the browser autofill hints, then the
    /// words around the box. Nil for anything that is none of the seven.
    static func recognise(id: String, name: String, autocomplete: String, label: String) -> PayWayFormField? {
        for field in allCases where field.pageID == id || field.pageID == name {
            return field
        }
        switch autocomplete.lowercased() {
        case "cc-number": return .cardNumber
        case "cc-exp-month": return .expiryMonth
        case "cc-exp-year": return .expiryYear
        case "cc-csc": return .securityCode
        case "cc-name": return .cardholderName
        default: break
        }
        let words = "\(id) \(name) \(label)".lowercased()
        if words.contains("cvn") || words.contains("cvv") || words.contains("cvc") || words.contains("security code") {
            return .securityCode
        }
        if words.contains("card") && words.contains("number") { return .cardNumber }
        if words.contains("month") { return .expiryMonth }
        if words.contains("year") { return .expiryYear }
        if words.contains("amount") { return .amount }
        if words.contains("reference") { return .reference }
        if words.contains("name") && (words.contains("card") || words.contains("holder")) { return .cardholderName }
        return nil
    }

    /// The value as it may be written down.
    ///
    /// A card number becomes its last four; the expiry and the security code
    /// become nothing but the fact that they were filled. The amount, the
    /// reference and the name are not secrets and are kept as they are.
    func masked(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        switch self {
        case .cardNumber:
            let digits = trimmed.filter(\.isNumber)
            return digits.count >= 4 ? "•••• \(digits.suffix(4))" : "••••"
        case .securityCode:
            return "•••"
        case .expiryMonth, .expiryYear:
            return "••"
        case .amount, .reference, .cardholderName:
            return trimmed.count > 40 ? String(trimmed.prefix(40)) + "…" : trimmed
        }
    }
}

// MARK: - The words the page uses

/// The wording that decides a verdict, kept in one place so the session that
/// reads the live page and the model that summarises it can never disagree.
nonisolated enum PayWayPageWords {
    static let decline = [
        "declined",
        "unsuccessful",
        "not successful",
        "was rejected",
        "payment failed",
        "could not be processed",
        "unable to process",
        "not approved",
        "invalid card",
        "expired card",
        "insufficient funds",
        "do not honour",
    ]

    static let success = [
        "receipt number",
        "receipt no",
        "payment successful",
        "payment was successful",
        "payment has been processed",
        "successfully processed",
        "transaction approved",
        "payment approved",
        "thank you for your payment",
        "payment complete",
    ]

    static let complaint = [
        "required",
        "invalid",
        "must be",
        "please enter",
        "please check",
        "not valid",
        "incorrect",
        "too short",
        "too long",
    ]

    /// The words a page uses about its robot check.
    static let robotCheck = [
        "security check",
        "verification",
        "robot",
        "captcha",
    ]

    /// What the page says when a confirmation is refused — its security check
    /// above all.
    static let confirmRefusal = complaint + robotCheck + [
        "try again",
    ]
}

/// Small text helpers shared by the page reader and the session.
nonisolated enum PayWayPageText {
    static func lines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func lineSet(_ text: String) -> Set<String> {
        Set(lines(text))
    }

    static func firstLine(matching words: [String], in lines: [String]) -> String? {
        for line in lines {
            let lowered = line.lowercased()
            if words.contains(where: { lowered.contains($0) }) {
                return line
            }
        }
        return nil
    }

    /// A page can write a long line, and a log has to stay readable.
    static func clipped(_ line: String, to limit: Int = 160) -> String {
        line.count > limit ? String(line.prefix(limit)) + "…" : line
    }

    /// Any run of twelve or more digits becomes its last four.
    ///
    /// A page's own complaint can quote the card number back at it, and
    /// nothing quoted may be written down whole.
    static func maskingLongDigitRuns(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\d{12,}") else { return text }
        var result = text
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed()
        for match in matches {
            guard let range = Range(match.range, in: result) else { continue }
            let lastFour = String(result[range].suffix(4))
            result.replaceSubrange(range, with: "•••• " + lastFour)
        }
        return result
    }

    /// The first capture group of a pattern, or nil.
    static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let captured = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[captured])
    }

    /// True when a run of digits appears on its own — not inside a longer number.
    static func digitsAppear(_ digits: String, in text: String) -> Bool {
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return false }
        let pattern = "(?<!\\d)\(digits)(?!\\d)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// True when a money figure appears as written — "100.00" matches "$100.00"
    /// and "1,000.00" alike, but never the "100.00" inside "1100.00".
    static func amountAppears(_ amount: String, in text: String) -> Bool {
        let parts = amount.split(separator: ".", maxSplits: 1).map(String.init)
        guard let whole = parts.first, !whole.isEmpty, whole.allSatisfy(\.isNumber) else { return false }
        let cents = parts.count > 1 ? parts[1] : "00"
        guard cents.allSatisfy(\.isNumber) else { return false }
        // Thousands separators are optional between any two whole digits.
        let wholePattern = whole.map { String($0) }.joined(separator: ",?")
        let pattern = "(?<![\\d.,])\(wholePattern)\\.\(cents)(?!\\d)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

// MARK: - What the page reports about itself

/// Everything one pass over the live page returns, before any judgement.
///
/// Raw on purpose: this is what the page's structure and words *are*. What they
/// mean — which step the page is on, what the key facts are — is worked out
/// from it by `PayWayPageRead`, so that the working-out can be tested without a
/// page.
nonisolated struct PayWayPageSignals: Sendable, Equatable {
    nonisolated struct Field: Sendable, Equatable {
        var id: String = ""
        var name: String = ""
        var autocomplete: String = ""
        var type: String = "text"
        var label: String = ""
        var value: String = ""
        var isVisible: Bool = true
        var isDisabled: Bool = false
    }

    nonisolated struct Button: Sendable, Equatable {
        var label: String
        var isEnabled: Bool
        var isVisible: Bool = true
    }

    nonisolated struct Alert: Sendable, Equatable {
        var text: String
        /// True when the element is one the page uses for errors, not hints.
        var isStrong: Bool
    }

    nonisolated struct Robot: Sendable, Equatable {
        var isVisible: Bool
        var kind: String
        var isAnswered: Bool
    }

    var url: String = ""
    var title: String = ""
    var appChildren: Int = 0
    var hasHandoffForm: Bool = false
    var hasDetailsForm: Bool = false
    var hasConfirmForm: Bool = false
    /// The one box whose presence proves the app rendered the details form.
    var hasReferenceBox: Bool = false
    var fields: [Field] = []
    var buttons: [Button] = []
    var alerts: [Alert] = []
    var robot: Robot?
    var frameHosts: [String] = []
    var text: String = ""
    var scriptError: String = ""

    /// The page's words plus what its visible boxes hold.
    ///
    /// A review page may print what was typed inside read-only boxes, and a
    /// box's contents are not part of the page's text. Anything that reads the
    /// page back has to look in both places, or a payment that is exactly
    /// right would be stopped for "not showing" what it plainly shows.
    var searchableText: String {
        let boxLines = fields
            .filter { $0.isVisible && $0.type != "password" && !$0.value.isEmpty }
            .map { "\($0.label) \($0.value)" }
        return boxLines.isEmpty ? text : text + "\n" + boxLines.joined(separator: "\n")
    }
}

nonisolated extension PayWayPageSignals {
    /// Reads the JSON the page-side reader returns.
    init(json object: [String: Any]) {
        self.init()
        url = object["url"] as? String ?? ""
        title = object["title"] as? String ?? ""
        appChildren = object["appChildren"] as? Int ?? 0
        hasHandoffForm = object["handoff"] as? Bool ?? false
        hasDetailsForm = object["detailsForm"] as? Bool ?? false
        hasConfirmForm = object["confirmForm"] as? Bool ?? false
        hasReferenceBox = object["referenceBox"] as? Bool ?? false
        fields = (object["fields"] as? [[String: Any]] ?? []).map { raw in
            Field(
                id: raw["id"] as? String ?? "",
                name: raw["name"] as? String ?? "",
                autocomplete: raw["autocomplete"] as? String ?? "",
                type: raw["type"] as? String ?? "text",
                label: raw["label"] as? String ?? "",
                value: raw["value"] as? String ?? "",
                isVisible: raw["visible"] as? Bool ?? true,
                isDisabled: raw["disabled"] as? Bool ?? false
            )
        }
        buttons = (object["buttons"] as? [[String: Any]] ?? []).map { raw in
            Button(
                label: raw["label"] as? String ?? "",
                isEnabled: raw["enabled"] as? Bool ?? true,
                isVisible: raw["visible"] as? Bool ?? true
            )
        }
        alerts = (object["alerts"] as? [[String: Any]] ?? []).map { raw in
            Alert(text: raw["text"] as? String ?? "", isStrong: raw["strong"] as? Bool ?? true)
        }
        if let raw = object["robot"] as? [String: Any] {
            robot = Robot(
                isVisible: raw["visible"] as? Bool ?? false,
                kind: raw["kind"] as? String ?? "unknown",
                isAnswered: raw["answered"] as? Bool ?? false
            )
        }
        frameHosts = object["frames"] as? [String] ?? []
        text = object["text"] as? String ?? ""
        scriptError = object["scriptError"] as? String ?? ""
    }
}

// MARK: - Where the page is

/// Where the PayWay page is, decided from what is on it.
///
/// Decided from structure — which forms, boxes and buttons exist — before
/// words are consulted. The receipt and the decline are the exception: they are
/// both "a page with no form left on it", and only the bank's own wording tells
/// them apart.
nonisolated enum PayWayPageStep: String, Sendable, Codable, Equatable {
    case detailsForm
    case review
    case receipt
    case declined
    case signInHandoff
    case robotCheck
    case blank
    case other

    var label: String {
        switch self {
        case .detailsForm: "Details form"
        case .review: "Review page"
        case .receipt: "Receipt"
        case .declined: "Declined"
        case .signInHandoff: "Sign-in handoff"
        case .robotCheck: "Robot check"
        case .blank: "Blank page"
        case .other: "Unrecognised page"
        }
    }
}

// MARK: - The compact read

/// A compact record of what the PayWay page showed at one moment.
///
/// Kept with each picture a payment leaves behind, so the picture can be read
/// later without squinting at it: which step the page was on, which boxes were
/// there and filled (masked), which buttons were live, what it was complaining
/// about, whether a robot check was drawn, and the facts that matter — amount,
/// last four, reference, receipt number.
///
/// Carries no card number, expiry or security code, ever. Those are masked
/// before this is built, not before it is saved.
nonisolated struct PayWayPageRead: Sendable, Codable, Equatable {
    nonisolated struct Field: Sendable, Codable, Equatable {
        let kind: PayWayFormField?
        let id: String
        let label: String
        let isFilled: Bool
        /// The value as it may be written down. Empty for boxes that are none
        /// of the seven, whose contents are nobody's business.
        let maskedValue: String
    }

    nonisolated struct Button: Sendable, Codable, Equatable {
        let label: String
        let isEnabled: Bool
    }

    nonisolated struct Alert: Sendable, Codable, Equatable {
        let text: String
        /// True when it reads as a complaint rather than a hint.
        let isComplaint: Bool
    }

    nonisolated struct RobotCheck: Sendable, Codable, Equatable {
        let isVisible: Bool
        let kind: String
        /// True once the widget has written its answer token into the page.
        let isAnswered: Bool
    }

    /// The facts a person would read off the page.
    nonisolated struct Facts: Sendable, Codable, Equatable {
        /// As a plain number, "100.00".
        var amount: String?
        var cardLastFour: String?
        var reference: String?
        var receiptNumber: String?
        var declineReason: String?

        /// Reads the facts out of the page's visible text.
        ///
        /// Any long run of digits is masked first, so nothing a page might
        /// print whole — or hold in a box — can be read into a fact.
        static func extract(from rawText: String) -> Facts {
            let text = PayWayPageText.maskingLongDigitRuns(rawText)
            var facts = Facts()
            facts.receiptNumber = PayWayPageText.firstCapture(
                #"receipt\s*(?:number|no\.?|#)?\s*[:\-]?\s*((?=[A-Za-z0-9\-]*\d)[A-Za-z0-9\-]{4,})"#,
                in: text
            )
            // The figure next to the word "amount" first, and only one that
            // reads as money — a dollar sign or cents — so a stray number
            // nearby is never taken for the amount.
            let amountPatterns = [
                #"amount[^\d$]{0,40}\$\s?(\d[\d,]*(?:\.\d{1,2})?)"#,
                #"amount[^\d$]{0,40}(\d[\d,]*\.\d{2})"#,
                #"\$\s?(\d[\d,]*\.\d{2})"#,
            ]
            for pattern in amountPatterns {
                if let raw = PayWayPageText.firstCapture(pattern, in: text) {
                    facts.amount = Self.plainAmount(raw)
                    break
                }
            }
            facts.cardLastFour = PayWayPageText.firstCapture(
                #"(?:(?:[•*xX#·]{2,}[\s\-]*)+|\.{2,}\s*|ending(?:\s+in)?\s+)(\d{4})\b"#,
                in: text
            )
            facts.reference = PayWayPageText.firstCapture(#"reference[^\d]{0,40}(\d{6,10})\b"#, in: text)
            facts.declineReason = PayWayPageText.firstLine(
                matching: PayWayPageWords.decline,
                in: PayWayPageText.lines(text)
            ).map { PayWayPageText.clipped($0, to: 120) }
            return facts
        }

        /// "1,234.5" → "1234.50", so amounts compare as the same number.
        private static func plainAmount(_ raw: String) -> String {
            let cleaned = raw.replacingOccurrences(of: ",", with: "")
            guard let value = Double(cleaned) else { return cleaned }
            return String(format: "%.2f", value)
        }
    }

    let step: PayWayPageStep
    let url: String
    let title: String
    let fields: [Field]
    let buttons: [Button]
    let alerts: [Alert]
    let robotCheck: RobotCheck?
    let frameHosts: [String]
    let facts: Facts
    let readAt: Date

    /// Works the read out from what the page reported.
    init(signals: PayWayPageSignals, readAt: Date = Date()) {
        var facts = Facts.extract(from: signals.searchableText)
        let hasAnyForm = signals.hasDetailsForm || signals.hasConfirmForm || signals.hasHandoffForm
        // A form page can carry "declined" in its small print. A decline is only
        // a fact on a page the bank has answered on — one with no form left.
        if hasAnyForm { facts.declineReason = nil }

        self.step = Self.classify(signals, facts: facts)
        self.url = signals.url
        self.title = signals.title
        self.fields = Self.fields(from: signals.fields)
        self.buttons = signals.buttons
            .filter { $0.isVisible && !$0.label.isEmpty }
            .prefix(12)
            .map { Button(label: PayWayPageText.clipped($0.label, to: 40), isEnabled: $0.isEnabled) }
        self.alerts = signals.alerts
            .filter { !$0.text.isEmpty }
            .prefix(8)
            .map { alert -> Alert in
                let lowered = alert.text.lowercased()
                let isComplaint = alert.isStrong
                    || PayWayPageWords.complaint.contains(where: { lowered.contains($0) })
                return Alert(
                    text: PayWayPageText.clipped(PayWayPageText.maskingLongDigitRuns(alert.text), to: 200),
                    isComplaint: isComplaint
                )
            }
        self.robotCheck = signals.robot.map {
            RobotCheck(isVisible: $0.isVisible, kind: $0.kind, isAnswered: $0.isAnswered)
        }
        self.frameHosts = Array(signals.frameHosts.prefix(12))
        self.facts = facts
        self.readAt = readAt
    }

    /// Which step the page is on, from its structure first and its words last.
    static func classify(_ signals: PayWayPageSignals, facts: Facts) -> PayWayPageStep {
        if signals.hasHandoffForm { return .signInHandoff }
        if signals.hasConfirmForm { return .review }
        if signals.hasDetailsForm || signals.hasReferenceBox { return .detailsForm }
        // The review form by its address and its own button, should its id
        // ever change: still structure, not wording. The button has to be the
        // Confirm Payment button itself — a receipt page offering to print a
        // "confirmation" is not the review page.
        let hasConfirmButton = signals.buttons.contains { button in
            let label = button.label.lowercased().trimmingCharacters(in: .whitespaces)
            return button.isVisible && (label == "confirm" || label.contains("confirm payment"))
        }
        if signals.url.lowercased().contains("confirm-payment") && hasConfirmButton { return .review }

        let trimmed = signals.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if signals.appChildren == 0 && trimmed.isEmpty { return .blank }

        let typedBoxes = signals.fields.filter { $0.isVisible && $0.type != "radio" && $0.type != "checkbox" }
        if let robot = signals.robot, robot.isVisible, typedBoxes.isEmpty { return .robotCheck }

        // No form left on the page. After Confirm the only pages that look like
        // this are the receipt and the decline, and words decide which. A
        // refusal is looked for first: "your payment was unsuccessful" contains
        // a success word inside it, and a declined payment can still be
        // handed a receipt number — so a receipt number only counts once no
        // refusal is on the page.
        let lines = PayWayPageText.lines(signals.text)
        if PayWayPageText.firstLine(matching: PayWayPageWords.decline, in: lines) != nil { return .declined }
        if facts.receiptNumber != nil { return .receipt }
        if PayWayPageText.firstLine(matching: PayWayPageWords.success, in: lines) != nil { return .receipt }
        let whereabouts = (signals.url + " " + signals.title).lowercased()
        if whereabouts.contains("receipt") { return .receipt }
        return .other
    }

    private static func fields(from raw: [PayWayPageSignals.Field]) -> [Field] {
        var out: [Field] = []
        for field in raw where field.type != "hidden" {
            let kind = PayWayFormField.recognise(
                id: field.id,
                name: field.name,
                autocomplete: field.autocomplete,
                label: field.label
            )
            guard kind != nil || field.isVisible else { continue }
            let filled = !field.value.trimmingCharacters(in: .whitespaces).isEmpty
            out.append(
                Field(
                    kind: kind,
                    id: field.id.isEmpty ? field.name : field.id,
                    label: PayWayPageText.clipped(field.label, to: 40),
                    isFilled: filled,
                    maskedValue: kind.map { $0.masked(field.value) } ?? ""
                )
            )
            if out.count >= 20 { break }
        }
        return out
    }

    // MARK: Reading it back

    /// The Confirm button, when the page has one.
    var confirmButton: Button? {
        buttons.first { $0.label.lowercased().contains("confirm") }
    }

    /// The alerts that read as complaints.
    var complaints: [Alert] { alerts.filter(\.isComplaint) }

    /// The amount as a person reads it: "$100.00".
    var amountLabel: String? { facts.amount.map { "$\($0)" } }

    /// One line saying what the page shows, for the live pane.
    ///
    /// Examples: "Review page · $100.00 · ••••1234 · Confirm ready",
    /// "Details form · 7 of 7 boxes filled", "Receipt · number 123456".
    var summaryLine: String {
        var parts: [String] = [step.label]
        switch step {
        case .detailsForm:
            let known = fields.filter { $0.kind != nil }
            if !known.isEmpty {
                parts.append("\(known.filter(\.isFilled).count) of \(known.count) boxes filled")
            }
        case .review:
            if let amount = amountLabel { parts.append(amount) }
            if let last4 = facts.cardLastFour { parts.append("••••\(last4)") }
            if let reference = facts.reference { parts.append("ref \(reference)") }
            if let robot = robotCheck, robot.isVisible {
                parts.append(robot.isAnswered ? "Robot check answered" : "Robot check showing")
            } else if let confirm = confirmButton {
                parts.append(confirm.isEnabled ? "Confirm ready" : "Confirm disabled")
            }
        case .receipt:
            if let number = facts.receiptNumber { parts.append("number \(number)") }
            if let amount = amountLabel { parts.append(amount) }
        case .declined:
            if let reason = facts.declineReason { parts.append(PayWayPageText.clipped(reason, to: 60)) }
        case .robotCheck:
            if let robot = robotCheck {
                parts.append(robot.kind)
                if robot.isAnswered { parts.append("answered") }
            }
        case .signInHandoff, .blank:
            break
        case .other:
            if !title.isEmpty { parts.append(PayWayPageText.clipped(title, to: 40)) }
        }
        let complaintCount = complaints.count
        if complaintCount > 0 && step != .declined {
            parts.append("\(complaintCount) complaint\(complaintCount == 1 ? "" : "s")")
        }
        return parts.joined(separator: " · ")
    }

    /// The read as it goes into the copyable report.
    var reportLines: [String] {
        var lines: [String] = ["step: \(step.label)"]
        if !url.isEmpty { lines.append("address: \(url)") }
        if !title.isEmpty { lines.append("title: \(title)") }
        if !fields.isEmpty {
            let boxes = fields.map { field -> String in
                let name = field.kind?.label
                    ?? (field.label.isEmpty ? (field.id.isEmpty ? "unnamed box" : field.id) : field.label)
                let state = field.isFilled ? (field.maskedValue.isEmpty ? "filled" : field.maskedValue) : "empty"
                return "\(name): \(state)"
            }
            lines.append("boxes: " + boxes.joined(separator: " · "))
        }
        if !buttons.isEmpty {
            lines.append(
                "buttons: " + buttons.map { "\($0.label) (\($0.isEnabled ? "enabled" : "disabled"))" }.joined(separator: " · ")
            )
        }
        lines.append(
            alerts.isEmpty ? "alerts: none" : "alerts: " + alerts.map { "\"\($0.text)\"" }.joined(separator: " · ")
        )
        if let robot = robotCheck {
            let drawn = robot.isVisible ? "visible" : "present but not drawn"
            let answered = robot.isAnswered ? "answered" : "not answered"
            lines.append("robot check: \(robot.kind), \(drawn), \(answered)")
        } else {
            lines.append("robot check: none")
        }
        if !frameHosts.isEmpty { lines.append("frames: " + frameHosts.joined(separator: ", ")) }
        var factParts: [String] = []
        if let amount = amountLabel { factParts.append("amount \(amount)") }
        if let last4 = facts.cardLastFour { factParts.append("card ••••\(last4)") }
        if let reference = facts.reference { factParts.append("ref \(reference)") }
        if let number = facts.receiptNumber { factParts.append("receipt \(number)") }
        if let reason = facts.declineReason { factParts.append("decline \"\(reason)\"") }
        if !factParts.isEmpty { lines.append("facts: " + factParts.joined(separator: " · ")) }
        return lines
    }
}

// MARK: - Checking the review page

/// Whether the review page is the payment that was typed.
///
/// Read back before Confirm is pressed, because Confirm is the money boundary:
/// everything up to it can stop with nothing sent, and nothing after it can.
nonisolated struct PayWayReviewCheck: Sendable, Equatable {
    /// Ways the page differs from what was typed. Empty when it matches.
    let mismatches: [String]
    /// Worth saying, but not worth stopping for.
    let notes: [String]
    /// A complaint the page is showing, verbatim.
    let complaint: String?

    var passes: Bool { mismatches.isEmpty && complaint == nil }

    /// Why Confirm must not be pressed, in one sentence — or nil to go ahead.
    var stopReason: String? {
        if let complaint {
            return "PayWay would not accept the details on the review page: \(complaint). Nothing was sent."
        }
        guard !mismatches.isEmpty else { return nil }
        return "The review page did not read back as the payment that was typed — "
            + mismatches.joined(separator: "; ") + ". Nothing was sent."
    }

    /// Compares the page with the charge.
    ///
    /// - Parameters:
    ///   - read: the compact read of the page.
    ///   - text: the page's words and box contents, for the whole-word searches.
    ///   - charge: what was typed into the form.
    ///   - requireConfirmEnabled: false while a robot check is still waiting to
    ///     be answered, when a disabled Confirm is the page behaving correctly.
    ///     The check is run again, in full, before Confirm is ever pressed.
    ///   - ignoringRobotComplaints: true on a page handed to a person over its
    ///     robot check, where a complaint about that check is the thing they
    ///     are dealing with rather than a reason to stop.
    static func compare(
        read: PayWayPageRead,
        text: String,
        charge: PayWayCharge,
        requireConfirmEnabled: Bool = true,
        ignoringRobotComplaints: Bool = false
    ) -> PayWayReviewCheck {
        var mismatches: [String] = []
        var notes: [String] = []

        if read.step != .review {
            mismatches.append("the page is not on the review step (it reads as \(read.step.label.lowercased()))")
        }

        // The typed figure anywhere on the page is enough: a biller that adds
        // a surcharge prints the amount asked for and a total, and the amount
        // asked for is the one that has to match.
        let wanted = Double(charge.amount) ?? -1
        if PayWayPageText.amountAppears(charge.amount, in: text) {
            // Shown as typed.
        } else if let shown = read.facts.amount, let value = Double(shown) {
            if abs(value - wanted) > 0.005 {
                mismatches.append("the review page shows $\(shown) but $\(charge.amount) was typed")
            }
        } else {
            mismatches.append("the review page does not show the amount")
        }

        if !PayWayPageText.digitsAppear(charge.reference, in: text) {
            if let shown = read.facts.reference {
                mismatches.append("the review page shows reference \(shown) but \(charge.reference) was typed")
            } else {
                mismatches.append("the review page does not show the reference that was typed (\(charge.reference))")
            }
        }

        let lastFour = String(charge.cardNumber.filter(\.isNumber).suffix(4))
        if let shown = read.facts.cardLastFour {
            if shown != lastFour {
                mismatches.append("the review page shows a card ending \(shown) but the card typed ends \(lastFour)")
            }
        } else {
            notes.append(
                "The review page did not show the card's last four digits, so the card was checked on the details form only."
            )
        }

        if let confirm = read.confirmButton {
            if !confirm.isEnabled {
                if requireConfirmEnabled {
                    mismatches.append("the Confirm button is disabled")
                } else {
                    notes.append("Confirm is disabled until the robot check is answered — it will be checked again before it is pressed.")
                }
            }
        } else if requireConfirmEnabled {
            mismatches.append("no Confirm button is on the review page")
        } else {
            notes.append("No Confirm button is drawn yet — it will be looked for again before anything is pressed.")
        }

        let complaint = read.complaints.first { alert in
            guard ignoringRobotComplaints else { return true }
            let lowered = alert.text.lowercased()
            return !PayWayPageWords.robotCheck.contains(where: { lowered.contains($0) })
        }

        return PayWayReviewCheck(
            mismatches: mismatches,
            notes: notes,
            complaint: complaint?.text
        )
    }
}

// MARK: - What a fill answer means

/// Turns the page-side locator's answer for one box into a decision.
nonisolated enum PayWayFieldPolicy {
    /// Why the attempt must stop over this box, or nil when it was found acceptably.
    static func failure(for field: PayWayFormField, how: String) -> String? {
        guard how == "missing" || how.isEmpty else { return nil }
        if field.isStrict {
            return "The \(field.label) box could not be found where PayWay has always put it (\(field.exactSelector))."
        }
        return "The \(field.label) box could not be found, even by its label."
    }

    /// Worth saying when a box was found somewhere other than its usual place.
    static func note(for field: PayWayFormField, how: String) -> String? {
        guard how.hasPrefix("fallback") else { return nil }
        let by = how.split(separator: ":").last.map(String.init) ?? "another way"
        return "The \(field.label) box was not where PayWay usually puts it — found it by its \(by) instead."
    }

    /// True when the page is holding the value the box was given.
    ///
    /// Digits are compared as digits, so a page that regroups a card number or
    /// pads an amount is not mistaken for one that refused it.
    static func holds(_ field: PayWayFormField, pageValue: String?, charge: PayWayCharge) -> Bool {
        guard let pageValue else { return false }
        let digits = pageValue.filter(\.isNumber)
        switch field {
        case .reference:
            return digits == charge.reference
        case .amount:
            let shown = Double(pageValue.filter { $0.isNumber || $0 == "." }) ?? .nan
            let wanted = Double(charge.amount) ?? .nan
            return abs(shown - wanted) < 0.005
        case .cardholderName:
            return !pageValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .cardNumber:
            return digits == charge.cardNumber
        case .expiryMonth:
            return Int(digits) == Int(charge.expiryMonth)
        case .expiryYear:
            return String(digits.suffix(2)) == charge.expiryYear
        case .securityCode:
            return digits == charge.cvn
        }
    }
}
