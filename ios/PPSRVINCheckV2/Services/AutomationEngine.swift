import Foundation
import UIKit

nonisolated enum CheckOutcome: String, Sendable {
    case pass
    case failInstitution
    /// The page answered nothing the app can read; the paid attempt is kept
    /// with its evidence and the card goes back to the queue.
    case resultUnreadable
    /// Ordinary connection loss during a page load — the only outcome that
    /// gets a safe page-load retry.
    case connectionFailure
    case forbiddenAccess
    case rateLimited
    case challengeRequired
    case consentRequired
    case maintenance
    case serverError
    case redirectBlocked
    case changedForm
    case fieldMissing
    case fieldValueRejected
    case submitNotSent
    /// The press may have started a request the app could not observe. The
    /// card is moved to the back without another press.
    case submitAmbiguous
    case routeUnavailable
    case timeout
    case cancelled
    /// The page stayed silent through a *proven-safe* second press.
    case stalled

    /// True when the attempt produced a definitive answer about the card.
    ///
    /// Only a conclusive outcome may overwrite a timeout: the check was paid for
    /// either way, so a real verdict that lands as the limit expires must be kept.
    var isConclusive: Bool {
        self == .pass || self == .failInstitution
    }

    /// True when the run intends to come back to this card before it finishes.
    var isRetriedInSameRun: Bool {
        self == .stalled || self == .submitAmbiguous
    }

    /// The cooldown category this outcome deserves, when it deserves one.
    var cooldownCategory: ResponseCategory? {
        switch self {
        case .forbiddenAccess: .forbiddenAccess
        case .rateLimited: .rateLimited
        case .challengeRequired: .challengeRequired
        case .consentRequired: .consentRequired
        case .maintenance: .maintenance
        case .serverError: .serverError
        default: nil
        }
    }
}

/// What the engine did about a card that stopped responding.
nonisolated enum StallReport: Sendable {
    /// The submit was pressed a second time, because the evidence proved the
    /// first press started nothing.
    case pressedAgain
    /// The attempt was given up on; the card goes to the back of the queue.
    case sentToBack
    /// The evidence could not prove the first press went nowhere, so no second
    /// press was sent — the card goes to the back as "submit state ambiguous".
    case ambiguousNoPress
}

@MainActor
final class AutomationEngine {
    private var activeSessions = 0
    var maxConcurrency: Int = PersistenceService.defaultConcurrency
    var debugMode: Bool = false
    var screenshotCropRect: CGRect = .zero

    /// How long a card gets on the last step before the app steps in.
    var stallPolicy: StallPolicy = .default

    /// When on, no lane is ever reused: each check's browser session is
    /// destroyed with its report, and the next check builds a clean one.
    /// Default matches PersistenceService.resolveFreshSessionDefault() so engine
    /// and Settings never disagree when a caller forgets to configure.
    var freshSessionPerReport: Bool = PersistenceService.resolveFreshSessionDefault()

    var onScreenshot: ((DebugScreenshot) -> Void)?
    var onStall: ((StallReport, VINCheck) -> Void)?
    var onConnectionFailure: ((String) -> Void)?
    var onUnusualFailure: ((String) -> Void)?
    var onLog: ((String, LogEntry.Level) -> Void)?

    // MARK: - Lanes

    /// One isolated browser lane per concurrency slot, created for a batch and
    /// destroyed when it ends, is stopped, or the app is about to suspend.
    private var lanes: [Int: BrowserLane] = [:]

    /// Slots currently driving a check.
    ///
    /// A lane is handed out only when its slot is not in this set, because
    /// numbering by "how many checks are running" collides the moment checks
    /// finish out of order — and two checks sharing one WebView can fill one
    /// card's form and press another's submit, a paid search against the wrong
    /// card. A busy set cannot collide by construction.
    private var busyLaneIndices: Set<Int> = []

    /// Consecutive page-load connection failures, for bounded launch backoff.
    private var consecutiveConnectionFailures = 0

    /// Most lanes the pool will ever build.
    ///
    /// The ceiling every part of the pool measures against. `acquireLane` has
    /// always clamped to this, but nothing clamped `maxConcurrency` itself, so a
    /// higher setting let callers start checks that could never be given a lane
    /// — they sat in the acquire loop, 200ms at a time, until their budget ran
    /// out and the card was requeued having done nothing.
    static let maxLanes = 8

    /// Concurrency the pool can actually honour.
    var effectiveConcurrency: Int { max(1, min(maxConcurrency, Self.maxLanes)) }

    /// Creates a lane per concurrency slot. Idempotent across waves.
    func prepareLanes() {
        let count = effectiveConcurrency
        for slot in 1...count where lanes[slot] == nil {
            let lane = BrowserLane(index: slot)
            lanes[slot] = lane
            // Warmed ahead of the first card so compiling the blocker lists is
            // not paid for inside a check's budget.
            Task { @MainActor in
                await lane.ensureReady()
            }
        }
    }

    /// Destroys every lane. Called when a run ends, is stopped, or before the
    /// app suspends — all browsing data is erased with the lanes.
    ///
    /// Deliberately synchronous: the app-suspension path cannot await. Each
    /// lane's store is handed to the shredder, which retains it until WebKit
    /// confirms the erase, and reports the counts through `onReceipt`.
    func tearDownLanes() {
        let count = lanes.count
        for lane in lanes.values {
            lane.tearDown()
        }
        lanes.removeAll()
        busyLaneIndices.removeAll()
        if count > 0 {
            onLog?("Incognito: ending \(count) browsing session(s) and erasing their data", .info)
        }
    }

    /// Tears down only lanes that are not driving a check right now.
    ///
    /// Used when a batch drains while a one-press check is still in flight:
    /// the idle lanes' browsing data still dies at run end, and the borrowed
    /// lane is torn down when that check lands.
    func tearDownIdleLanes() {
        var count = 0
        for (slot, lane) in lanes where !busyLaneIndices.contains(slot) {
            lane.tearDown()
            lanes.removeValue(forKey: slot)
            count += 1
        }
        if count > 0 {
            onLog?("Incognito: ending \(count) idle browsing session(s) and erasing their data", .info)
        }
    }

    /// Takes the lowest-numbered lane that is not driving a check, waiting if
    /// every slot is busy. Callers gate on `canStartSession`, so the wait should
    /// never run — but a pool that waits can never hand one lane to two cards.
    private func acquireLane() async -> BrowserLane? {
        while !Task.isCancelled {
            let count = effectiveConcurrency
            for slot in 1...count where !busyLaneIndices.contains(slot) {
                let lane: BrowserLane
                if let existing = lanes[slot] {
                    lane = existing
                } else {
                    lane = BrowserLane(index: slot)
                    lanes[slot] = lane
                }
                busyLaneIndices.insert(slot)
                return lane
            }
            guard await pause(.milliseconds(200)) else { return nil }
        }
        return nil
    }

    /// Hands a lane back after it has been reset for the next card.
    private func releaseLane(_ lane: BrowserLane) {
        busyLaneIndices.remove(lane.index)
    }

    // MARK: - Watching

    /// Slots currently driving a check, lowest first.
    var busyLanes: [Int] { busyLaneIndices.sorted() }

    /// A look-only photograph of what a lane is showing at this moment.
    ///
    /// The WebView is never re-parented, resized or attached to the screen to do
    /// this. That distinction is the whole safety argument: putting a live
    /// automation WebView into the view hierarchy would relayout the page under a
    /// report that is mid-flight, which could move the very fields it is about to
    /// fill. This is the same off-screen snapshot call the evidence capture
    /// already uses, so watching costs one picture and changes nothing.
    func laneSnapshot(index: Int) async -> UIImage? {
        guard let lane = lanes[index], !lane.isBroken else { return nil }
        return await lane.session.captureRegion(nil, maxHeight: 1400)
    }

    /// Discards a lane that cannot be trusted for the next card, waiting for its
    /// browsing data to be confirmed erased before moving on.
    ///
    /// This is the per-report ending as well as the broken-lane one, and it is
    /// the path that can afford to wait — so it does, and the receipt lands in
    /// the log before the next card starts.
    private func discard(_ lane: BrowserLane) async {
        busyLaneIndices.remove(lane.index)
        lanes.removeValue(forKey: lane.index)
        await lane.shred()
    }

    // MARK: - Budgets

    /// Page-load attempts per check. One retry, only for connection failures.
    private static let maxPageLoadAttempts = 2

    /// Most a single page-load attempt may take, however large the budget.
    private static let pageLoadTimeoutCap: TimeInterval = 25

    /// Below this there is no point starting a page load at all.
    private static let minimumPageLoadAllowance: TimeInterval = 8

    /// Time the phases after page load need: six field fills with verification,
    /// the submit, the settle and the capture. Page-load retries stop once less
    /// than this remains.
    private static let postLoadReserve: TimeInterval = 26

    /// Time held back at the end of a settle wait for the read and the capture.
    private static let settleReserve: TimeInterval = 6

    /// How often the response page is looked at while a check is waiting.
    /// One shared cadence, used by every lane's wait.
    private static let settlePollInterval: Duration = .milliseconds(400)

    /// Default overall limit for one check.
    static let defaultTimeout: TimeInterval = 60

    /// Shortest limit that can still complete a check.
    static let minimumViableTimeout: TimeInterval = 45

    /// Widest limit offered in Settings.
    static let maximumTimeout: TimeInterval = 180

    /// How long a paid attempt that confirmed a send keeps watching for a
    /// conclusive result once the overall limit has expired.
    private static let confirmedSendGrace: TimeInterval = 12

    var canStartSession: Bool {
        activeSessions < effectiveConcurrency
    }

    // MARK: - Entry point

    func runCheck(_ check: VINCheck, timeout: TimeInterval = AutomationEngine.defaultTimeout) async -> CheckOutcome {
        activeSessions += 1
        defer { activeSessions -= 1 }

        check.startedAt = Date()

        // The lane is taken from the pool, not derived from a count: a count
        // collides as soon as checks finish out of order.
        guard let lane = await acquireLane() else { return .cancelled }
        check.laneIndex = lane.index
        check.sessionIndex = lane.index
        let session = lane.session

        // One identity per report. With rotation on this claims the next name in
        // the pool; with it off it is the locked choice. Either way the lane
        // sends it for this card only.
        let identity = BrowserIdentitySettings.shared.claimForReport()
        session.adoptIdentity(identity)
        await lane.ensureReady()
        check.browserIdentityLabel = identity.label
        check.trackingProtectionLabel = session.trackingLevel.displayName
        check.appendLog(LogEntry(
            message: "Browser identity: \(identity.label) · tracking protection: \(session.trackingLevel.displayName)",
            level: .info
        ))

        let deadline = Deadline(seconds: timeout)
        let recorder = AttemptRecorder()

        let outcome = await raceAgainstDeadline(
            check: check,
            session: session,
            deadline: deadline,
            timeout: timeout,
            recorder: recorder
        )

        if outcome == .timeout {
            recorder.timeoutPhase = check.phaseName
        }

        // A lane goes back into the pool only if it can be reset for the next
        // card; otherwise it is broken and rebuilt empty-handed. With per-report
        // isolation on, nothing goes back at all: the session that carried a
        // report is destroyed with it, and the next check starts from zero.
        if freshSessionPerReport {
            await discard(lane)
        } else {
            let reusable = await lane.prepareForReuse()
            if reusable {
                releaseLane(lane)
            } else {
                await discard(lane)
            }
        }

        check.timeline = recorder.build(
            outcome: outcome,
            category: check.responseCategory,
            certainty: check.submitCertainty,
            mainStatusCode: session.lastHTTPStatusCode,
            redirectCount: session.navigationRecord.redirectChain.count,
            finalURL: session.navigationRecord.finalURL,
            pageLoadRetries: check.pageLoadRetries,
            laneIndex: lane.index
        )

        switch outcome {
        case .timeout:
            check.status = .failed
            check.errorMessage = "Test timed out after \(Int(timeout))s — auto-requeuing"
            check.completedAt = Date()
            check.appendLog(LogEntry(message: "TIMEOUT: Test exceeded \(Int(timeout))s limit", level: .warning))
            onUnusualFailure?("Timeout for \(check.card.number) after \(Int(timeout))s")

        case .cancelled:
            check.status = .failed
            check.errorMessage = "Stopped before completing — requeued"
            check.completedAt = Date()
            check.appendLog(LogEntry(message: "STOPPED: cancelled by user before a result was reached", level: .warning))

        case .connectionFailure:
            onUnusualFailure?("Connection failure for \(check.card.number)")

        case .stalled, .submitAmbiguous, .pass, .failInstitution, .resultUnreadable,
             .forbiddenAccess, .rateLimited, .challengeRequired, .consentRequired,
             .maintenance, .serverError, .redirectBlocked, .changedForm,
             .fieldMissing, .fieldValueRejected, .submitNotSent, .routeUnavailable:
            // Wording already written where the outcome was detected, and none
            // of these raise the interrupt-style alert.
            break
        }

        check.isResolved = true
        return outcome
    }

    /// Runs the check against a hard limit, draining both arms before returning.
    ///
    /// A timeout after a confirmed send is handled differently from any other:
    /// the perform arm is not cancelled straight away. It gets a bounded grace
    /// window to report a conclusive result, because the search has already
    /// been paid for and discarding its verdict is the one unrecoverable loss.
    private func raceAgainstDeadline(
        check: VINCheck,
        session: PPSRWebSession,
        deadline: Deadline,
        timeout: TimeInterval,
        recorder: AttemptRecorder
    ) async -> CheckOutcome {
        await withTaskGroup(of: CheckOutcome?.self) { group in
            group.addTask {
                await self.performCheck(session: session, check: check, deadline: deadline, recorder: recorder)
            }

            group.addTask {
                do {
                    try await Task.sleep(for: .seconds(timeout))
                } catch {
                    // Cancelled because the check finished first — no verdict here.
                    return nil
                }
                return .timeout
            }

            var settled: CheckOutcome?
            var confirmedSendGraceArmed = false

            while let result = await group.next() {
                guard let result else { continue }

                if settled == nil {
                    settled = result
                    // A timeout after a confirmed send keeps watching for the
                    // verdict instead of cancelling the paid attempt.
                    if result == .timeout,
                       check.submitCertainty == .sent || check.submitCertainty == .possiblySent {
                        confirmedSendGraceArmed = true
                        group.addTask {
                            do {
                                try await Task.sleep(for: .seconds(AutomationEngine.confirmedSendGrace))
                            } catch {
                                return nil
                            }
                            return .timeout
                        }
                        check.appendLog(LogEntry(
                            message: "Limit expired after the submit was sent — watching for the paid result for \(Int(AutomationEngine.confirmedSendGrace))s more",
                            level: .warning
                        ))
                        continue
                    }
                    group.cancelAll()
                    // Releases whatever the losing arm is suspended on so it can
                    // unwind now instead of running the whole flow to completion.
                    session.abortInFlightWork()
                    continue
                }

                if settled == .timeout, result == .timeout, confirmedSendGraceArmed {
                    // The grace window expired with no conclusive verdict.
                    group.cancelAll()
                    session.abortInFlightWork()
                    confirmedSendGraceArmed = false
                    continue
                }

                // Anything other than `.timeout` here came from the check
                // itself, which means the attempt has finished. Conclusive or
                // not, the grace timer has nothing left to add: it existed to
                // wait for this answer, and sitting out the remainder added its
                // full length to every affected card for nothing.
                if settled == .timeout, confirmedSendGraceArmed, result != .timeout {
                    check.appendLog(LogEntry(
                        message: result.isConclusive
                            ? "Result arrived at the limit — keeping the real verdict instead of requeuing a search that was already paid for"
                            : "The attempt finished without a verdict — ending the grace window rather than waiting it out",
                        level: .warning
                    ))
                    settled = result
                    confirmedSendGraceArmed = false
                    group.cancelAll()
                    session.abortInFlightWork()
                }
            }

            return settled ?? .timeout
        }
    }

    /// Sleeps, surfacing cancellation instead of swallowing it.
    private func pause(_ duration: Duration) async -> Bool {
        do {
            try await Task.sleep(for: duration)
            return true
        } catch {
            return false
        }
    }

    // MARK: - The check itself

    private func performCheck(
        session: PPSRWebSession,
        check: VINCheck,
        deadline: Deadline,
        recorder: AttemptRecorder
    ) async -> CheckOutcome {
        advanceTo(.fillingVIN, check: check, message: "Loading PPSR CarCheck: \(PPSRWebSession.targetURL.absoluteString)")

        // Secure-DNS preflight runs because Encrypted DNS is the selected
        // route, never because of a browser-identity setting.
        if NetworkController.shared.mode == .encryptedDNS {
            await performDoHPreflight(check: check)
        }
        if Task.isCancelled { return .cancelled }

        // MARK: Page load

        var loadOutcome: LoadOutcome = .failed
        for attempt in 1...Self.maxPageLoadAttempts {
            if Task.isCancelled { return .cancelled }

            let allowance = deadline.allowance(limit: Self.pageLoadTimeoutCap, reserving: Self.postLoadReserve)
            guard allowance >= Self.minimumPageLoadAllowance else {
                check.appendLog(LogEntry(
                    message: "Not enough of the budget left to attempt a page load (\(Int(deadline.remainingSeconds))s remaining). Raise the test timeout in Settings.",
                    level: .warning
                ))
                break
            }

            recorder.requestStartMs = recorder.elapsedMs()
            loadOutcome = await session.loadPage(timeout: allowance)
            let marks = session.lastLoadMarks
            recorder.routeAuthorizationMs = (recorder.requestStartMs ?? 0) + marks.routeAuthorizationMs
            if let v = marks.firstResponseMs { recorder.firstResponseMs = (recorder.requestStartMs ?? 0) + v }
            if let v = marks.firstContentMs { recorder.firstContentMs = (recorder.requestStartMs ?? 0) + v }
            if let v = marks.navigationFinishMs { recorder.navigationFinishMs = (recorder.requestStartMs ?? 0) + v }

            // Recorded whether or not the load worked, so a card that never got
            // an answer still says which route it was tried on.
            check.pageZoomLabel = session.appliedZoomLabel
            if let stamp = session.lastRouteStamp {
                check.route = stamp
                if !stamp.isPreferred {
                    check.appendLog(LogEntry(
                        message: "Sent over the phone's own network — \(stamp.mode.displayName) was unavailable, and this result is tagged as a fallback",
                        level: .warning
                    ))
                }
            }

            check.pageLoadRetries = attempt - 1

            switch loadOutcome {
            case .loaded(let classification):
                // A page that loaded is proof the connection came back. Without
                // this the counter only ever climbed, so a handful of bad
                // moments left every later launch waiting the maximum backoff
                // for the rest of the app's life.
                consecutiveConnectionFailures = 0
                check.responseCategory = classification.category
                check.appendLog(LogEntry(
                    message: "Page load \(attempt): \(session.navigationRecord.summaryLine) — classified \(classification.category.rawValue)",
                    level: .info
                ))
                // Unambiguous server-side states stop here. A page with no
                // fields yet is not a failure — it may simply not have drawn
                // the form, and the readiness wait below re-classifies it.
                switch classification.category {
                case .forbiddenAccess, .rateLimited, .challengeRequired,
                     .consentRequired, .maintenance, .serverError, .redirectBlocked:
                    return failForPage(classification.category, check: check, retryAfter: session.lastRetryAfter)
                default:
                    return await runFormFlow(session: session, check: check, deadline: deadline, recorder: recorder)
                }

            case .failed:
                let errorDetail = session.lastNavigationError ?? "unknown error"
                let httpCode = session.lastHTTPStatusCode.map { " (HTTP \($0))" } ?? ""
                check.appendLog(LogEntry(
                    message: "Page load attempt \(attempt)/\(Self.maxPageLoadAttempts) failed — \(errorDetail)\(httpCode)",
                    level: .warning
                ))
                if attempt < Self.maxPageLoadAttempts,
                   deadline.hasRoom(for: Self.postLoadReserve + Self.minimumPageLoadAllowance) {
                    check.appendLog(LogEntry(
                        message: "Healing: reinitializing the browser lane before the retry...",
                        level: .info
                    ))
                    session.tearDown()
                    await session.setUp()
                    guard await pause(.seconds(1)) else { return .cancelled }
                }
            }
        }

        if Task.isCancelled { return .cancelled }

        let errorDetail = session.lastNavigationError ?? "Unknown error"
        var msg = "FATAL: Failed to load PPSR page after \(Self.maxPageLoadAttempts) attempts — \(errorDetail)"
        if let code = session.lastHTTPStatusCode {
            msg += " (HTTP \(code))"
        }
        failCheck(check, message: msg)
        onConnectionFailure?(msg)
        if errorDetail.contains("Route blocked") || errorDetail.contains("Connection route") {
            return .routeUnavailable
        }
        noteConnectionBackoff()
        return .connectionFailure
    }

    /// Steps Maximum down one level when the form will not render under it.
    ///
    /// Maximum strips referrers and blocks third-party storage, which a page is
    /// allowed to need. Rather than letting a run grind against a shield it
    /// cannot pass, the level drops once and the requeued card is retried with
    /// the lighter one. Only Maximum drops — the lower levels are never the
    /// reason a form is missing.
    @discardableResult
    private func dropBackShieldsIfNeeded(check: VINCheck) -> Bool {
        let settings = TrackingProtectionSettings.shared
        let from = settings.level.displayName
        guard settings.dropBackFromMaximumIfNeeded() else { return false }
        let to = settings.level.displayName
        check.appendLog(LogEntry(
            message: "Tracking protection stepped down from \(from) to \(to) — the form did not render under the stricter shield",
            level: .warning
        ))
        onLog?("Tracking protection stepped down from \(from) to \(to) so the form can render", .warning)
        return true
    }

    /// Everything after a successful page load: form readiness, verified fills,
    /// pre-submit re-check, one armed press, and the settle.
    private func runFormFlow(
        session: PPSRWebSession,
        check: VINCheck,
        deadline: Deadline,
        recorder: AttemptRecorder
    ) async -> CheckOutcome {
        let pageTitle = await session.getPageTitle()
        check.appendLog(LogEntry(message: "Page loaded: \"\(pageTitle)\"", level: .info))

        // MARK: Form readiness

        // Progress notes land on this check's own log, so a wait that is still
        // going says so rather than looking like the freeze it used to be.
        session.onProgress = { [weak check] note in
            check?.appendLog(LogEntry(message: note, level: .info))
        }
        defer { session.onProgress = nil }

        let readiness = await session.waitForFormReady(deadline: deadline)
        recorder.formReadyMs = recorder.elapsedMs()

        if let blocked = readiness.blockingCategory {
            await logFullPageSnapshot(session: session, check: check)
            return failForPage(blocked, check: check, retryAfter: session.lastRetryAfter)
        }
        guard readiness.found >= 6 else {
            if Task.isCancelled { return .cancelled }
            if readiness.found == 0 {
                check.appendLog(LogEntry(
                    message: "No form fields rendered after the wait — the page structure has likely changed",
                    level: .error
                ))
                await logFullPageSnapshot(session: session, check: check)
                dropBackShieldsIfNeeded(check: check)
                failCheck(check, message: "The form no longer renders as expected — the CarCheck page layout has likely changed. Page title: \"\(pageTitle)\"")
                return .changedForm
            }
            check.appendLog(LogEntry(
                message: "Partial form after the wait: \(readiness.found)/6. Missing: [\(readiness.missing.joined(separator: ", "))]",
                level: .error
            ))
            await logFullPageSnapshot(session: session, check: check)
            dropBackShieldsIfNeeded(check: check)
            failCheck(check, message: "Required form fields missing: \(readiness.missing.joined(separator: ", "))")
            return .fieldMissing
        }
        check.appendLog(LogEntry(message: "All 6 form fields verified present and enabled", level: .success))

        // MARK: Verified fills

        let values: [(FormField, String)] = [
            (.vin, check.vin),
            (.email, check.email),
            (.cardNumber, check.card.number),
            (.expMonth, check.expiryMonth),
            (.expYear, check.expiryYear),
            (.cvv, check.cvv),
        ]

        for (field, value) in values {
            if Task.isCancelled { return .cancelled }
            advanceTo(.enteringPayment, check: check, message: "Filling \(field.displayName)")

            let result = await fillVerified(session: session, check: check, deadline: deadline, field: field, value: value)
            switch result {
            case .verified:
                check.appendLog(LogEntry(message: "\(field.displayName): verified as typed", level: .success))
            case .notFound:
                failCheck(check, message: "\(field.displayName) field could not be found, visible and enabled")
                return .fieldMissing
            case .rejected:
                failCheck(check, message: "The page accepted a \(field.displayName) value that does not match what was sent — stopping before payment")
                return .fieldValueRejected
            case .failed:
                if Task.isCancelled { return .cancelled }
                failCheck(check, message: "\(field.displayName) field could not be reached")
                return .fieldMissing
            }
        }

        check.appendLog(LogEntry(
            message: "Form as filled — VIN \(check.vin), email \(check.email), card \(check.card.displayNumber)",
            level: .info
        ))

        // MARK: Pre-submit re-check

        let intended = Dictionary(uniqueKeysWithValues: values)
        let recheck = await session.verifyFilledValues(intended: intended)
        recorder.fieldsVerifiedMs = recorder.elapsedMs()

        let missing = recheck.filter { $0.value == .missing || $0.value == .disabled }.map(\.key)
        let mismatched = recheck.filter { $0.value == .mismatch }.map(\.key)
        if !missing.isEmpty {
            failCheck(check, message: "Refusing to submit — missing or disabled before payment: \(missing.map(\.displayName).joined(separator: ", "))")
            return .fieldMissing
        }
        if !mismatched.isEmpty {
            failCheck(check, message: "Refusing to submit — values changed on the page before payment: \(mismatched.map(\.displayName).joined(separator: ", "))")
            return .fieldValueRejected
        }
        check.appendLog(LogEntry(message: "Pre-submit re-check: all six values verified", level: .success))

        let preErrors = await session.detectFieldErrors()
        if !preErrors.isEmpty {
            check.appendLog(LogEntry(
                message: "Field errors visible before submit: \(preErrors.joined(separator: " | "))",
                level: .warning
            ))
        }

        // MARK: One armed press

        advanceTo(.processingPayment, check: check, message: "Clicking 'Show My Results' button")
        let preSubmitSignature = await session.pageActivity()
        recorder.submitStartMs = recorder.elapsedMs()

        var press = await armedPress(session: session)
        var locateAttempts = 1
        while case .notFound = press {
            guard locateAttempts < 3, deadline.hasRoom(for: 6) else { break }
            locateAttempts += 1
            check.appendLog(LogEntry(
                message: "Submit button not found (attempt \(locateAttempts)/3) — re-scanning after the form settles",
                level: .warning
            ))
            guard await pause(.seconds(1)) else { return .cancelled }
            press = await armedPress(session: session)
        }

        switch press {
        case .pressed(let method):
            check.appendLog(LogEntry(message: "Submit pressed via \(method)", level: .success))
        case .possiblySent:
            check.appendLog(LogEntry(
                message: "The press may have started a request — watching for the result, no second press will be sent",
                level: .warning
            ))
        case .notFound, .failed:
            if Task.isCancelled { return .cancelled }
            session.endPressObservation()
            failCheck(check, message: "The submit button could not be found or pressed — nothing was sent")
            await logFullPageSnapshot(session: session, check: check)
            return .submitNotSent
        }

        // MARK: Settle

        let settle = await settleAfterSubmit(
            session: session,
            check: check,
            deadline: deadline,
            recorder: recorder,
            preSubmitSignature: preSubmitSignature,
            firstPress: press
        )

        // The window closes here, not at the press. A navigation the press
        // started arrives milliseconds *after* the click returns, so ending
        // observation on the previous line meant the duplicate-press guard never
        // saw the one signal it exists to collect.
        session.endPressObservation()

        // One rule, from the evidence, in the place the tests already cover.
        // Three hand-written assignments used to decide this, and they could
        // disagree with the gate that judged the very same evidence.
        check.submitCertainty = SubmitGate.certainty(settle.evidence)

        switch settle.state {
        case .cancelled:
            return .cancelled

        case .ambiguous:
            check.status = .failed
            check.errorMessage = "Submit state ambiguous — the page may have received the press, so no second press was sent"
            check.completedAt = Date()
            return .submitAmbiguous

        case .stalled:
            check.status = .failed
            check.errorMessage = "Stopped responding on the last step — moved to the back of the queue"
            check.completedAt = Date()
            return .stalled

        case .answered:
            break

        case .ranLow:
            check.appendLog(LogEntry(
                message: "No verdict wording detected before the budget ran low — evaluating whatever is on the page",
                level: .warning
            ))
        }

        // MARK: Result

        recorder.verdictVisibleMs = recorder.elapsedMs()
        let pageContent = await session.getPageContent()
        let responseURL = await session.getCurrentURL()
        check.appendLog(LogEntry(message: "Response URL: \(responseURL)", level: .info))
        check.appendLog(LogEntry(message: "Response content preview: \(String(pageContent.prefix(500)))", level: .info))

        let postErrors = await session.detectFieldErrors()
        if !postErrors.isEmpty {
            check.appendLog(LogEntry(
                message: "Field errors visible after submit: \(postErrors.joined(separator: " | "))",
                level: .warning
            ))
        }

        // The verdict is read from the page's own result statements — visible,
        // innermost elements outside navigation, footers and links — never from
        // a substring of the whole page. A bank name in a footer used to be
        // enough to mark a good card dead.
        let statements = await session.outcomeStatements()
        let reading = ResultWording.read(statements: statements)

        let autoResult: DebugScreenshot.AutoDetectedResult
        switch reading.verdict {
        case .fail: autoResult = .fail
        case .pass: autoResult = .pass
        case .unread: autoResult = .unknown
        }

        await captureResultScreenshot(
            session: session,
            check: check,
            step: "post_submit_result",
            note: "Response page — verdict:\(reading.verdict.rawValue) statements:\(statements.count)",
            autoResult: autoResult,
            sawOutcomeWording: reading.verdict != .unread
        )
        recorder.captureCompleteMs = recorder.elapsedMs()

        advanceTo(.confirmingReport, check: check, message: "Evaluating PPSR response...")

        switch reading.verdict {
        case .fail:
            let phrase = reading.phrase ?? "decline wording"
            let snippet = Self.scrubPersistentSnippet(reading.statement ?? "")
            failCheck(check, message: "The result states '\(phrase)': \"\(snippet)\"")
            return .failInstitution

        case .pass:
            advanceTo(.completed, check: check, message: "PASS — the result states 'vehicle searched'. Report sent to \(check.email)")
            check.completedAt = Date()
            check.appendLog(LogEntry(message: "Total duration: \(check.formattedDuration)", level: .success))
            return .pass

        case .unread:
            break
        }

        if Task.isCancelled { return .cancelled }
        check.appendLog(LogEntry(
            message: "WARNING: the result page stated no known outcome across \(statements.count) statement\(statements.count == 1 ? "" : "s") — result unreadable, requeuing",
            level: .warning
        ))
        check.status = .failed
        check.errorMessage = "Result unreadable — the page stated no known outcome. Auto-requeuing."
        check.completedAt = Date()
        let snippet = Self.scrubPersistentSnippet(String(pageContent.prefix(200)))
        onUnusualFailure?("Unusual result for \(check.card.number): \(snippet)")
        return .resultUnreadable
    }

    // MARK: - Verified filling

    /// Fills one field with verification: not-found retries re-scan the form,
    /// a rejected value stops. Nothing is assumed.
    private func fillVerified(
        session: PPSRWebSession,
        check: VINCheck,
        deadline: Deadline,
        field: FormField,
        value: String
    ) async -> FillResult {
        await session.fillWithRetry(field, value: value, deadline: deadline) { attempt, result in
            switch result {
            case .rejected:
                check.appendLog(LogEntry(
                    message: "\(field.displayName) value mismatch on attempt \(attempt) — one correction attempt",
                    level: .warning
                ))
            case .notFound, .failed:
                check.appendLog(LogEntry(
                    message: "\(field.displayName) attempt \(attempt)/3: \(result == .notFound ? "field not found" : "page did not answer")",
                    level: .warning
                ))
            case .verified:
                break
            }
        }
    }

    /// One press with observation armed, so a navigation that swallows the
    /// click's answer is recorded instead of mistaken for "nothing happened".
    ///
    /// Observation deliberately stays armed after this returns: the navigation
    /// worth catching starts after the click does, and the settle loop reads
    /// `didStartProvisionalAfterPress` on every pass. The caller closes the
    /// window once the settle is done.
    private func armedPress(session: PPSRWebSession) async -> SubmitPressResult {
        session.armPressObservation()
        return await session.pressSubmitButton()
    }

    // MARK: - Settling after the submit

    /// How the wait after a submit ended.
    private enum SettleState {
        /// The page stated something. Read it.
        case answered
        /// The budget ran low before the page said anything.
        case ranLow
        /// The page never responded through a proven-safe second press.
        case stalled
        /// The evidence could not prove the first press went nowhere, so the
        /// card goes to the back without a second press.
        case ambiguous
        /// The check was cancelled while waiting.
        case cancelled
    }

    private struct SettleOutcome {
        let state: SettleState
        /// What the press was observed to do, so the caller can label the
        /// attempt's certainty from the same evidence the gate judged.
        var evidence: SubmitEvidence = .none
    }

    /// Watches the response page until it answers, stalls, or runs out of budget.
    ///
    /// `StallWatch` owns the timing policy; the evidence owns the safety. A
    /// second press happens only when `SubmitGate` can prove nothing began —
    /// the click returned, no navigation started, no page change, no validation,
    /// no outcome, no traffic. Otherwise the card is handed back with
    /// "submit state ambiguous", because a duplicate paid search is the one
    /// mistake timing can never fix.
    private func settleAfterSubmit(
        session: PPSRWebSession,
        check: VINCheck,
        deadline: Deadline,
        recorder: AttemptRecorder,
        preSubmitSignature: PageActivity?,
        firstPress: SubmitPressResult
    ) async -> SettleOutcome {
        var watch = StallWatch(policy: stallPolicy, allowsSendToBack: check.allowsStallRequeue)
        let clock = Stopwatch()

        var evidence = SubmitEvidence.none
        if case .pressed = firstPress {
            evidence.clickReturned = true
        }

        while deadline.hasRoom(for: Self.settleReserve) {
            if Task.isCancelled { return SettleOutcome(state: .cancelled, evidence: evidence) }

            guard let activity = await session.pageActivity() else {
                return SettleOutcome(
                    state: Task.isCancelled ? .cancelled : .ranLow,
                    evidence: evidence
                )
            }

            // Accumulate the evidence the second press will be judged on.
            if session.didStartProvisionalAfterPress {
                evidence.navigationStarted = true
            }
            if let signature = preSubmitSignature, !activity.showsSamePage(as: signature) {
                evidence.pageChanged = true
                if recorder.responseMovementMs == nil {
                    recorder.responseMovementMs = recorder.elapsedMs()
                }
            }
            if activity.isLoading {
                evidence.isLoading = true
            }
            if activity.isAnswering {
                evidence.showsValidation = activity.showsFieldError
                evidence.statesOutcome = activity.statesOutcome
            }

            switch watch.observe(activity, at: clock.elapsedSeconds) {
            case .answered:
                recorder.verdictVisibleMs = recorder.elapsedMs()
                // A brief bounded settle so late-rendered detail makes it into
                // the capture — and only after wording actually exists.
                _ = await pause(.milliseconds(600))
                return SettleOutcome(state: .answered, evidence: evidence)

            case .pressAgain:
                if SubmitGate.mayPressAgain(evidence) {
                    check.appendLog(LogEntry(
                        message: "Nothing from the page \(Int(stallPolicy.resubmitAfter))s after submitting, and the evidence proves nothing began — pressing once more",
                        level: .warning
                    ))
                    onStall?(.pressedAgain, check)
                    let again = await armedPress(session: session)
                    check.appendLog(LogEntry(
                        message: againResultLine(again),
                        level: again.isPressed ? .info : .warning
                    ))
                    // One second press per attempt; from here only silence
                    // moves the card to the back.
                } else {
                    check.appendLog(LogEntry(
                        message: "Cannot prove the first press went nowhere — no second press, to avoid a duplicate paid search",
                        level: .warning
                    ))
                    onStall?(.ambiguousNoPress, check)
                    return SettleOutcome(state: .ambiguous, evidence: evidence)
                }

            case .sendToBack:
                check.appendLog(LogEntry(
                    message: "Still nothing \(Int(stallPolicy.requeueAfter))s after the second press and no traffic to the server — moving this card to the back of the run",
                    level: .warning
                ))
                onStall?(.sentToBack, check)
                return SettleOutcome(state: .stalled, evidence: evidence)

            case .moving, .waiting:
                break
            }

            guard await pause(Self.settlePollInterval) else {
                return SettleOutcome(state: .cancelled, evidence: evidence)
            }
        }

        return SettleOutcome(state: .ranLow, evidence: evidence)
    }

    private func againResultLine(_ result: SubmitPressResult) -> String {
        switch result {
        case .pressed(let method): return "Second press sent via \(method)"
        case .possiblySent: return "Second press may have started a request — watching only, no third press"
        case .notFound: return "Second press could not find the button"
        case .failed(let detail): return "Second press failed: \(detail)"
        }
    }

    // MARK: - Page-classified failures

    /// Turns a page classification into the one outcome that matches it, sets
    /// the cooldown, and fails the check with honest wording.
    private func failForPage(
        _ category: ResponseCategory,
        check: VINCheck,
        retryAfter: TimeInterval?
    ) -> CheckOutcome {
        check.responseCategory = category
        let outcome: CheckOutcome
        let message: String
        switch category {
        case .forbiddenAccess:
            outcome = .forbiddenAccess
            message = "PPSR refused the request (access denied) — no retry, the card stays in the queue"
        case .rateLimited:
            outcome = .rateLimited
            message = "PPSR is rate-limiting requests — the run pauses and the card stays in the queue"
        case .challengeRequired:
            outcome = .challengeRequired
            message = "PPSR is showing a human check — automation cannot proceed, the card stays in the queue"
        case .consentRequired:
            outcome = .consentRequired
            message = "A consent screen is blocking the form — a human is required, the card stays in the queue"
        case .maintenance:
            outcome = .maintenance
            message = "PPSR is under maintenance — the run pauses and the card stays in the queue"
        case .serverError:
            outcome = .serverError
            message = "PPSR returned a server error — the card stays in the queue"
        case .redirectBlocked:
            outcome = .redirectBlocked
            message = "PPSR redirected somewhere the app will not follow — the card needs user action"
        default:
            outcome = .resultUnreadable
            message = "The page could not be used — the card stays in the queue"
        }
        failCheck(check, message: message)
        if let cooldownCategory = outcome.cooldownCategory {
            let duration = CooldownPolicy.cooldown(for: cooldownCategory, retryAfter: retryAfter)
            if duration > 0 {
                CooldownController.shared.note(duration: duration, reason: category.rawValue)
                check.appendLog(LogEntry(
                    message: "Cooldown: no new checks start for \(Int(duration))s (\(category.rawValue))",
                    level: .warning
                ))
            }
        }
        return outcome
    }

    private func noteConnectionBackoff() {
        consecutiveConnectionFailures += 1
        let backoff = CooldownPolicy.connectionBackoff(failures: consecutiveConnectionFailures)
        CooldownController.shared.note(duration: backoff, reason: "Connection loss")
        checkCooldownLog(backoff)
    }

    private func checkCooldownLog(_ backoff: TimeInterval) {
        onLog?("Connection backoff: next launch in \(Int(backoff))s", .warning)
    }

    private func advanceTo(_ status: CheckStatus, check: VINCheck, message: String) {
        guard !check.isResolved else { return }
        check.status = status
        check.phaseName = message
        check.phaseChangedAt = Date()
        check.appendLog(LogEntry(message: message, level: status == .completed ? .success : .info))
    }

    private func failCheck(_ check: VINCheck, message: String) {
        guard !check.isResolved else { return }
        check.status = .failed
        check.errorMessage = message
        check.completedAt = Date()
        check.appendLog(LogEntry(message: "ERROR: \(message)", level: .error))
    }

    /// Records what the page actually was, for any dead end reached before a
    /// card is submitted.
    ///
    /// Deliberately generous limits: the whole point is to tell a notification
    /// page from a redesign without another run, and a 500-character prefix of
    /// a modern page is all wrapper markup. Only ever called before card values
    /// are entered, so no card data can reach a log through here.
    private func logFullPageSnapshot(session: PPSRWebSession, check: VINCheck) async {
        let dump = await session.dumpPageStructure()
        check.appendLog(LogEntry(message: "DIAGNOSTIC SNAPSHOT: \(String(dump.prefix(1000)))", level: .info))

        let content = await session.getPageContent()
        if !content.isEmpty {
            check.appendLog(LogEntry(message: "PAGE TEXT: \(String(content.prefix(800)))", level: .info))
        }

        let url = await session.getCurrentURL()
        check.appendLog(LogEntry(message: "CURRENT URL: \(url)", level: .info))
    }

    /// The one capture a check keeps: the response page, cropped to the verdict,
    /// plus a wider context shot and a record of where it all came from.
    private func captureResultScreenshot(
        session: PPSRWebSession,
        check: VINCheck,
        step: String,
        note: String,
        autoResult: DebugScreenshot.AutoDetectedResult,
        sawOutcomeWording: Bool
    ) async {
        guard debugMode else { return }

        // What the page said decides what the crop aims at.
        let focus = PPSRWebSession.verdictFocus(for: autoResult)

        // A manual crop still wins, for a page the automatic search cannot read.
        var region: CGRect?
        var framing = CaptureFraming.viewport
        var ceiling = focus.maxRegionHeight
        if screenshotCropRect != .zero {
            region = screenshotCropRect
            framing = .manualCrop
            ceiling = PPSRWebSession.VerdictFocus.outcomeBlock.maxRegionHeight
        } else if let located = await session.locateVerdictRegion(focus: focus) {
            region = located.rect
            framing = Self.framing(for: located.source)
        }

        guard let image = await session.captureRegion(region, maxHeight: ceiling) else {
            check.appendLog(LogEntry(message: "DEBUG: verdict capture failed at step '\(step)'", level: .warning))
            return
        }

        let stored = image.compressedForStorage(quality: 0.85)

        // The wider shot is the close-up's own context, so it is taken from the
        // same page in the same moment. Kept deliberately small: it exists to be
        // glanced at, not read, and a run keeps hundreds of these.
        let context = await session.captureRegion(nil, maxHeight: ceiling)?
            .downsampled(toWidth: 360)
            .compressedForStorage(quality: 0.6)

        let provenance = CaptureProvenance(
            pageURL: await session.getCurrentURL(),
            pageTitle: await session.getPageTitle(),
            capturedAt: Date(),
            region: region ?? .zero,
            framing: framing,
            imageSignature: CaptureProvenance.signature(for: stored),
            sawOutcomeWording: sawOutcomeWording,
            pageZoomLabel: session.appliedZoomLabel,
            browserIdentityLabel: session.appliedIdentityLabel,
            trackingProtectionLabel: session.appliedProtectionLabel
        )

        // An unproven photo cannot carry a verdict. The check's own outcome is
        // untouched — that is decided by the page text and still stands — but the
        // photo is recorded as no verdict, so nothing downstream treats it as
        // evidence until it has been looked at.
        let provenResult = provenance.isOriginConfirmed ? autoResult : .unknown
        if !provenance.isOriginConfirmed {
            check.appendLog(LogEntry(
                message: "DEBUG: verdict photo unproven (\(provenance.unconfirmedReason ?? "origin not confirmed")) — recorded as no verdict for review",
                level: .warning
            ))
        }

        let screenshot = DebugScreenshot(
            stepName: step,
            cardDisplayNumber: check.card.displayNumber,
            cardId: check.card.id,
            vin: check.vin,
            email: check.email,
            image: stored,
            note: note,
            autoDetectedResult: provenResult,
            provenance: provenance,
            contextImage: context
        )
        onScreenshot?(screenshot)
        check.appendLog(LogEntry(
            message: "DEBUG: verdict captured at '\(step)' — \(provenResult.rawValue) framing, focus \(framing.rawValue), 1.00x, context shot \(context == nil ? "unavailable" : "kept")",
            level: .info
        ))
    }

    /// Maps where the region came from onto how the photo was framed.
    private nonisolated static func framing(
        for source: PPSRWebSession.VerdictRegionSource
    ) -> CaptureFraming {
        switch source {
        case .debtWord: .verdictWord
        case .outcomePhrase: .outcomePhrase
        case .viewport: .viewport
        }
    }

    private func performDoHPreflight(check: VINCheck) async {
        guard let host = PPSRWebSession.targetURL.host else { return }
        let controller = NetworkController.shared
        guard controller.mode == .encryptedDNS else {
            check.appendLog(LogEntry(
                message: "DNS preflight skipped — the selected route owns name resolution",
                level: .info
            ))
            return
        }

        // Under Rotate the resolver that answers is whichever the shuffle
        // landed on, so the log names it from the answer rather than from the
        // setting — that line is the only record of which resolver a check used.
        let label = controller.dnsResolverLabel
        check.appendLog(LogEntry(
            message: "DoH preflight: resolving \(host) via the active \(label) route",
            level: .info
        ))
        if let result = await controller.resolveAsRouteWould(hostname: host) {
            let address = result.addresses.first ?? "?"
            let who = result.resolverName ?? label
            check.appendLog(LogEntry(message: "DoH resolved: \(address) via \(who) in \(result.latencyMs)ms", level: .success))
            onLog?("DoH: \(host) → \(address) via \(who) (\(result.latencyMs)ms)", .info)
        } else {
            check.appendLog(LogEntry(message: "Active DoH resolver did not answer", level: .warning))
            onLog?("DoH preflight unavailable via \(label)", .warning)
        }
    }

    /// A page snippet, kept as the page wrote it.
    ///
    /// This used to blank out any long run of digits before a snippet reached
    /// an alert or a card's history, on the grounds that a decline page can
    /// echo the card number back. It can — and that echo is the most useful
    /// line in the whole snippet, because it says which card the page thought
    /// it was refusing. Blanking it turned every unusual-result report into
    /// prose with a hole where the evidence was, and the digits were the user's
    /// own card in the user's own app the entire time.
    ///
    /// Kept as a named passthrough rather than deleted at its two call sites:
    /// the name is where the decision is written down, and a future change that
    /// wants to trim these snippets has one place to do it.
    static func scrubPersistentSnippet(_ snippet: String) -> String {
        snippet
    }
}

private extension SubmitPressResult {
    var isPressed: Bool {
        if case .pressed = self { return true }
        return false
    }
}
