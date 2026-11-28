import Foundation
import Observation

/// Tests the BoatFacts path one piece at a time, stopping well before the
/// point where money would move.
///
/// The same design the PayWay troubleshooter keeps, sized to a flow that has
/// exactly one page and one press: the address, the boxes, the fills, the
/// hull box, the located-but-never-pressed submit, and the wording reader —
/// each with its own verdict, so a "the report didn't buy" sends the repair
/// to one named piece instead of all of them.
///
/// Nothing here presses submit, so nothing here can buy a report. The only
/// thing the checks cannot prove — that a real payment completes — is what
/// "Run Test Check" on the BoatFacts results screen exists for.
@MainActor
@Observable
final class BoatFactsTroubleshooter {

    // MARK: - Steps

    nonisolated enum Step: String, CaseIterable, Sendable {
        /// The details page loads and classifies as the report form.
        case pageReachable
        /// The five payment boxes are present, visible and enabled.
        case paymentFieldsFound
        /// The page's own required extras fill: name, postcode, card type,
        /// name on card, terms.
        case detailFieldsFill
        /// The card boxes fill and read back what was written.
        case cardFieldsFill
        /// The hull box fills if it is on the page; absent is a pass — the
        /// address carries the hull number either way.
        case hullBoxOptional
        /// The verified submit wording is found. Never pressed.
        case submitLocated
        /// The verdict wording reader reads the form page as unread — no
        /// false verdict on a page that has not been paid on.
        case wordingReaderQuiet

        var title: String {
            switch self {
            case .pageReachable: "BoatFacts page opens"
            case .paymentFieldsFound: "Payment boxes present"
            case .detailFieldsFill: "Your Details fields fill"
            case .cardFieldsFill: "Card boxes fill and read back"
            case .hullBoxOptional: "Hull box (optional)"
            case .submitLocated: "Submit located, not pressed"
            case .wordingReaderQuiet: "Result reader stays quiet"
            }
        }

        /// What a failure here means for a real run.
        var meaning: String {
            switch self {
            case .pageReachable:
                "A run would record every card as failed with nothing sent."
            case .paymentFieldsFound:
                "A selector has drifted — the run records which field was missing."
            case .detailFieldsFill:
                "The page's own validation would refuse the form before any press."
            case .cardFieldsFill:
                "A run would stop here with nothing sent; the fill path itself is at fault."
            case .hullBoxOptional:
                "Rarely a problem — the hull number travels in the address."
            case .submitLocated:
                "A run would record the attempt as failed with nothing sent."
            case .wordingReaderQuiet:
                "The wording is reading verdicts off pages that have not been paid on — every result it reads is suspect until this is fixed."
            }
        }
    }

    /// One step's verdict.
    nonisolated struct Check: Identifiable, Sendable {
        let id = UUID()
        let step: Step
        nonisolated enum State: Sendable { case passed, failed, skipped }
        let state: State
        /// What was found, in the page's own words where there are any.
        let detail: String
        let milliseconds: Int
        let notes: [String]

        nonisolated var isPass: Bool { state == .passed }
        var tintLabel: String {
            switch state {
            case .passed: "PASS"
            case .failed: "FAIL"
            case .skipped: "SKIP"
            }
        }
    }

    // MARK: - State

    private(set) var checks: [Check] = []
    private(set) var isRunning = false
    private(set) var currentTitle: String?
    private(set) var didStop = false
    private(set) var lastRunAt: Date?
    /// Whether a real BoatFacts hull check has ever completed end to end on this device.
    private(set) var proof: BoatFactsCompletionProof = .current()
    /// Everything the run said, in order, timed from its own start — the same
    /// unmerged trace the PayWay troubleshooter keeps beside its checks.
    private(set) var trace: [WayTraceLine] = []

    private var task: Task<Void, Never>?
    private var session: PPSRWebSession?
    private var traceClock = Stopwatch()
    private static let traceLimit = 300

    private func traceLine(_ level: WayTraceLine.Level, _ text: String) {
        guard trace.count < Self.traceLimit else { return }
        trace.append(WayTraceLine(atMs: traceClock.elapsedMs, level: level, text: text))
    }

    /// Re-reads completion proof from `BoatFactsRecordStore` after a proving check finishes.
    func refreshProof() {
        proof = .current()
    }

    // MARK: - Reading

    var plannedCount: Int { Step.allCases.count }

    var passedCount: Int { checks.filter(\.isPass).count }
    var failedCount: Int { checks.count - passedCount - checks.filter({ $0.state == .skipped }).count }
    var skippedCount: Int { checks.filter { $0.state == .skipped }.count }

    var headline: String {
        if isRunning { return "Checking · \(checks.count) of \(plannedCount)" }
        if didStop && checks.isEmpty { return "Stopped before anything was tested" }
        guard !checks.isEmpty else { return "Ready to check" }
        if failedCount > 0 { return "\(failedCount) of \(plannedCount) checks failed" }
        if didStop { return "Stopped after \(checks.count - skippedCount) of \(plannedCount) checks" }
        if skippedCount > 0 { return "\(passedCount) passed, \(skippedCount) not reached" }
        return "All \(passedCount) checks passed"
    }

    /// The first thing that went wrong — the only one worth leading on.
    var firstProblem: Check? {
        checks.first { $0.state == .failed }
    }

    var summary: String {
        if isRunning { return currentTitle ?? "Starting…" }
        guard !checks.isEmpty else {
            return "Tests the hull-report path one piece at a time — the page, the boxes, the fills, the submit wording and the verdict reader. Nothing is pressed, so nothing is charged."
        }
        if let problem = firstProblem {
            return "The first thing that went wrong was \"\(problem.step.title)\". \(problem.step.meaning)"
        }
        if didStop {
            return "The run was stopped early. What passed was proven before the stop; everything else was never tested."
        }
        if proof.isProven {
            return "Every piece answered, and a real BoatFacts check has completed on this device."
        }
        return "Every piece answered. The press was never sent, so select a card below to prove a real $15.00 check completes end to end."
    }

    // MARK: - Running

    /// Runs the checks, in order, on one session. Safe to call while one is
    /// going: the previous run is abandoned first.
    func run() {
        task?.cancel()
        detachSession()
        proof = .current()

        checks = []
        currentTitle = nil
        didStop = false
        isRunning = true
        lastRunAt = nil
        trace = []
        traceClock = Stopwatch()
        traceLine(.phase, "Run started — every fill uses diagnostic values, and no submit is ever pressed. Nothing here can buy a report.")

        task = Task { [weak self] in
            guard let self else { return }
            await self.runChecks()
            if Task.isCancelled { return }
            self.isRunning = false
            self.currentTitle = nil
            self.lastRunAt = Date()
            self.traceLine(.phase, "Run finished — \(self.passedCount) of \(Self.Step.allCases.count) checks passed")
        }
    }

    func stop() {
        guard isRunning else { return }
        task?.cancel()
        task = nil
        detachSession()
        isRunning = false
        currentTitle = nil
        didStop = true
        traceLine(.warning, "Stopped by the user — everything untested is marked skipped")
        for step in Step.allCases where !checks.contains(where: { $0.step == step }) {
            checks.append(
                Check(step: step, state: .skipped,
                      detail: "The run was stopped before this was tested.", milliseconds: 0, notes: [])
            )
        }
        lastRunAt = Date()
    }

    /// Tears the page session down and forgets it, so a check landing after a
    /// stop cannot touch a dead WebView.
    private func detachSession() {
        session?.tearDown()
        session = nil
    }

    private func absorb(_ check: Check) {
        checks.removeAll { $0.step == check.step }
        checks.append(check)
    }

    private func makeSession() -> PPSRWebSession {
        let session = PPSRWebSession()
        session.label = "boatfacts troubleshoot"
        session.requiredFieldCount = 5
        session.submitExactPhrases = BoatFactsRunner.submitPhrases
        session.submitPartialPairs = BoatFactsRunner.submitPartialPairs
        session.pressMainFormSubmitAsFallback = true
        session.outcomePhrasesJSArray = BoatFactsWording.outcomePhrasesJSArray
        session.verdictWord = nil
        return session
    }

    /// The diagnostic values the fills use. The card number is the classic
    /// Luhn-valid Visa test number — no bank sees it, because the submit is
    /// never pressed.
    private static let diagnosticEmail = "troubleshoot@example.com"
    private static let diagnosticCardNumber = "4111111111111111"
    private static let diagnosticExpiryMonth = "12"
    private static let diagnosticExpiryYear = "29"
    private static let diagnosticCVV = "123"

    private func runChecks() async {
        // MARK: 1 — the page opens

        let hin = AUHIN.randomValid()
        currentTitle = Step.pageReachable.title
        traceLine(.phase, "Opening BoatFacts for \(hin) — diagnostic run, no press")
        let pageSession = makeSession()
        session = pageSession
        guard let url = BoatFactsRunner.detailsURL(for: hin) else {
            absorb(Check(step: .pageReachable, state: .failed,
                         detail: "The BoatFacts address could not be built.", milliseconds: 0, notes: []))
            markRemainingSkipped(after: .pageReachable)
            return
        }
        pageSession.targetURL = url
        let identity = BrowserIdentitySettings.shared.claimForReport()
        pageSession.adoptIdentity(identity)
        await pageSession.adoptProtection(TrackingProtectionSettings.shared.level)
        traceLine(.note, "Browser identity: \(identity.label) · tracking protection: \(pageSession.trackingLevel.displayName)")
        await pageSession.runDoHPreflightIfNeeded { [weak self] note, level in
            self?.traceLine(level == .warning ? .warning : .note, note)
        }
        let loadStart = traceClock.elapsedMs
        var load: LoadOutcome = .failed
        var classification = PageClassification(category: .unknown, reason: "The page was never loaded")
        for attempt in 1...2 {
            if Task.isCancelled { return }
            await pageSession.adoptProtection(TrackingProtectionSettings.shared.level)
            await pageSession.setUp()
            load = await pageSession.loadPage(timeout: 30)
            if let stamp = pageSession.lastRouteStamp, !stamp.isPreferred {
                traceLine(.warning, "Fallback route used: \(stamp.mode.displayName) unavailable")
            }
            classification = await pageSession.classifyCurrentPage(allowResult: false)
            if case .loaded = load,
               classification.category == .formPage
                || classification.category == .challengeRequired
                || classification.category == .consentRequired {
                break
            }
            if attempt == 1 {
                let shieldSettings = TrackingProtectionSettings.shared
                let priorShield = shieldSettings.level.displayName
                if shieldSettings.dropBackFromMaximumIfNeeded() {
                    traceLine(.warning, "Tracking protection stepped down from \(priorShield) to \(shieldSettings.level.displayName) before retry")
                }
                pageSession.tearDown()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        let openMs = Int(traceClock.elapsedMs - loadStart)
        switch load {
        case .loaded where classification.category == .formPage:
            absorb(Check(step: .pageReachable, state: .passed,
                         detail: "The report form is up.", milliseconds: openMs, notes: []))
            traceLine(.note, "PASS The report form is up")
        case .loaded where classification.category == .challengeRequired || classification.category == .consentRequired:
            absorb(Check(step: .pageReachable, state: .failed,
                         detail: "The page answers with a security check, not a form. A run hands it to you to tap; a troubleshoot cannot.", milliseconds: openMs, notes: [
                            "Answer the check in a real run, then run this again.",
                         ]))
            traceLine(.failure, "FAIL Security check on the door — \(classification.reason)")
            markRemainingSkipped(after: .pageReachable)
            return
        default:
            absorb(Check(step: .pageReachable, state: .failed,
                         detail: "The page did not produce the report form — \(classification.reason).", milliseconds: openMs, notes: [
                            "A run would record every card as failed with nothing sent.",
                         ]))
            traceLine(.failure, "FAIL Page did not produce the form — \(classification.reason)")
            markRemainingSkipped(after: .pageReachable)
            return
        }

        // MARK: 2 — the payment boxes are present

        currentTitle = Step.paymentFieldsFound.title
        let findStart = traceClock.elapsedMs
        let found = await pageSession.verifyFieldsExist()
        let findMs = Int(traceClock.elapsedMs - findStart)
        let paymentFields: [FormField] = [.email, .cardNumber, .cvv, .expMonth, .expYear]
        let paymentMissing = found.missing.filter { name in
            paymentFields.contains { $0.rawValue == name }
        }
        if !found.didAnswer {
            absorb(Check(step: .paymentFieldsFound, state: .failed,
                         detail: "The page could not be asked about its fields.", milliseconds: findMs, notes: []))
            traceLine(.failure, "FAIL The page could not be asked about its fields")
            markRemainingSkipped(after: .paymentFieldsFound)
            return
        }
        if paymentMissing.isEmpty {
            let names = paymentFields.map { $0.rawValue }.joined(separator: ", ")
            let matched = found.details
                .filter { key, _ in paymentFields.contains { $0.rawValue == key } }
                .values
                .sorted()
                .joined(separator: ", ")
            absorb(Check(step: .paymentFieldsFound, state: .passed,
                         detail: "All five payment boxes found.", milliseconds: findMs,
                         notes: matched.isEmpty ? [] : ["located: \(matched)"]))
            traceLine(.note, "PASS Payment boxes found (\(names))")
        } else {
            absorb(Check(step: .paymentFieldsFound, state: .failed,
                         detail: "Missing payment boxes: \(paymentMissing.joined(separator: ", ")).", milliseconds: findMs, notes: [
                            "A run records which field was missing and stops before sending anything.",
                         ]))
            traceLine(.failure, "FAIL Missing payment boxes: \(paymentMissing.joined(separator: ", "))")
            markRemainingSkipped(after: .paymentFieldsFound)
            return
        }

        // MARK: 3 — the page's own extras fill

        currentTitle = Step.detailFieldsFill.title
        let extras: [(label: String, id: String, kind: PPSRWebSession.ExtraFieldKind, value: String)] = [
            ("first name", "Name", .text, BoatFactsRunner.firstName),
            ("postcode", "PostCode", .text, BoatFactsRunner.postcode),
            ("card type", "CardType", .select, BoatFactsRunner.cardTypeValue(for: .visa)),
            ("name on card", "NameOnCard", .text, BoatFactsRunner.fallbackCardholderName),
            ("terms agreement", "AcceptsTerms", .checkbox, ""),
        ]
        let extrasStart = traceClock.elapsedMs
        for extra in extras {
            let result = await pageSession.fillExtraFieldWithRetry(id: extra.id, value: extra.value, kind: extra.kind) { [weak self] attempt, retryResult in
                self?.traceLine(.warning, "Retry \(extra.label) (\(extra.id)) attempt \(attempt)/3: \(Self.fillLine(retryResult))")
            }
            traceLine(Self.traceLevel(for: result), "Fill \(extra.label) (\(extra.id)): \(Self.fillLine(result))")
            if result != .verified {
                let ms = Int(traceClock.elapsedMs - extrasStart)
                absorb(Check(step: .detailFieldsFill, state: .failed,
                             detail: "The \(extra.label) field did not take its value — \(Self.fillLine(result)).", milliseconds: ms, notes: [
                                "The page's own validation would refuse the form before any press.",
                             ]))
                markRemainingSkipped(after: .detailFieldsFill)
                return
            }
        }
        let extraRecheck = await pageSession.verifyExtraFields(
            intended: extras.map { (id: $0.id, value: $0.value, kind: $0.kind) }
        )
        let unsettledExtras = extras.filter { item in
            let state = extraRecheck[item.id] ?? .missing
            return state == .missing || state == .disabled || state == .mismatch
        }
        if !unsettledExtras.isEmpty {
            let names = unsettledExtras.map(\.label).joined(separator: ", ")
            absorb(Check(step: .detailFieldsFill, state: .failed,
                         detail: "Your Details fields changed on read-back: \(names).", milliseconds: Int(traceClock.elapsedMs - extrasStart), notes: [
                            "A real run refuses to submit whenever an extra field fails pre-submit read-back.",
                         ]))
            traceLine(.failure, "FAIL Extra fields read-back mismatch: \(names)")
            markRemainingSkipped(after: .detailFieldsFill)
            return
        }
        absorb(Check(step: .detailFieldsFill, state: .passed,
                     detail: "All five Your Details fields took their values and verified on read-back.", milliseconds: Int(traceClock.elapsedMs - extrasStart), notes: []))

        // MARK: 4 — the card boxes fill and read back

        currentTitle = Step.cardFieldsFill.title
        let cardStart = traceClock.elapsedMs
        let values: [(FormField, String)] = [
            (.email, BoatFactsRunner.sanitizedEmail(Self.diagnosticEmail)),
            (.cardNumber, Self.diagnosticCardNumber),
            (.expMonth, Self.diagnosticExpiryMonth),
            (.expYear, Self.diagnosticExpiryYear),
            (.cvv, Self.diagnosticCVV),
        ]
        var intended: [FormField: String] = [:]
        for (field, value) in values {
            let result = await pageSession.fillWithRetry(field, value: value) { [weak self] attempt, retryResult in
                self?.traceLine(.warning, "Retry \(field.displayName) attempt \(attempt)/3: \(Self.fillLine(retryResult))")
            }
            traceLine(Self.traceLevel(for: result), "Fill \(field.displayName): \(Self.fillLine(result))")
            if result != .verified {
                absorb(Check(step: .cardFieldsFill, state: .failed,
                             detail: "The \(field.displayName) field did not take its value — \(Self.fillLine(result)).", milliseconds: Int(traceClock.elapsedMs - cardStart), notes: [
                                "The values are diagnostic — the classic Luhn-valid test Visa, never a real card — and the submit is never pressed.",
                             ]))
                markRemainingSkipped(after: .cardFieldsFill)
                return
            }
            intended[field] = value
        }
        let recheck = await pageSession.verifyFilledValues(intended: intended)
        let unsettled = recheck.filter { (key, check) in
            guard intended[key] != nil else { return false }
            return check == .missing || check == .disabled || check == .mismatch
        }
        if unsettled.isEmpty {
            absorb(Check(step: .cardFieldsFill, state: .passed,
                         detail: "Every box read back what was written.", milliseconds: Int(traceClock.elapsedMs - cardStart), notes: [
                            "Diagnostic values only — the submit was never pressed, so nothing was sent anywhere.",
                         ]))
        } else {
            let names = unsettled.map(\.key.displayName).joined(separator: ", ")
            absorb(Check(step: .cardFieldsFill, state: .failed,
                         detail: "These boxes did not read back what was written: \(names).", milliseconds: Int(traceClock.elapsedMs - cardStart), notes: []))
            traceLine(.failure, "FAIL Read-back mismatch: \(names)")
            markRemainingSkipped(after: .cardFieldsFill)
            return
        }

        // MARK: 5 — the hull box, tolerantly

        currentTitle = Step.hullBoxOptional.title
        let hullStart = traceClock.elapsedMs
        let hullFill = await pageSession.fill(.vin, value: hin)
        traceLine(Self.traceLevel(for: hullFill), "Fill hull number (optional box): \(Self.fillLine(hullFill))")
        switch hullFill {
        case .verified:
            absorb(Check(step: .hullBoxOptional, state: .passed,
                         detail: "The hull box is on the page and took the number.", milliseconds: Int(traceClock.elapsedMs - hullStart), notes: []))
        case .notFound:
            absorb(Check(step: .hullBoxOptional, state: .passed,
                         detail: "No hull box on the page — the address carries the hull number either way.", milliseconds: Int(traceClock.elapsedMs - hullStart), notes: []))
        default:
            absorb(Check(step: .hullBoxOptional, state: .failed,
                         detail: "The hull box could not be asked — \(Self.fillLine(hullFill)).", milliseconds: Int(traceClock.elapsedMs - hullStart), notes: []))
            markRemainingSkipped(after: .hullBoxOptional)
            return
        }

        // MARK: 6 — the submit wording, located and never pressed

        currentTitle = Step.submitLocated.title
        let locateStart = traceClock.elapsedMs
        let method = await pageSession.locateSubmitElement()
        let locateMs = Int(traceClock.elapsedMs - locateStart)
        if let method {
            absorb(Check(step: .submitLocated, state: .passed,
                         detail: "The submit wording matches — a press would use \"\(method)\". It was not pressed.", milliseconds: locateMs, notes: []))
            traceLine(.note, "PASS Submit located via \(method) — not pressed")
        } else {
            absorb(Check(step: .submitLocated, state: .failed,
                         detail: "No submit matched the verified wording, and the main-form fallback found nothing either.", milliseconds: locateMs, notes: [
                            "A run would record the attempt as failed with nothing sent.",
                         ]))
            traceLine(.failure, "FAIL No submit located")
            markRemainingSkipped(after: .submitLocated)
            return
        }

        // MARK: 7 — the wording reader stays quiet on a form page

        currentTitle = Step.wordingReaderQuiet.title
        let readStart = traceClock.elapsedMs
        let statements = await pageSession.outcomeStatements()
        let reading = BoatFactsWording.read(statements: statements)
        let readMs = Int(traceClock.elapsedMs - readStart)
        if reading.verdict == .unread {
            absorb(Check(step: .wordingReaderQuiet, state: .passed,
                         detail: "The result reader reads this unpaid page as unread, as it should.", milliseconds: readMs, notes: [
                            "A false verdict here would mislabel real results.",
                         ]))
        } else {
            absorb(Check(step: .wordingReaderQuiet, state: .failed,
                         detail: "The result reader read a verdict (\"\(reading.phrase ?? "")\") off a page that was never paid on.", milliseconds: readMs, notes: [
                            "The phrase \"\(reading.phrase ?? "")\" appears in the form page's own statements — it is too loose to trust.",
                         ]))
            traceLine(.failure, "FAIL Reader matched \"\(reading.phrase ?? "")\" on an unpaid page")
        }
    }

    /// Every step after the one that failed is skipped, not silently absent.
    private func markRemainingSkipped(after step: Step) {
        guard let index = Step.allCases.firstIndex(of: step) else { return }
        for later in Step.allCases where Step.allCases.firstIndex(of: later)! > index {
            guard !checks.contains(where: { $0.step == later }) else { continue }
            checks.append(
                Check(step: later, state: .skipped,
                      detail: "Not reached — an earlier step failed.", milliseconds: 0, notes: [])
            )
        }
        detachSession()
    }

    // MARK: - Trace wording

    nonisolated private static func traceLevel(for result: FillResult) -> WayTraceLine.Level {
        switch result {
        case .verified: .note
        case .failed: .warning
        case .notFound, .rejected: .failure
        }
    }

    nonisolated private static func fillLine(_ result: FillResult) -> String {
        switch result {
        case .verified: "verified"
        case .notFound: "field not found"
        case .rejected: "value refused"
        case .failed(let why): "could not be reached (\\(why))"
        }
    }

    // MARK: - Report

    /// The whole check, in prose, for the export.
    func reportText() -> String {
        var lines: [String] = []
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"

        lines.append("BOATFACTS TROUBLESHOOT REPORT")
        lines.append("Generated: \\(stamp.string(from: Date()))")
        lines.append("Outcome: \\(headline)")
        lines.append("")
        lines.append("Nothing in this diagnostic pressed submit, so nothing was charged by these 7 checks.")
        lines.append("")

        lines.append("=== END-TO-END COMPLETION PROOF ===")
        for proofLine in proof.reportLines {
            lines.append(proofLine)
        }
        lines.append("")

        lines.append("=== CHECKS (in order) ===")
        for check in Step.allCases {
            guard let found = checks.first(where: { $0.step == check }) else {
                lines.append("[SKIP] \\(check.title) — never tested")
                continue
            }
            lines.append("[\\(found.tintLabel)] \\(found.step.title) (\\(found.milliseconds)ms)")
            lines.append("        \\(found.detail)")
            for note in found.notes {
                lines.append("        \\(note)")
            }
        }
        lines.append("")

        lines.append("=== TRACE ===")
        if trace.isEmpty {
            lines.append("(no trace)")
        }
        for line in trace {
            lines.append(line.reportLine)
        }
        lines.append("")
        return lines.joined(separator: "\\n")
    }

    var reportFileName: String {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        return "boatfacts-troubleshoot-\\(stamp.string(from: Date()))"
    }
}
