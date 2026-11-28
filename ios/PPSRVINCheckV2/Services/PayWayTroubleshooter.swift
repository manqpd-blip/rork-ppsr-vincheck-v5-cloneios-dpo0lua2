import Foundation
import Observation
import UIKit

/// Whether the off-route comparison can be made, and why not when it cannot.
///
/// Modelled rather than reduced to a Bool because every branch has to be said
/// out loud in the report. "The comparison was not run" is useless; "Mullvad is
/// a system-wide tunnel, so nothing inside the app can leave it" is a finding.
nonisolated enum PayWayComparison: Equatable, Sendable {
    case notNeeded
    /// The route already is the phone's own network, so there are not two
    /// things to compare.
    case pointless(reason: String)
    /// The app cannot leave this route from inside itself.
    case impossible(reason: String)
    /// Strict forbids traffic on the phone's own network, and quietly breaking
    /// that promise for a diagnostic would be worse than not answering.
    case refusedByStrict
    /// It was started and then stopped before it could answer.
    ///
    /// Its own case rather than falling back to "available": a comparison that
    /// was interrupted produced no answer, and a report claiming one was made
    /// would send a repair looking for a result that does not exist.
    case stopped
    case available

    var isAvailable: Bool { self == .available }

    /// Whether the user can still ask for this comparison by hand.
    var canBeForced: Bool { self == .refusedByStrict || self == .stopped }
}

/// Drives the payment-path checks and holds what they found.
///
/// Thin on purpose: the checks themselves live on `PayWayDirectSession`, so
/// they run through exactly the same session, headers and parsing a real
/// payment uses. This owns the running of them — two passes, the off-route
/// comparison, the history — and the shape of the report.
@MainActor
@Observable
final class PayWayTroubleshooter {

    /// How many times the whole sequence is run.
    ///
    /// Two, so an intermittent fault can be told from a broken one. One pass
    /// can never distinguish them, and they are different repairs.
    static let plannedPasses = 2

    private(set) var checks: [PayWayCheck] = []
    private(set) var isRunning: Bool = false
    private(set) var currentTitle: String?
    private(set) var lastRunAt: Date?
    /// True when the user stopped a run before it finished, so the screen and
    /// the report can say "stopped" instead of overclaiming a clean result.
    private(set) var didStop: Bool = false
    /// The identity each pass presented, in pass order.
    private(set) var identities: [String] = []
    /// Which pass is running, for the header.
    private(set) var currentPass: Int = 0
    /// True while the off-route comparison is running.
    private(set) var isComparing: Bool = false
    /// Why the comparison did or did not happen.
    private(set) var comparison: PayWayComparison = .notNeeded
    /// The identity the off-route comparison presented, when one ran.
    private(set) var comparisonIdentity: String?
    /// The runs on file, newest first.
    private(set) var history: [PayWayTroubleshootRun] = []
    /// The finished run, once there is one.
    private(set) var lastRun: PayWayTroubleshootRun?

    /// Everything the run said, in order, timed from its own start.
    ///
    /// The checks say what was proven; this says what was happening. The
    /// difference matters most in the case the checks handle worst: a step that
    /// passed slowly, or a pass that behaved differently from the one before it
    /// for a reason no single check owns. A merged result cannot show that — by
    /// design, since merging is what makes two passes into one answer — so the
    /// unmerged sequence is kept alongside it.
    private(set) var trace: [WayTraceLine] = []

    /// Where the trace clock starts. Every line is relative to this, so two
    /// runs can be read against each other directly.
    private var traceClock = Stopwatch()

    /// How many lines the trace may hold.
    ///
    /// Two passes of the call-making checks plus an off-route comparison is
    /// well under this; the cap exists so a session that somehow loops cannot
    /// grow the screen and the report without bound.
    private static let traceLimit = 400

    private func traceLine(_ level: WayTraceLine.Level, _ text: String) {
        guard trace.count < Self.traceLimit else { return }
        trace.append(WayTraceLine(atMs: traceClock.elapsedMs, level: level, text: text))
    }

    private var task: Task<Void, Never>?
    private var session: PayWayDirectSession?
    /// The merged result for each step, keyed so a second pass can be folded
    /// into the first as it arrives rather than after everything.
    private var byStep: [PayWayCheckStep: PayWayCheck] = [:]
    private var receivedCount = 0
    private var startedAt: Date?
    /// Counts runs, so each one presents a different identity from the payment
    /// shortlist. A diagnostic is otherwise the most repeated visitor the
    /// payment endpoint ever sees, under one unchanging fingerprint.
    private var runCount = 0

    init() {
        history = PayWayTroubleshootHistory.load()
        lastRun = history.first
    }

    // MARK: - Tallies

    var plannedCount: Int { PayWayCheckStep.allCases.count }
    var completedCount: Int { checks.count }

    /// How many checks each pass actually produces.
    ///
    /// Not every step is one of them: the completion check is answered once,
    /// from the payment history, after both passes. Counting it per pass would
    /// leave the bar permanently short of the end.
    private var checksPerPass: Int {
        PayWayCheckStep.allCases.filter { !$0.isAnsweredFromHistory }.count
    }

    var progress: Double {
        let total = checksPerPass * Self.plannedPasses
            + PayWayCheckStep.allCases.filter(\.isAnsweredFromHistory).count
        guard total > 0 else { return 0 }
        return min(1, Double(receivedCount) / Double(total))
    }

    var passedCount: Int { checks.filter { $0.state.isPass }.count }
    var failedCount: Int { checks.filter { $0.state.isFailure }.count }
    var skippedCount: Int { checks.filter { $0.state.isSkip }.count }
    var unreliableCount: Int { checks.filter { $0.state.isUnreliable }.count }
    var unprovenCount: Int { checks.filter { $0.state.isUnproven }.count }
    var changedCount: Int { checks.filter { $0.change != nil }.count }

    /// Whether a payment has ever actually completed on this device.
    ///
    /// Read live rather than only during a run, so the screen can offer to
    /// prove it before anything has been run at all.
    private(set) var proof: WayCompletionProof = .current()

    /// Re-reads the payment history. Called when a proving payment lands.
    func refreshProof() {
        proof = .current()
        guard byStep[.completionProven] != nil else { return }
        byStep[.completionProven] = Self.completionCheck(proof: proof, pass: max(1, currentPass))
        rebuild()
    }

    /// The first thing that went wrong, which is the only one worth leading on:
    /// everything after it is unproven rather than broken.
    var firstProblem: PayWayCheck? {
        checks.first { $0.state.isFailure } ?? checks.first { $0.state.isUnreliable }
    }

    var headline: String {
        if isComparing { return "Comparing off the route" }
        if isRunning {
            return "Pass \(max(1, currentPass)) of \(Self.plannedPasses) · \(completedCount) of \(plannedCount)"
        }
        if didStop && checks.isEmpty { return "Stopped before anything was tested" }
        guard !checks.isEmpty else { return "Ready to check" }
        if failedCount > 0 {
            return "\(failedCount) of \(plannedCount) checks failed"
        }
        if unreliableCount > 0 {
            return "\(unreliableCount) of \(plannedCount) answered differently each pass"
        }
        if didStop {
            return "Stopped after \(completedCount) of \(plannedCount) checks"
        }
        if skippedCount > 0 {
            return "\(passedCount) passed, \(skippedCount) not reached"
        }
        // Never "all checks passed" while something is unproven. That wording
        // is what claimed a working payment path on a device that had never
        // completed a payment.
        if unprovenCount > 0 {
            return "\(passedCount) proven, \(unprovenCount) unproven"
        }
        return "All \(passedCount) checks passed"
    }

    var summary: String {
        if isComparing {
            return "Running the failed steps again on the phone's own network, to see whether the route or the biller is at fault."
        }
        if isRunning { return currentTitle ?? "Starting…" }

        if let problem = firstProblem {
            var lines = ["The first thing that went wrong was \"\(problem.title)\"."]
            if let suspect = problem.suspect {
                lines.append("Suspect: \(suspect.label).")
            }
            if let change = problem.change, change.isRegression {
                lines.append(change.line)
            }
            if let bypass = problem.bypass, bypass.verdict != .notRun {
                lines.append(bypass.line)
            }
            return lines.joined(separator: " ")
        }

        if didStop && !checks.isEmpty {
            return "The run was stopped early. What passed was proven before the stop; everything else was never tested."
        }
        guard !checks.isEmpty else {
            return "Tests the payment path one piece at a time, twice, and stops before the point where money would move."
        }
        // Deliberately precise about where the checks stop. The old wording
        // claimed the path was proven "up to and including the confirmation
        // step" and then admitted, one line later, that the confirmation is
        // never called — the two cannot both be true.
        if unprovenCount > 0 {
            return "Every piece answered on both passes, up to the review step — the confirmation call is never made here, so none of it proves a payment can finish. \(proof.line)"
        }
        return "Every piece answered on both passes, up to the review step. \(proof.line)"
    }

    // MARK: - Running

    /// Runs the checks. Safe to call while one is going: the previous run is
    /// abandoned first.
    func run() {
        task?.cancel()
        detachSession()

        checks = []
        byStep = [:]
        receivedCount = 0
        currentTitle = nil
        currentPass = 0
        didStop = false
        isRunning = true
        isComparing = false
        comparison = .notNeeded
        comparisonIdentity = nil
        identities = []
        lastRun = nil
        filedRunID = nil
        startedAt = Date()
        trace = []
        traceClock = Stopwatch()
        traceLine(
            .phase,
            "Run started — \(Self.plannedPasses) passes, stopping before the confirmation call. "
                + "That means these passes cannot prove a payment completes; the last check answers that from the payment history."
        )

        task = Task { [weak self] in
            guard let self else { return }
            await self.runPasses()
        }
    }

    func stop() {
        guard isRunning || isComparing else { return }
        task?.cancel()
        task = nil
        detachSession()
        isRunning = false
        isComparing = false
        currentTitle = nil
        didStop = true
        traceLine(.warning, "Stopped by the user — everything untested is marked skipped")
        proof = .current()
        markUntestedAsStopped()
        finish()
    }

    /// Says so, on every step that never produced a result.
    ///
    /// The session marks its own remaining steps skipped, but it does that
    /// through a callback this controller has already detached — by design, so
    /// a check landing after a stop cannot appear as though it had been part of
    /// the run. Without this the export would simply be missing most of its
    /// steps, with nothing saying why.
    private func markUntestedAsStopped() {
        for step in PayWayCheckStep.allCases where byStep[step] == nil {
            // The completion check is answered from the payment history, not
            // by calling the biller, so stopping the run does not prevent it
            // being answered. Marking it skipped would hide the one finding
            // that survives a stop.
            if step.isAnsweredFromHistory {
                byStep[step] = Self.completionCheck(proof: proof, pass: max(1, currentPass))
                continue
            }
            byStep[step] = PayWayCheck(
                step: step,
                state: .skipped,
                detail: "The run was stopped before this was tested.",
                milliseconds: 0,
                pass: max(1, currentPass)
            )
        }
        rebuild()
    }

    /// Whether a payment has ever completed, as a check.
    ///
    /// Answered from the payment records rather than by making a call: the only
    /// thing that can prove a payment completes is a payment that completed,
    /// and this check exists precisely because no amount of probing short of
    /// the money boundary can stand in for one.
    nonisolated static func completionCheck(proof: WayCompletionProof, pass: Int) -> PayWayCheck {
        var notes = [
            "a definite answer means paid or declined — a decline proves the path as well as a receipt does",
            "payments with a definite answer: \(proof.definiteCount) of \(proof.attemptCount)",
        ]
        if proof.unclearCount > 0 {
            notes.append("payments that went unclear: \(proof.unclearCount)")
        }
        if let reference = proof.reference {
            notes.append("proving payment reference: \(reference)")
        }
        if let amount = proof.amount {
            notes.append("amount: $\(amount)")
        }
        if let route = proof.route {
            notes.append("route: \(route.label)")
        }
        if proof.wasDeliberate {
            notes.append("made by Prove It For Real rather than by an ordinary run")
        }
        if let days = proof.daysSinceProof, days > 30 {
            notes.append("the proof is \(days) days old, so it says what worked then rather than what works now")
        }
        if !proof.isProven {
            notes.append(
                "every check above this one stops before the confirmation call, so none of them can stand in for this"
            )
            notes.append(
                "Prove It For Real on this screen puts one genuine payment through the same path a run uses"
            )
        }
        return PayWayCheck(
            step: .completionProven,
            state: proof.isProven ? .passed : .unproven,
            detail: proof.line,
            milliseconds: 0,
            errorName: proof.isProven ? nil : "completionNeverProven",
            notes: notes,
            exchanges: [],
            pass: pass
        )
    }

    /// Runs the off-route comparison the user was asked about, after Strict
    /// refused it on their behalf.
    func runComparisonAnyway() {
        guard !isRunning, !isComparing, comparison.canBeForced else { return }
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            await self.compareOffRoute(force: true)
            // Filed either way. Being stopped part-way through changes what
            // the run says about itself, and the copy on file has to say the
            // same thing as the screen — `finish` updates the existing entry
            // rather than adding a second one.
            self.finish()
        }
    }

    /// Whether this run is already on file, and under which identifier.
    ///
    /// The run is filed as soon as the passes end, and can then *gain* its
    /// off-route comparison afterwards. Without this the second filing would
    /// add a duplicate run to the history and re-judge every change badge
    /// against a copy of this very run — which always agrees with itself, so
    /// every "this was passing yesterday" would be silently erased.
    private var filedRunID: String?

    private func runPasses() async {
        for pass in 1...Self.plannedPasses {
            if Task.isCancelled { break }
            currentPass = pass
            await runOnePass(pass)
            if Task.isCancelled { break }
        }

        guard !Task.isCancelled else { return }

        // The one check no call can answer, read once the calls are done.
        proof = .current()
        absorb(Self.completionCheck(proof: proof, pass: max(1, currentPass)))
        traceLine(proof.isProven ? .note : .warning, "  \(proof.isProven ? "PASS" : "????") A payment has actually completed — \(proof.line)")

        isRunning = false
        currentTitle = nil

        await compareOffRoute(force: false)

        // Filed whether or not the comparison finished. A comparison stopped
        // part-way changes what the run says about itself, and the copy on
        // file has to say the same thing as the screen.
        finish()
    }

    private func runOnePass(_ pass: Int) async {
        runCount += 1
        let session = PayWayDirectSession(attempt: runCount)
        identities.append(session.identityLabel)
        traceLine(.phase, "Pass \(pass) of \(Self.plannedPasses), as \(session.identityLabel)")
        session.onPhase = { [weak self] phase in
            self?.currentTitle = phase.isEmpty ? nil : phase
            guard !phase.isEmpty else { return }
            self?.traceLine(.phase, "  \(phase)")
        }
        session.onNote = { [weak self] note in
            self?.traceLine(.note, "  \(note)")
        }
        session.onCheck = { [weak self] check in
            self?.recordInTrace(check, pass: pass)
            self?.absorb(check)
        }
        self.session = session

        _ = await session.troubleshoot(pass: pass)
        detachSession()
    }

    /// Writes one finished check into the trace, before it is merged.
    ///
    /// Before, deliberately. Merging two passes into one answer is what makes
    /// the check list readable, and it is also what destroys the evidence that
    /// the two passes differed at all. The trace keeps both.
    private func recordInTrace(_ check: PayWayCheck, pass: Int) {
        let level: WayTraceLine.Level
        switch check.state {
        case .passed: level = .note
        case .failed: level = .failure
        case .unreliable: level = .warning
        case .unproven: level = .warning
        case .skipped: level = .warning
        }
        var text = "  \(check.state.exportMark) \(check.title) (\(check.milliseconds)ms)"
        if let errorName = check.errorName {
            text += " — \(errorName)"
        } else if check.state.isFailure, let detail = check.detail, !detail.isEmpty {
            text += " — \(detail)"
        }
        traceLine(level, text)
    }

    /// Re-runs the sequence on the phone's own network, so a failure can be
    /// handed to whoever owns it.
    ///
    /// Failing on the route but passing here is the route; failing on both is
    /// the biller. That answer otherwise takes a manual experiment and a guess.
    private func compareOffRoute(force: Bool) async {
        // A step answered from the payment history has no network question to
        // ask, so it is never compared: re-running it off the route would read
        // the same records and "prove" the route innocent of a gap in the
        // evidence that has nothing to do with the route.
        let failed = checks
            .filter { ($0.state.isFailure || $0.state.isUnreliable) && !$0.step.isAnsweredFromHistory }
            .map(\.step)
        comparison = Self.availability(forFailures: failed, forcing: force)
        guard comparison.isAvailable || force else {
            applyComparisonNotRun()
            return
        }
        guard !failed.isEmpty else { return }

        isComparing = true
        currentTitle = "Comparing on the phone's own network"
        runCount += 1
        let session = PayWayDirectSession(attempt: runCount, bypassingRoute: true)
        comparisonIdentity = session.identityLabel
        traceLine(
            .phase,
            "Comparing \(failed.count) failed step\(failed.count == 1 ? "" : "s") on the phone's own network, as \(session.identityLabel)"
        )
        session.onPhase = { [weak self] phase in
            self?.currentTitle = phase.isEmpty ? nil : phase
            guard !phase.isEmpty else { return }
            self?.traceLine(.phase, "  \(phase)")
        }
        session.onNote = { [weak self] note in
            self?.traceLine(.note, "  \(note)")
        }
        self.session = session
        let offRoute = await session.troubleshoot(pass: 0)
        detachSession()
        isComparing = false
        currentTitle = nil

        guard !Task.isCancelled else {
            // Interrupted. Leaving `comparison` on `.available` would put a
            // comparison in the report that never produced an answer.
            comparison = .stopped
            applyComparisonNotRun()
            return
        }

        for step in failed {
            guard var check = byStep[step] else { continue }
            let mirror = offRoute.first { $0.step == step }
            let result: PayWayBypassResult
            switch mirror?.state {
            case .some(.passed):
                result = PayWayBypassResult(
                    verdict: .passedOffRoute,
                    detail: mirror?.detail ?? "",
                    milliseconds: mirror?.milliseconds ?? 0
                )
            case .some(.failed), .some(.unreliable):
                result = PayWayBypassResult(
                    verdict: .failedOffRoute,
                    detail: mirror?.detail ?? "no detail given",
                    milliseconds: mirror?.milliseconds ?? 0
                )
            default:
                // The comparison run skips some steps deliberately — judging
                // the chosen route makes no sense on a pass that is not using
                // it — so its own words are used when it has any, rather than
                // claiming it never got that far.
                result = PayWayBypassResult(
                    verdict: .notRun,
                    detail: mirror?.detail
                        ?? "The comparison run never reached this step, so there is nothing to compare.",
                    milliseconds: 0
                )
            }
            check = check.with(bypass: result)
            byStep[step] = check.withExtraExchanges(mirror?.exchanges ?? [])
        }
        rebuild()
    }

    /// Records why no comparison happened, on every failure, so the report
    /// never leaves the question hanging.
    private func applyComparisonNotRun() {
        let reason: String
        switch comparison {
        case .notNeeded:
            return
        case .pointless(let why), .impossible(let why):
            reason = why
        case .refusedByStrict:
            reason = "Strict is on, which forbids traffic on the phone's own network. The comparison was not made — there is a button on the screen to make it anyway."
        case .stopped:
            reason = "The comparison was started on the phone's own network and stopped before it could answer, so this step was never compared."
        case .available:
            return
        }

        for (step, check) in byStep where check.state.isFailure || check.state.isUnreliable {
            byStep[step] = check.with(
                bypass: PayWayBypassResult(verdict: .notRun, detail: reason, milliseconds: 0)
            )
        }
        rebuild()
    }

    /// Reads live route state, so it stays on the main actor with the rest of
    /// the controller.
    private static func availability(
        forFailures failures: [PayWayCheckStep],
        forcing force: Bool
    ) -> PayWayComparison {
        guard !failures.isEmpty else { return .notNeeded }
        if force { return .available }

        let controller = NetworkController.shared
        if controller.mode == .direct {
            return .pointless(
                reason: "The route already is the phone's own network, so there is nothing to compare against."
            )
        }
        if controller.isOnFallback {
            return .pointless(
                reason: "This run already went out on the phone's own network, because the chosen route had fallen back."
            )
        }
        if controller.mode == .mullvad {
            return .impossible(
                reason: "Mullvad is a system-wide tunnel, so nothing inside the app can step outside it. Turn the tunnel off and run this again to compare."
            )
        }
        if controller.isStrict {
            return .refusedByStrict
        }
        return .available
    }

    // MARK: - Merging

    /// Folds an incoming check into the merged picture.
    private func absorb(_ incoming: PayWayCheck) {
        receivedCount += 1
        // A history-answered step is produced once, after both passes, and is
        // not a per-pass reading to be merged.
        if incoming.step.isAnsweredFromHistory {
            byStep[incoming.step] = incoming
            rebuild()
            return
        }
        if let existing = byStep[incoming.step], existing.pass != incoming.pass {
            byStep[incoming.step] = Self.merge(existing, incoming)
        } else {
            byStep[incoming.step] = incoming
        }
        rebuild()
    }

    /// What two passes of the same check mean together.
    ///
    /// Agreement is the easy case. Disagreement is the valuable one: it is
    /// neither a pass nor a failure but an intermittent fault, which is a
    /// different repair from either and cannot be seen in one pass.
    nonisolated private static func merge(
        _ first: PayWayCheck,
        _ second: PayWayCheck
    ) -> PayWayCheck {
        // A stopped pass must not erase what an earlier pass actually proved.
        if second.state.isSkip, !first.state.isSkip {
            return first.withExtraExchanges(second.exchanges)
        }
        if first.state.isSkip, !second.state.isSkip {
            return second.withExtraExchanges(first.exchanges)
        }
        guard first.state != second.state else {
            return second.withExtraExchanges(first.exchanges)
        }
        return second.markedUnreliable(
            detail: "The two passes disagreed. Pass \(first.pass) said \(first.state.exportMark.lowercased()) (\(first.detail ?? "no detail")); pass \(second.pass) said \(second.state.exportMark.lowercased()) (\(second.detail ?? "no detail")). An intermittent fault, not a broken one.",
            extraExchanges: first.exchanges
        )
    }

    private func rebuild() {
        checks = PayWayCheckStep.allCases.compactMap { byStep[$0] }
    }

    private func detachSession() {
        // Detached before the session is let go: an in-flight check can still
        // land after cancellation, and a check arriving into a stopped run
        // would appear in the list as though it had been part of it.
        session?.onCheck = nil
        session?.onPhase = nil
        session?.onNote = nil
        session?.tearDown()
        session = nil
    }

    /// Files the run and works out what changed since last time.
    ///
    /// Called once when the passes end, and again if the off-route comparison
    /// lands afterwards. The second call updates the run already on file
    /// instead of adding another, and leaves the change badges alone.
    private func finish() {
        lastRunAt = Date()
        task = nil

        if filedRunID == nil {
            attachChanges()
        }
        rebuild()

        // A run that tested nothing is not filed. Keeping it would make every
        // step of the *next* run read as "changed" against a row of results
        // that were never taken, drowning the one change that matters.
        //
        // The completion check does not count towards "tested something": it is
        // read from the payment history and is therefore answerable even by a
        // run that was stopped before it made a single call.
        guard checks.contains(where: { !$0.state.isSkip && !$0.step.isAnsweredFromHistory }) else {
            return
        }
        let run = PayWayTroubleshootRun(
            startedAt: startedAt ?? Date(),
            finishedAt: lastRunAt ?? Date(),
            didStop: didStop,
            passes: max(1, currentPass),
            conditions: conditions(),
            checks: checks,
            trace: trace
        )
        lastRun = run
        if let filedRunID {
            history = PayWayTroubleshootHistory.replace(filedRunID, with: run)
        } else {
            history = PayWayTroubleshootHistory.record(run)
        }
        filedRunID = run.id
    }

    /// Judges every check against the runs already on file.
    ///
    /// Done before this run is filed, or each check would be compared with
    /// itself and nothing would ever look changed.
    private func attachChanges() {
        for (step, check) in byStep {
            let change = PayWayTroubleshootHistory.change(
                for: step,
                state: check.state,
                in: history
            )
            byStep[step] = check.with(change: change)
        }
    }

    // MARK: - Conditions

    /// The conditions this run happened under.
    ///
    /// The stamp itself lives on `PayWayRunConditions`, because a $Pay run
    /// needs exactly the same one and two copies would drift. All this adds is
    /// the identities, which only a troubleshooting run has.
    private func conditions() -> PayWayRunConditions {
        PayWayRunConditions.current(
            identities: identities,
            comparisonIdentity: comparisonIdentity
        )
    }

    // MARK: - Report

    /// A filename for the saved report, stamped so two exports cannot collide.
    var reportFileName: String {
        "troubleshoot-pay_\(CardExportDocument.fileStamp(at: lastRunAt ?? Date()))"
    }

    /// The whole run as text: plain English first, then a block a repair tool
    /// can read directly.
    ///
    /// Both halves on purpose. Prose is what a person needs to know where to
    /// look; the data block is what a tool needs to do anything about it, and
    /// neither substitutes for the other.
    /// - Parameter dataBlock: the JSON half, when the caller has already built
    ///   it. Passed in rather than built twice: on a large run the encode is
    ///   the expensive part of producing a report, and the screen needs the
    ///   same JSON on its own for the file share.
    func report(dataBlock: String? = nil) -> String {
        var lines: [String] = ["TROUBLESHOOT PAYWAY", headline, summary, ""]

        if didStop {
            lines.append("The run was stopped early; anything after the stop was never tested.")
            lines.append("")
        }

        lines.append(contentsOf: completionSection())
        lines.append(contentsOf: whereToLookSection())
        lines.append(contentsOf: conditionsSection())
        lines.append(contentsOf: checksSection())
        lines.append(contentsOf: traceSection())
        lines.append(
            proof.isProven
                ? "The checks above made no payment: they stop before the confirmation call. A payment has separately been proven to complete — see PROOF OF COMPLETION."
                : "The checks above made no payment: they stop before the confirmation call. That also means none of them proves a payment can finish — nothing on this device has yet done so."
        )
        lines.append("")
        lines.append("----- DATA (JSON) -----")
        lines.append("Every call in full, card data and session token removed.")
        lines.append(dataBlock ?? reportJSON())

        return lines.joined(separator: "\n")
    }

    /// What has and has not actually been demonstrated, at the top.
    ///
    /// Leads the report because it is the question the whole report exists to
    /// answer, and the one the checks below it cannot: they stop before the
    /// money boundary by design.
    private func completionSection() -> [String] {
        var lines = ["PROOF OF COMPLETION"]
        lines.append(contentsOf: proof.reportLines)
        if !proof.isProven {
            lines.append("  every check below stops before the confirmation call, so none of them can stand in for this")
            lines.append("  Prove It For Real on the Troubleshoot PayWay screen puts one genuine payment through the same path a run uses")
        }
        lines.append("")
        return lines
    }

    private func whereToLookSection() -> [String] {
        guard let problem = firstProblem, let suspect = problem.suspect else { return [] }
        var lines = ["WHERE TO LOOK FIRST", "  step: \(problem.title)"]
        if let detail = problem.detail, !detail.isEmpty {
            lines.append("  what happened: \(detail)")
        }
        if let errorName = problem.errorName {
            lines.append("  failure: \(errorName)")
        }
        lines.append("  suspect: \(suspect.label)")
        lines.append("  owned by: \(problem.step.owner)")
        lines.append("  do this: \(suspect.nextAction)")
        if let bypass = problem.bypass {
            lines.append("  off the route: \(bypass.line)")
        }
        if let change = problem.change {
            lines.append("  history: \(change.line)")
        }
        lines.append("")
        return lines
    }

    private func conditionsSection() -> [String] {
        var lines = ["CONDITIONS"]
        // The conditions captured when the run finished, not the ones live at
        // the moment of export. The route can change between running a check
        // and sending the report, and a report that misstates the route it was
        // run on is worse than one with no route in it at all.
        lines.append(contentsOf: (lastRun?.conditions ?? conditions()).lines.map { "  \($0)" })
        lines.append("  passes run: \(max(1, currentPass)) of \(Self.plannedPasses)")
        lines.append("  off-route comparison: \(Self.describe(comparison))")
        lines.append("")
        return lines
    }

    private func checksSection() -> [String] {
        var lines = ["CHECKS"]
        for check in checks {
            lines.append("  \(check.state.exportMark) · \(check.title) · \(check.milliseconds)ms")
            if let detail = check.detail, !detail.isEmpty {
                lines.append("       \(detail)")
            }
            if let errorName = check.errorName {
                lines.append("       failure: \(errorName)")
            }
            if let suspect = check.suspect {
                lines.append("       suspect: \(suspect.label) · owned by \(check.step.owner)")
            }
            if let bypass = check.bypass {
                lines.append("       off the route: \(bypass.line)")
            }
            if let change = check.change {
                lines.append("       history: \(change.line)")
            }
            for note in check.notes {
                lines.append("       \(note)")
            }
        }
        lines.append("")
        return lines
    }

    /// Every line the run produced, unmerged.
    ///
    /// Between the prose and the JSON on purpose: it is the last thing a person
    /// can still read, and the first thing worth reading when the merged checks
    /// all look fine and the payment still does not work.
    private func traceSection() -> [String] {
        guard !trace.isEmpty else { return [] }
        var lines = ["TRACE", "  Timed from the start of the run. Each pass is shown separately, before merging."]
        lines.append(contentsOf: trace.map(\.reportLine))
        lines.append("")
        return lines
    }

    /// Everything, in full, as JSON.
    ///
    /// Untruncated by request: a body cut off at the interesting part is worse
    /// than no body at all. Card data and the session token were removed when
    /// each call was recorded, so nothing here is sensitive.
    func reportJSON() -> String {
        let run = lastRun ?? PayWayTroubleshootRun(
            startedAt: startedAt ?? Date(),
            finishedAt: lastRunAt ?? Date(),
            didStop: didStop,
            passes: max(1, currentPass),
            conditions: conditions(),
            checks: checks,
            trace: trace
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601

        guard let data = try? encoder.encode(run),
              let json = String(data: data, encoding: .utf8) else {
            return "{\"error\": \"the run could not be encoded\"}"
        }
        return json
    }

    nonisolated private static func describe(_ comparison: PayWayComparison) -> String {
        switch comparison {
        case .notNeeded: "not needed — nothing failed"
        case .pointless(let reason): "not run — \(reason)"
        case .impossible(let reason): "not possible — \(reason)"
        case .refusedByStrict: "refused — Strict forbids the phone's own network"
        case .stopped: "not finished — it was stopped before it could answer"
        case .available: "made"
        }
    }
}
