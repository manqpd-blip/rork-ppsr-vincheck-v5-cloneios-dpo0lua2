import Foundation
import UIKit

/// Processes cards through BoatFacts: the $15 hull report.
///
/// Built on the same end-to-end discipline — and the same lane-pool shape —
/// as `AutomationEngine` (PPSR): a MainActor dispatcher hands cards from the
/// queue to up to `effectiveConcurrency` concurrent workers, each driving its
/// own `PPSRWebSession` through one report. Two attempts never share a
/// WebView, because two checks on one page can fill one card's form and press
/// another's submit. Driven by the shared `PPSRWebSession` with DoH
/// preflight, route fallback tagging, cooldown pacing, bounded fill retries,
/// full pre-submit read-back of standard and extra fields, `StallWatch` +
/// `SubmitGate` swallowed-click rescue, confirmed-send grace window, a
/// complete-form gate that refuses to believe a verdict worded over a form
/// still missing field values, and post-verdict render settling before proof
/// capture. A proving run always
/// keeps to one card in flight.
@MainActor
final class BoatFactsRunner {
    struct Tally: Sendable, Equatable {
        var paid = 0
        var declined = 0
        var failed = 0
        var undetermined = 0

        var total: Int { paid + declined + failed + undetermined }
    }

    private(set) var tally = Tally()

    /// Set when the first card in a multi-card batch hits an unrecoverable
    /// front-door refusal before payment, stopping the batch cleanly.
    private(set) var abortReason: String?

    var onLog: ((String, LogEntry.Level) -> Void)?
    /// The live trace a BoatFacts test check watches — every phase, fill
    /// verdict, re-check, press and wording match, with the page's own words
    /// when a verdict never arrived. The flow log exports the same lines.
    var onTrace: ((WayTraceLine) -> Void)?
    /// Called after a card settles, for saving and progress.
    var onCardFinished: ((TestCard) -> Void)?
    /// Called with `true` when an attempt enters flight and `false` when it ends,
    /// keeping `activeTestCount` and pause/stop UI accurate.
    var onCardInFlightChanged: ((Bool) -> Void)?
    /// Per-card in-flight bookkeeping so the UI can show each BoatFacts
    /// session separately (PPSR-style), and refuse a second tap on a card
    /// already mid-report.
    var onCardFlight: ((TestCard, Bool) -> Void)?
    /// Told what the page is doing right now, for the live view.
    var onPhase: ((String) -> Void)?
    /// Per-card phase line so concurrent sessions keep their own progress.
    var onCardPhase: ((TestCard, String) -> Void)?
    /// Called once the report form is fully drawn in front of the run — the
    /// moment the headful live watch is allowed to pop up, mirroring the
    /// PayWay runner's own callback.
    var onPageReady: (() -> Void)?
    /// A framed result photo, for the debug album.
    var onProofScreenshot: ((DebugScreenshot) -> Void)?

    /// Where a record goes. The store by default; tests replace this.
    var recordSink: (BoatFactsRecord) -> Void = { BoatFactsRecordStore.shared.append($0) }

    /// Builds the one page session an attempt runs in. Injectable so a test
    /// never touches the real page.
    var makeSession: (Int) -> PPSRWebSession = {
        let session = PPSRWebSession()
        session.label = "boatfacts \($0)"
        return session
    }

    /// Where the report request's email comes from — the same pool the PPSR
    /// checks draw from. Set by the view model.
    var makeEmail: () -> String = { "" }

    /// Counts attempts across the run, so each one presents a fresh page.
    private var attemptCount = 0

    /// How far the dispatcher has reached into the current batch's queue.
    private var nextCardIndex = 0
    /// How many cards the current batch holds, for the front-door refusal rule.
    private var batchCardCount = 0

    /// Consecutive page-load connection failures, for bounded cooldown backoff.
    private var consecutiveConnectionFailures = 0

    /// True when this run exists to prove a check can complete.
    var isProvingRun = false

    /// Per-check form readiness timeout from Settings (settle after a real press
    /// keeps at least `settleBudget` so a live payment is never cut short).
    var formTimeout: TimeInterval = AutomationEngine.defaultTimeout

    /// Shared stall policy from Settings for proven-safe second-press rescue.
    var stallPolicy: StallPolicy = .default

    /// Custom crop rectangle from Settings for proof captures (`.zero` uses automatic framing).
    var screenshotCropRect: CGRect = .zero

    /// The lanes running right now, oldest first. Every attempt builds its
    /// own session and is removed from here the moment its page is torn down;
    /// two attempts never share one.
    private var activeSessions: [PPSRWebSession] = []

    /// The lane the live view photographs — the oldest session still standing.
    /// Nil between cards, whenever nothing is running, and in headless runs,
    /// where the watch is suppressed entirely.
    var currentSession: PPSRWebSession? { activeSessions.first }

    /// Most lanes the pool will ever build — the same ceiling the PPSR engine
    /// measures against, so both registers offer the same concurrency.
    static let maxLanes = AutomationEngine.maxLanes

    /// How many concurrent reports the caller wants. Clamped by
    /// `effectiveConcurrency` before any lane is built.
    var maxConcurrency: Int = PersistenceService.defaultConcurrency

    /// Concurrency the pool can actually honour. A proving run always keeps
    /// one card in flight — one $15 charge at a time, by definition.
    var effectiveConcurrency: Int {
        isProvingRun ? 1 : max(1, min(maxConcurrency, Self.maxLanes))
    }

    /// Immediately aborts any in-flight WebView work and tears down every
    /// active lane when the user holds Stop (`stopQueueNow()`).
    func abortCurrentAttempt() {
        for session in activeSessions {
            session.abortInFlightWork()
            session.tearDown()
        }
        activeSessions.removeAll()
    }

    func snapshot() async -> UIImage? {
        guard let session = currentSession else { return nil }
        return await session.captureRegion(nil, maxHeight: 1200)
    }

    /// One line saying what the page shows right now, or nil between cards.
    func pageSummaryLine() async -> String? {
        guard let session = currentSession else { return nil }
        let title = await session.getPageTitle()
        let content = await session.getPageContent()
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return title }
        return "\(title) — \(trimmed.prefix(120))"
    }

    /// The fixed price of one hull report.
    nonisolated static let amount: Double = 15.0
    nonisolated static let amountLabel = "$15.00"

    /// The submit wordings the BoatFacts page is known to use. The live page's
    /// own button is an `input type=submit` with the value "Get Report", so
    /// the verified wording leads. The main-form fallback is on behind them,
    /// so a renamed button never strands a run.
    nonisolated static let submitPhrases = [
        "get report", "submit", "buy now", "pay now", "check boat", "search",
    ]

    /// Word pairs where both must appear in the button's text — the partial
    /// match behind the verified "get report".
    nonisolated static let submitPartialPairs = [["get", "report"]]

    /// The card-type value the page's select expects, mapped from the app's
    /// own brands. The page offers exactly Visa, MasterCard and AmericanExpress.
    nonisolated static func cardTypeValue(for brand: CardBrand) -> String {
        switch brand {
        case .visa: "Visa"
        case .mastercard: "MasterCard"
        case .amex: "AmericanExpress"
        // A brand the page does not offer (JCB, Discover, Diners, UnionPay)
        // still has to pick one: Visa, the type the bank is most likely to
        // accept the number as. A wrong pick surfaces as the page's own
        // validation error before anything is pressed — no money is sent.
        default: "Visa"
        }
    }

    /// The page's own email validator, verified against the live page's
    /// client-side validation metadata: an allowed local part, an allowed
    /// domain, and at least one dot-separated suffix of 2–10 letters.
    private nonisolated static let pageEmailPattern =
        "^[a-zA-Z0-9._-]+@[a-zA-Z0-9-]+(\\.[a-zA-Z]{2,10})+$"

    /// A plain address the page is known to accept, used when a pool address
    /// cannot be shaped into one the page's validator will pass.
    nonisolated static let fallbackEmail = "james.reports@example.com"

    /// Shapes an email into one the BoatFacts page will accept.
    ///
    /// Pool addresses can carry a `+tag` subaddress (and, rarely, characters
    /// outside the page's allowed sets). The live page rejects those
    /// client-side — "Email Address is not valid." — and a form that fails its
    /// own validation is never allowed to reach the press, so the whole check
    /// dies with nothing sent. The tag is dropped first (the mail still
    /// arrives at the same inbox), characters the page refuses are removed
    /// next, and if neither rescue fits the page's pattern a plain known-good
    /// address is used instead.
    nonisolated static func sanitizedEmail(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = trimmed.firstIndex(of: "@") else { return fallbackEmail }
        var local = String(trimmed[..<at])
        var domain = String(trimmed[trimmed.index(after: at)...])

        // Drop any "+tag" subaddress: everything from the first '+' to the
        // end of the local part.
        if let plus = local.firstIndex(of: "+") {
            local = String(local[..<plus])
        }

        // Remove characters the page's validator does not allow.
        let localAllowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyz"
                + "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"
        )
        let domainAllowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyz"
                + "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-."
        )
        local.unicodeScalars.removeAll { !localAllowed.contains($0) }
        domain.unicodeScalars.removeAll { !domainAllowed.contains($0) }

        let candidate = "\(local)@\(domain)"
        return matchesPageEmailPattern(candidate) ? candidate : fallbackEmail
    }

    private nonisolated static func matchesPageEmailPattern(_ value: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pageEmailPattern) else { return false }
        let range = NSRange(value.startIndex..., in: value)
        return regex.firstMatch(in: value, range: range) != nil
    }

    /// The page's "Your Details" block: a first name and a postcode the
    /// report confirmation is addressed to. The email comes from the same
    /// pool the PPSR checks draw from; the name and postcode are ordinary
    /// filler the page requires but never acts on.
    nonisolated static let firstName = "James"
    nonisolated static let postcode = "2000"
    /// Used when a card carries no cardholder name of its own.
    nonisolated static let fallbackCardholderName = "Card Holder"

    /// The page a report is bought from; the hull number travels in it.
    nonisolated static func detailsURL(for hin: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "www.boatfacts.com.au"
        parts.path = "/Payment/DetailsBoat"
        parts.queryItems = [
            URLQueryItem(name: "vin", value: hin),
            URLQueryItem(name: "IdentificationType", value: "boat"),
        ]
        return parts.url
    }

    /// How long one attempt may take, all up.
    private static let attemptBudget: TimeInterval = 210
    /// How long the page has to name a verdict after the press.
    private static let settleBudget: TimeInterval = 120
    /// Extra settle grace after a confirmed or possibly-sent press expires,
    /// matching `AutomationEngine.confirmedSendGrace`.
    private static let confirmedSendGrace: TimeInterval = 12
    /// Poll cadence while watching the response page after submission.
    private static let settlePollInterval: Duration = .milliseconds(400)

    private func pause(_ duration: Duration) async -> Bool {
        do {
            try await Task.sleep(for: duration)
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    private func noteCooldown(for category: ResponseCategory, retryAfter: TimeInterval?, log: (String, LogEntry.Level) -> Void) {
        let duration = CooldownPolicy.cooldown(for: category, retryAfter: retryAfter)
        guard duration > 0 else { return }
        CooldownController.shared.note(duration: duration, reason: category.rawValue)
        log("Cooldown: pausing new checks for \(Int(duration))s (\(category.rawValue))", .warning)
    }

    private func noteConnectionBackoff(log: (String, LogEntry.Level) -> Void) {
        consecutiveConnectionFailures += 1
        let backoff = CooldownPolicy.connectionBackoff(failures: consecutiveConnectionFailures)
        CooldownController.shared.note(duration: backoff, reason: "Connection loss")
        log("Connection backoff: next launch in \(Int(backoff))s", .warning)
    }

    /// Runs every card through the report page, up to `effectiveConcurrency`
    /// at a time, until done, paused, stopped or cancelled. Opens directly onto
    /// the first card's session rather than burning a duplicate front-door
    /// probe load beforehand.
    ///
    /// The shape is `AutomationEngine`'s: one MainActor dispatcher walks the
    /// queue and feeds a task group, never more live attempts than lanes, and
    /// every attempt builds its own session. Pause, cooldown pacing and the
    /// abort rule live here, before a card is ever handed out; a check already
    /// in flight is a payment already pressed, so it always runs to its record.
    func run(
        cards: [TestCard],
        isPaused: () -> Bool,
        isStopped: () -> Bool
    ) async -> Tally {
        tally = Tally()
        abortReason = nil
        nextCardIndex = 0
        // Tear down any orphaned sessions from a previous aborted run so a
        // fresh start never inherits stray WebViews that look like "extra"
        // BoatFacts charges.
        for session in activeSessions {
            session.tearDown()
        }
        activeSessions.removeAll()

        // Deduplicate by card id — a duplicated list was one way a single-card
        // start could silently charge the same card (or neighbours) many times.
        var seenIDs = Set<String>()
        let uniqueCards = cards.filter { seenIDs.insert($0.id).inserted }
        if uniqueCards.count != cards.count {
            onLog?(
                "BoatFacts dropped \(cards.count - uniqueCards.count) duplicate card id(s) from the run list",
                .warning
            )
        }
        batchCardCount = uniqueCards.count
        guard !uniqueCards.isEmpty else { return tally }

        let laneCount = min(effectiveConcurrency, uniqueCards.count)
        onLog?(
            "BoatFacts starting \(uniqueCards.count) report\(uniqueCards.count == 1 ? "" : "s") "
                + "— up to \(laneCount) isolated page session\(laneCount == 1 ? "" : "s") at once",
            .info
        )
        for (index, card) in uniqueCards.enumerated() {
            onLog?(
                "BoatFacts queue \(index + 1)/\(uniqueCards.count): \(card.brand.rawValue) \(CardDigits.grouped(card.number))",
                .info
            )
        }

        await withTaskGroup(of: Void.self) { group in
            var running = 0

            while true {
                if isStopped() || Task.isCancelled || abortReason != nil { break }

                if nextCardIndex >= uniqueCards.count {
                    // Nothing left to start. Whatever is still in flight is a
                    // payment already pressed — drain the group one task at a
                    // time and let every one of them land its record.
                    guard running > 0 else { break }
                    await group.next()
                    running -= 1
                    continue
                }

                while isPaused() && !isStopped() && !Task.isCancelled {
                    guard await pause(.milliseconds(300)) else { break }
                }
                if isStopped() || Task.isCancelled { break }

                // Shared cooldown pacing with PPSR: wait out rate-limit,
                // server-error or connection holds before starting the next
                // paid check.
                var loggedCooldown = false
                while !isProvingRun && CooldownController.shared.isActive && !isStopped() && !Task.isCancelled {
                    while isPaused() && !isStopped() && !Task.isCancelled {
                        guard await pause(.milliseconds(300)) else { break }
                    }
                    if isStopped() || Task.isCancelled { break }
                    let remaining = Int(CooldownController.shared.remaining.rounded(.up))
                    onPhase?("Cooling down (\(max(1, remaining))s remaining)")
                    if !loggedCooldown {
                        loggedCooldown = true
                        onLog?(
                            "Cooling down for \(max(1, remaining))s (\(CooldownController.shared.reason ?? "rate limit")) before the next BoatFacts check",
                            .info
                        )
                    }
                    guard await pause(.milliseconds(400)) else { break }
                }
                if isStopped() || Task.isCancelled { break }

                // The pool is full — wait for a lane to land before starting
                // the next card, exactly as the engine waits for one.
                if running >= laneCount {
                    await group.next()
                    running -= 1
                    continue
                }

                let card = uniqueCards[nextCardIndex]
                nextCardIndex += 1
                running += 1
                let label = "\(card.brand.rawValue) \(CardDigits.grouped(card.number))"
                onPhase?("Starting \(label) (\(nextCardIndex)/\(uniqueCards.count))")
                onCardPhase?(card, "Starting report \(nextCardIndex)/\(uniqueCards.count)")
                group.addTask { @MainActor [weak self] in
                    guard let self else { return }
                    await self.process(card)
                    self.onCardFinished?(card)
                }
            }
            // Leaving the scope drains the group: in-flight paid attempts
            // always finish and record, whatever stopped the queue.
        }
        onPhase?("")
        return tally
    }

    /// Notes a front-door refusal — the page refused this batch before any
    /// payment could happen — and stops the batch cleanly when it deserves it.
    ///
    /// Two things must hold. Nothing in the run may yet have proved the door
    /// works: a paid or declined report means a payment reached the gateway
    /// and an answer came back, so a refusal after that is one attempt's own
    /// bad luck, not a door the run cannot pass. And there must be queue left
    /// to stop: a one-card batch has nothing to abandon, so its failure is
    /// recorded on the card and the run ends normally.
    private func noteFrontDoorRefusal(_ reason: String) {
        guard abortReason == nil else { return }
        guard tally.paid == 0, tally.declined == 0 else { return }
        guard nextCardIndex < batchCardCount else { return }
        abortReason = reason
    }

    /// One card, start to finish, in its own page lane. The only way a card
    /// is ever charged here.
    private func process(_ card: TestCard) async {
        onCardInFlightChanged?(true)
        onCardFlight?(card, true)
        let endBusy = card.beginBusy()
        defer {
            endBusy()
            onCardInFlightChanged?(false)
            onCardFlight?(card, false)
            onCardPhase?(card, "")
        }

        let shown = CardDigits.grouped(card.number)
        let reference = Self.makeReference()
        let attemptClock = Stopwatch()
        let startedAt = Date()
        let log: (String, LogEntry.Level) -> Void = { [weak self] (message: String, level: LogEntry.Level) in
            guard let self else { return }
            self.onLog?(message, level)
        }
        let trace: (WayTraceLine.Level, String) -> Void = { [weak self] (level: WayTraceLine.Level, text: String) in
            self?.onTrace?(WayTraceLine(atMs: attemptClock.elapsedMs, level: level, text: text))
        }
        /// Global header + this card's own progress line (PPSR-style).
        let phase: (String) -> Void = { [weak self] text in
            self?.onPhase?(text)
            self?.onCardPhase?(card, text)
        }

        // The hull identifier: a fresh, valid AU HIN per attempt, generated
        // and self-checked by the generator's own assertion.
        let hin = AUHIN.randomValid()
        guard let url = Self.detailsURL(for: hin) else {
            tally.failed += 1
            noteFrontDoorRefusal("The BoatFacts address could not be built")
            commit(
                card: card, hin: hin, reference: reference, startedAt: startedAt,
                outcome: .failed, detail: "The BoatFacts address could not be built",
                milliseconds: 0
            )
            log("\(card.brand.rawValue) \(shown) — nothing sent (the BoatFacts address could not be built)", .error)
            return
        }

        phase("Opening BoatFacts for \(hin)")
        trace(.phase, "Opening BoatFacts for \(hin) — \(url.absoluteString)")
        log(
            "BoatFacts \(Self.amountLabel) on \(card.brand.rawValue) \(shown) — hull \(hin), reference \(reference)",
            .info
        )

        guard let month = card.expiryMonthValue, let year = card.expiryFullYear else {
            tally.failed += 1
            commit(
                card: card, hin: hin, reference: reference, startedAt: startedAt,
                outcome: .failed, detail: "The expiry could not be read, so nothing was sent",
                milliseconds: 0
            )
            log("\(card.brand.rawValue) \(shown) — nothing sent (expiry unreadable)", .warning)
            return
        }

        attemptCount += 1
        let session = makeSession(attemptCount)
        session.onProgress = { [weak self] note in self?.onLog?(note, .info) }
        session.targetURL = url
        // The hull number travels in the address; the page may show no box
        // for it, so five fields is a whole form here.
        session.requiredFieldCount = 5
        session.submitExactPhrases = Self.submitPhrases
        session.submitPartialPairs = Self.submitPartialPairs
        session.pressMainFormSubmitAsFallback = true
        session.outcomePhrasesJSArray = BoatFactsWording.outcomePhrasesJSArray
        session.verdictWord = nil
        let identity = BrowserIdentitySettings.shared.claimForReport()
        session.adoptIdentity(identity)
        await session.adoptProtection(TrackingProtectionSettings.shared.level)
        trace(.note, "Browser identity: \(identity.label) · tracking protection: \(session.trackingLevel.displayName)")
        activeSessions.append(session)

        let effectiveFormBudget = max(AutomationEngine.minimumViableTimeout, formTimeout)
        let deadline = Deadline(seconds: max(Self.attemptBudget, effectiveFormBudget + Self.settleBudget))

        /// Ends this attempt as a failure where nothing was sent — the one
        /// shape every pre-press page problem is recorded in.
        func failNothingSent(detail: String, logLine: String) {
            tally.failed += 1
            session.tearDown()
            activeSessions.removeAll { $0 === session }
            commit(
                card: card, hin: hin, reference: reference, startedAt: startedAt,
                outcome: .failed, detail: detail,
                milliseconds: Double(attemptClock.elapsedMs)
            )
            log(logLine, .warning)
        }

        // Secure-DNS preflight when Encrypted DNS is the active connection route.
        await session.runDoHPreflightIfNeeded { note, level in
            log(note, level)
            trace(level == .warning ? .warning : .note, note)
        }
        if Task.isCancelled {
            failNothingSent(
                detail: "Stopped before BoatFacts began loading — nothing was sent",
                logLine: "\(card.brand.rawValue) \(shown) — stopped before page load (nothing sent)"
            )
            return
        }

        // MARK: Load, with one clean retry and lane healing

        var readyToContinue = false
        var lastReason = "The page was never loaded"
        var doorBlockedCategory: ResponseCategory?
        var connectionFailedAllAttempts = false

        for attempt in 1...2 {
            if Task.isCancelled { break }
            await session.adoptProtection(TrackingProtectionSettings.shared.level)
            await session.setUp()
            let outcome = await session.loadPage(timeout: min(max(30, effectiveFormBudget), 60))

            if let stamp = session.lastRouteStamp, !stamp.isPreferred {
                let fallbackNote = "Sent over the phone's own network — \(stamp.mode.displayName) was unavailable, and this result is tagged as a fallback"
                log(fallbackNote, .warning)
                trace(.warning, fallbackNote)
            }

            let classification = await session.classifyCurrentPage(allowResult: false)
            lastReason = classification.reason

            switch outcome {
            case .loaded(let loadedClass):
                consecutiveConnectionFailures = 0
                trace(.note, "Page load \(attempt): \(session.navigationRecord.summaryLine) — classified \(loadedClass.category.rawValue)")
                switch loadedClass.category {
                case .formPage:
                    if attemptCount == 1 {
                        log("BoatFacts reached — the report form is up. Every check costs \(Self.amountLabel).", .info)
                    }
                    readyToContinue = true
                case .challengeRequired, .consentRequired:
                    readyToContinue = true
                case .forbiddenAccess, .rateLimited, .maintenance, .serverError, .redirectBlocked:
                    lastReason = loadedClass.reason
                    doorBlockedCategory = loadedClass.category
                default:
                    lastReason = loadedClass.reason
                }
            case .failed:
                let httpSuffix = session.lastHTTPStatusCode.map { " (HTTP \($0))" } ?? ""
                lastReason = (session.lastNavigationError ?? "the load failed") + httpSuffix
                if attempt == 2 {
                    connectionFailedAllAttempts = true
                }
            }

            if readyToContinue || doorBlockedCategory != nil || Task.isCancelled { break }

            log(
                "BoatFacts page load \(attempt)/2 did not produce the form — \(lastReason)",
                .warning
            )
            trace(.warning, "Page load \(attempt)/2 did not produce the form: \(lastReason)")
            if attempt == 1 {
                let shieldSettings = TrackingProtectionSettings.shared
                let priorShield = shieldSettings.level.displayName
                if shieldSettings.dropBackFromMaximumIfNeeded() {
                    let dropNote = "Tracking protection stepped down from \(priorShield) to \(shieldSettings.level.displayName) before retrying the BoatFacts load"
                    log(dropNote, .warning)
                    trace(.warning, dropNote)
                }
                session.tearDown()
                guard await pause(.seconds(1)) else { break }
            }
        }

        if !readyToContinue {
            if Task.isCancelled {
                failNothingSent(
                    detail: "Stopped while loading BoatFacts — nothing was sent",
                    logLine: "\(card.brand.rawValue) \(shown) — stopped during page load (nothing sent)"
                )
                return
            }
            if let blocked = doorBlockedCategory {
                noteCooldown(for: blocked, retryAfter: session.lastRetryAfter, log: log)
            } else if connectionFailedAllAttempts {
                noteConnectionBackoff(log: log)
            }
            noteFrontDoorRefusal(lastReason)
            failNothingSent(
                detail: "The BoatFacts page would not load — \(lastReason)",
                logLine: "\(card.brand.rawValue) \(shown) — nothing sent (page would not load: \(lastReason))"
            )
            return
        }

        // A challenge on the door is answered by a person before anything
        // else happens.
        let doorClass = await session.classifyCurrentPage(allowResult: false)
        if doorClass.category == .challengeRequired || doorClass.category == .consentRequired {
            let answered = await handChallengeToPerson(
                session: session, card: card, shown: shown, reference: reference, log: log
            )
            if !answered {
                noteCooldown(for: doorClass.category, retryAfter: session.lastRetryAfter, log: log)
                noteFrontDoorRefusal("BoatFacts security check was not answered")
                session.tearDown()
                activeSessions.removeAll { $0 === session }
                tally.undetermined += 1
                commit(
                    card: card, hin: hin, reference: reference, startedAt: startedAt,
                    outcome: .undetermined,
                    detail: "BoatFacts showed a security check and nobody answered it. Nothing was sent.",
                    milliseconds: Double(attemptClock.elapsedMs)
                )
                log("\(card.brand.rawValue) \(shown) — the security check was never answered; nothing sent", .warning)
                return
            }
        }

        // MARK: Form readiness

        phase("Waiting for the report form")
        let formDeadline = Deadline(seconds: min(effectiveFormBudget, deadline.remainingSeconds))
        let readiness = await session.waitForFormReady(deadline: formDeadline)
        if let blocked = readiness.blockingCategory {
            noteCooldown(for: blocked, retryAfter: session.lastRetryAfter, log: log)
            noteFrontDoorRefusal("BoatFacts blocked the form (\(blocked.rawValue))")
            tally.failed += 1
            _ = await session.shredNow()
            activeSessions.removeAll { $0 === session }
            commit(
                card: card, hin: hin, reference: reference, startedAt: startedAt,
                outcome: .failed, detail: "The page could not become the form — \(blocked.rawValue)",
                milliseconds: Double(attemptClock.elapsedMs)
            )
            log("\(card.brand.rawValue) \(shown) — nothing sent (\(blocked.rawValue))", .warning)
            return
        }
        guard readiness.found >= session.requiredFieldCount, !Task.isCancelled else {
            if !Task.isCancelled {
                let shieldSettings = TrackingProtectionSettings.shared
                let priorShield = shieldSettings.level.displayName
                if shieldSettings.dropBackFromMaximumIfNeeded() {
                    log(
                        "Tracking protection stepped down from \(priorShield) to \(shieldSettings.level.displayName) so the BoatFacts form can render",
                        .warning
                    )
                }
            }
            let detail = Task.isCancelled
                ? "Stopped while waiting for the BoatFacts form — nothing was sent"
                : "The report form did not render: \(readiness.found) of \(session.requiredFieldCount) fields. Missing: \(readiness.missing.joined(separator: ", "))"
            let logLine = Task.isCancelled
                ? "\(card.brand.rawValue) \(shown) — stopped before form rendered (nothing sent)"
                : "\(card.brand.rawValue) \(shown) — nothing sent (form incomplete: \(readiness.missing.joined(separator: ", ")))"
            tally.failed += 1
            _ = await session.shredNow()
            activeSessions.removeAll { $0 === session }
            commit(
                card: card, hin: hin, reference: reference, startedAt: startedAt,
                outcome: .failed,
                detail: detail,
                milliseconds: Double(attemptClock.elapsedMs)
            )
            log(logLine, .warning)
            return
        }

        // The form is fully drawn — the live watch may pop up now, on
        // whatever screen the user is looking at.
        onPageReady?()

        // MARK: Verified fills (with bounded retry, matching PPSR)

        phase("Filling the report form")
        let email = Self.sanitizedEmail(makeEmail())

        // MARK: The page's own extra fields first (with bounded retry)
        //
        // Verified on the live page: a "Your Details" block (first name,
        // postcode, email — filled below), a card-type select, a name-on-card
        // box, and a terms checkbox. The page's own validation requires every
        // one of them, so a missing or refusing one is a page that cannot be
        // paid — and nothing is pressed.
        //
        // These go in before the card boxes on purpose: the card-type select
        // must be sitting on the right brand before the page's own validators
        // look at the security code (four digits for Amex, three for the
        // rest), and a validator firing on a half-filled form can block the
        // press outright.
        let cardType = Self.cardTypeValue(for: card.brand)
        if ![CardBrand.visa, .mastercard, .amex].contains(card.brand) {
            log("\(card.brand.rawValue) \(shown) — the page offers no \(card.brand.rawValue) card type; selecting Visa", .info)
        }
        let holderName = (card.billing?.cardholderName ?? "")
            .trimmingCharacters(in: .whitespaces)
        let extras: [(label: String, id: String, kind: PPSRWebSession.ExtraFieldKind, value: String)] = [
            ("first name", "Name", .text, Self.firstName),
            ("postcode", "PostCode", .text, Self.postcode),
            ("card type", "CardType", .select, cardType),
            ("name on card", "NameOnCard", .text, holderName.isEmpty ? Self.fallbackCardholderName : holderName),
            ("terms agreement", "AcceptsTerms", .checkbox, ""),
        ]
        for extra in extras {
            if Task.isCancelled {
                failNothingSent(
                    detail: "Stopped while filling BoatFacts details — nothing was sent",
                    logLine: "\(card.brand.rawValue) \(shown) — stopped during details fill (nothing sent)"
                )
                return
            }
            let result = await session.fillExtraFieldWithRetry(
                id: extra.id,
                value: extra.value,
                kind: extra.kind,
                deadline: deadline
            ) { attempt, retryResult in
                let reason = Self.fillResultLine(retryResult)
                log("\(extra.label) attempt \(attempt)/3: \(reason)", .warning)
                trace(.warning, "Retry \(extra.label) (\(extra.id)) attempt \(attempt)/3: \(reason)")
            }
            trace(Self.traceLevel(for: result), "Fill \(extra.label) (\(extra.id)): \(Self.fillResultLine(result))")
            switch result {
            case .verified:
                continue
            case .notFound:
                failNothingSent(
                    detail: "The \(extra.label) field could not be found — nothing was sent",
                    logLine: "\(card.brand.rawValue) \(shown) — nothing sent (\(extra.label) field missing)"
                )
                return
            case .rejected:
                failNothingSent(
                    detail: "The \(extra.label) field refused its value — nothing was sent",
                    logLine: "\(card.brand.rawValue) \(shown) — nothing sent (\(extra.label) value rejected)"
                )
                return
            case .failed(let why):
                failNothingSent(
                    detail: "The \(extra.label) field could not be reached — nothing was sent",
                    logLine: "\(card.brand.rawValue) \(shown) — nothing sent (\(extra.label) field unreachable: \(why))"
                )
                return
            }
        }

        // MARK: The shared standard fields (with bounded retry, matching PPSR)
        let values: [(FormField, String)] = [
            (.email, email),
            (.cardNumber, card.number.filter(\.isNumber)),
            (.expMonth, String(format: "%02d", month)),
            (.expYear, String(format: "%02d", year % 100)),
            (.cvv, card.cvv.filter(\.isNumber)),
        ]
        var filled: [FormField: String] = [:]
        for (field, value) in values {
            if Task.isCancelled {
                failNothingSent(
                    detail: "Stopped while filling the BoatFacts form — nothing was sent",
                    logLine: "\(card.brand.rawValue) \(shown) — stopped during form fill (nothing sent)"
                )
                return
            }
            let result = await session.fillWithRetry(field, value: value, deadline: deadline) { attempt, retryResult in
                let reason = Self.fillResultLine(retryResult)
                log("\(field.displayName) attempt \(attempt)/3: \(reason)", .warning)
                trace(.warning, "Retry \(field.displayName) attempt \(attempt)/3: \(reason)")
            }
            trace(Self.traceLevel(for: result), "Fill \(field.displayName): \(Self.fillResultLine(result))")
            switch result {
            case .verified:
                filled[field] = value
            case .notFound:
                failNothingSent(
                    detail: "The \(field.displayName) field could not be found — nothing was sent",
                    logLine: "\(card.brand.rawValue) \(shown) — nothing sent (\(field.displayName) field missing)"
                )
                return
            case .rejected:
                failNothingSent(
                    detail: "The \(field.displayName) field refused the value — nothing was sent",
                    logLine: "\(card.brand.rawValue) \(shown) — nothing sent (\(field.displayName) value rejected)"
                )
                return
            case .failed(let why):
                failNothingSent(
                    detail: "The \(field.displayName) field could not be reached (\(why)) — nothing was sent",
                    logLine: "\(card.brand.rawValue) \(shown) — nothing sent (\(field.displayName) field unreachable: \(why))"
                )
                return
            }
        }

        // The hull box last, tolerantly: it may not exist. The address
        // already carries the hull number either way.
        let vinFill = await session.fill(.vin, value: hin)
        trace(Self.traceLevel(for: vinFill), "Fill hull number (optional box): \(Self.fillResultLine(vinFill))")
        if case .verified = vinFill {
            filled[.vin] = hin
        } else {
            log("No hull-number box on the page — the address carries \(hin)", .info)
        }

        // MARK: Pre-submit re-check (standard + extra fields + pre-submit error scan)

        let recheck = await session.verifyFilledValues(intended: filled)
        trace(
            .note,
            "Pre-submit standard re-check: "
                + recheck
                    .sorted { $0.key.rawValue < $1.key.rawValue }
                    .map { "\($0.key.rawValue)=\(Self.checkLine($0.value))" }
                    .joined(separator: ", ")
        )
        let unsettledStandard = recheck.filter { (key, check) in
            guard filled[key] != nil else { return false }
            return check == .missing || check == .disabled || check == .mismatch
        }
        if !unsettledStandard.isEmpty {
            let names = unsettledStandard.map(\.key.displayName).sorted().joined(separator: ", ")
            failNothingSent(
                detail: "Refusing to submit — values changed on the page before payment: \(names)",
                logLine: "\(card.brand.rawValue) \(shown) — nothing sent (form changed before submit: \(names))"
            )
            return
        }

        let extraRecheck = await session.verifyExtraFields(
            intended: extras.map { (id: $0.id, value: $0.value, kind: $0.kind) }
        )
        trace(
            .note,
            "Pre-submit details re-check: "
                + extras
                    .map { "\($0.id)=\(Self.checkLine(extraRecheck[$0.id] ?? .missing))" }
                    .joined(separator: ", ")
        )
        let unsettledExtras = extras.filter { item in
            let check = extraRecheck[item.id] ?? .missing
            return check == .missing || check == .disabled || check == .mismatch
        }
        if !unsettledExtras.isEmpty {
            let names = unsettledExtras.map(\.label).joined(separator: ", ")
            failNothingSent(
                detail: "Refusing to submit — detail fields changed on the page before payment: \(names)",
                logLine: "\(card.brand.rawValue) \(shown) — nothing sent (detail fields changed before submit: \(names))"
            )
            return
        }

        let preSubmitErrors = await session.detectFieldErrors()
        if !preSubmitErrors.isEmpty {
            let joinedPre = preSubmitErrors.joined(separator: " | ")
            log("Field errors visible before BoatFacts submit: \(joinedPre)", .warning)
            trace(.warning, "Field errors visible before submit: \(joinedPre)")
        }

        if Task.isCancelled {
            failNothingSent(
                detail: "Stopped right before pressing BoatFacts submit — nothing was sent",
                logLine: "\(card.brand.rawValue) \(shown) — stopped before submit (nothing sent)"
            )
            return
        }

        // MARK: The page's own rules, before anything is pressed
        //
        // A POST that breaks one of them is answered with a bare redirect
        // back to a fresh, empty form — never a decline, never a charge.
        // Refusing to press names the problem instead of wiping the form.
        let preFlight = Self.preFlightProblems(
            cardNumber: card.number,
            cvv: card.cvv,
            cardType: cardType,
            expiryMonth: month,
            expiryYear: year
        )
        if !preFlight.isEmpty {
            let joined = preFlight.joined(separator: "; ")
            failNothingSent(
                detail: "The card details break the payment page's own rules (\(joined)) — pressing could only earn a silent refusal, so nothing was sent.",
                logLine: "\(card.brand.rawValue) \(shown) — nothing sent (the page would refuse these details: \(joined))"
            )
            trace(.failure, "Pre-flight refused the press: \(joined)")
            return
        }

        // MARK: One armed press

        phase("Pressing the BoatFacts button")
        let preSubmitSignature = await session.pageActivity()
        session.armPressObservation()
        var press = await session.pressSubmitButton()
        var locateAttempts = 1
        while case .notFound = press {
            guard locateAttempts < 3, deadline.hasRoom(for: 6), !Task.isCancelled else { break }
            locateAttempts += 1
            log("Submit button not found (attempt \(locateAttempts)/3) — re-scanning", .warning)
            guard await pause(.seconds(1)) else { break }
            session.armPressObservation()
            press = await session.pressSubmitButton()
        }
        switch press {
        case .pressed(let method):
            trace(.phase, "Submit pressed via \(method)")
            log("BoatFacts submit pressed via \(method)", .success)
        case .possiblySent:
            trace(.warning, "The press's answer was lost to a navigation — watching, no second press")
            log("The press may have started a request — watching for the result, no second press will be sent", .warning)
        case .notFound, .failed:
            trace(.failure, "No verified submit could be pressed — nothing was sent")
            session.endPressObservation()
            failNothingSent(
                detail: "The submit button could not be found or pressed — nothing was sent",
                logLine: "\(card.brand.rawValue) \(shown) — nothing sent (no submit button)"
            )
            return
        }

        // MARK: Settle (shared PageActivity + StallWatch + SubmitGate + confirmedSendGrace)

        phase("Waiting for BoatFacts to answer")
        var settleDeadline = Deadline(seconds: max(Self.settleBudget, effectiveFormBudget))
        let settleClock = Stopwatch()
        var watch = StallWatch(policy: stallPolicy, allowsSendToBack: false)
        var evidence = SubmitEvidence.none
        if case .pressed = press {
            evidence.clickReturned = true
        }
        var confirmedSendGraceArmed = false

        var verdict = ResultReading.unread
        var settleDetail = ""
        var pageLeftUnreadable = false
        var settleStatements: [String] = []
        var formRejectedMessage: String?
        var serverBounceBoxes: [String]?

        while !pageLeftUnreadable, !Task.isCancelled {
            if settleDeadline.hasExpired {
                let certainty = SubmitGate.certainty(evidence)
                if !confirmedSendGraceArmed,
                   certainty == .sent || certainty == .possiblySent || evidence.navigationStarted || evidence.isLoading {
                    confirmedSendGraceArmed = true
                    settleDeadline = Deadline(seconds: Self.confirmedSendGrace)
                    let graceNote = "Limit reached after the BoatFacts submit was sent — watching \(Int(Self.confirmedSendGrace))s more for the paid result"
                    log(graceNote, .warning)
                    trace(.warning, graceNote)
                } else {
                    break
                }
            }

            let statements = await session.outcomeStatements()
            settleStatements = statements
            verdict = BoatFactsWording.read(statements: statements)
            if verdict.verdict != .unread {
                evidence.statesOutcome = true
                if let phrase = verdict.phrase {
                    trace(.phase, "Verdict wording matched: \"\(phrase)\" — read as \(verdict.verdict == .pass ? "paid" : "declined")")
                }
                if let statement = verdict.statement {
                    trace(.note, "Result statement: \(statement)")
                }
                // Brief bounded render settle so late-painted receipt/decline styling
                // makes it into the proof capture, matching PPSR.
                _ = await pause(.milliseconds(600))
                break
            }

            let classNow = await session.classifyCurrentPage(allowResult: false)
            if settleClock.elapsedMs >= 1500, !session.isPageLoading {
                let fieldErrors = await session.detectFieldErrors()
                if !fieldErrors.isEmpty {
                    evidence.showsValidation = true
                    let errorVerdict = BoatFactsWording.read(statements: fieldErrors)
                    if errorVerdict.verdict != .unread {
                        verdict = errorVerdict
                        evidence.statesOutcome = true
                        if let phrase = verdict.phrase {
                            trace(.phase, "Validation/alert wording matched: \"\(phrase)\" — read as \(verdict.verdict == .pass ? "paid" : "declined")")
                        }
                        if let statement = verdict.statement {
                            trace(.note, "Alert statement: \(statement)")
                        }
                        _ = await pause(.milliseconds(600))
                        break
                    }
                    let joinedErrors = fieldErrors.joined(separator: "; ")
                    if !session.didStartProvisionalAfterPress || classNow.category == .formPage {
                        formRejectedMessage = joinedErrors
                        trace(.failure, "Form validation error on BoatFacts page: \(joinedErrors)")
                        break
                    }
                }
            }

            // MARK: The bounce check
            //
            // A POST the server refuses is answered with a bare redirect
            // back to a fresh, empty form — no wording, no error message.
            // The fills were verified before the press, so a form that came
            // back with every box we filled empty is the server's silent
            // refusal, and no verdict wording will ever arrive.
            if evidence.navigationStarted,
               settleClock.elapsedMs >= 1500,
               !session.isPageLoading,
               classNow.category == .formPage {
                let bounceStandard = await session.verifyFilledValues(intended: filled)
                let bounceExtras = await session.verifyExtraFields(
                    intended: extras.map { (id: $0.id, value: $0.value, kind: $0.kind) }
                )
                let bounceProblems = Self.completeFormProblems(
                    standard: bounceStandard,
                    extras: bounceExtras,
                    intendedStandard: filled,
                    intendedExtras: extras.map { (id: $0.id, label: $0.label) }
                )
                if bounceProblems.count == filled.count + extras.count {
                    serverBounceBoxes = bounceProblems
                    break
                }
            }

            switch classNow.category {
            case .challengeRequired, .consentRequired:
                log("BoatFacts raised a security check mid-payment", .warning)
                let answered = await handChallengeToPerson(
                    session: session, card: card, shown: shown, reference: reference, log: log
                )
                if answered {
                    session.armPressObservation()
                    let challengePress = await session.pressSubmitButton()
                    if case .pressed = challengePress {
                        evidence.clickReturned = true
                    }
                } else {
                    noteCooldown(for: classNow.category, retryAfter: session.lastRetryAfter, log: log)
                    settleDetail = "The security check was never answered."
                    pageLeftUnreadable = true
                }
            case .rateLimited, .forbiddenAccess, .maintenance, .serverError, .redirectBlocked:
                noteCooldown(for: classNow.category, retryAfter: session.lastRetryAfter, log: log)
                settleDetail = classNow.reason
                pageLeftUnreadable = true
            default:
                if let activity = await session.pageActivity() {
                    if session.didStartProvisionalAfterPress {
                        evidence.navigationStarted = true
                    }
                    if let signature = preSubmitSignature, !activity.showsSamePage(as: signature) {
                        evidence.pageChanged = true
                    }
                    if activity.isLoading {
                        evidence.isLoading = true
                    }
                    if activity.isAnswering {
                        evidence.showsValidation = evidence.showsValidation || activity.showsFieldError
                        evidence.statesOutcome = evidence.statesOutcome || activity.statesOutcome
                    }
                    if case .pressAgain = watch.observe(activity, at: settleClock.elapsedSeconds) {
                        if SubmitGate.mayPressAgain(evidence) {
                            let rescueLine = "Nothing from BoatFacts \(Int(stallPolicy.resubmitAfter))s after submitting, and the evidence proves nothing began — pressing once more"
                            log(rescueLine, .warning)
                            trace(.warning, rescueLine)
                            session.armPressObservation()
                            let again = await session.pressSubmitButton()
                            switch again {
                            case .pressed(let method):
                                evidence.clickReturned = true
                                log("Second press sent via \(method)", .info)
                                trace(.phase, "Second press sent via \(method)")
                            case .possiblySent:
                                evidence.navigationStarted = true
                                log("Second press may have started a request — watching only, no third press", .warning)
                                trace(.warning, "Second press possibly sent — watching only")
                            case .notFound:
                                log("Second press could not find the BoatFacts button", .warning)
                                trace(.warning, "Second press could not find button")
                            case .failed(let detail):
                                log("Second press failed: \(detail)", .warning)
                                trace(.warning, "Second press failed: \(detail)")
                            }
                        } else {
                            let holdLine = "Cannot prove the first BoatFacts press went nowhere — keeping watch without a second press to avoid a duplicate \(Self.amountLabel) charge"
                            log(holdLine, .warning)
                            trace(.note, holdLine)
                        }
                    }
                }
                guard await pause(Self.settlePollInterval) else { break }
            }
        }
        session.endPressObservation()

        let submitCertainty = SubmitGate.certainty(evidence)
        trace(.note, "Submit certainty: \(submitCertainty.rawValue)")

        if let formRejectedMessage, verdict.verdict == .unread {
            await captureProof(
                session: session,
                card: card,
                hin: hin,
                email: email,
                sawOutcomeWording: false,
                autoResult: .unknown
            )
            _ = await session.shredNow()
            activeSessions.removeAll { $0 === session }
            tally.failed += 1
            let detail = "The BoatFacts form refused the submission: \(formRejectedMessage)"
            commit(
                card: card, hin: hin, reference: reference, startedAt: startedAt,
                outcome: .failed, detail: detail,
                milliseconds: Double(attemptClock.elapsedMs)
            )
            log("\(card.brand.rawValue) \(shown) — BoatFacts form validation refused submission: \(formRejectedMessage)", .warning)
            trace(.failure, "Recorded as failed (form validation error)")
            return
        }

        // What the page was still saying when the wait ran out — the raw
        // material a wording correction is made from.
        if verdict.verdict == .unread, !settleStatements.isEmpty {
            trace(.warning, "No verdict wording matched. Statements last read: \(settleStatements.prefix(4).joined(separator: " | ").prefix(400))")
        }

        // MARK: The silent-refusal bounce
        //
        // The press navigated, and the page it landed on is the same form
        // with every box we filled empty again: the server refused the
        // submission and never sent the card details to the gateway.
        // Recorded as failed — nothing was charged, and no decline happened.
        if let bounceBoxes = serverBounceBoxes {
            await captureProof(
                session: session,
                card: card,
                hin: hin,
                email: email,
                sawOutcomeWording: false,
                autoResult: .unknown
            )
            _ = await session.shredNow()
            activeSessions.removeAll { $0 === session }
            tally.failed += 1
            let names = bounceBoxes.joined(separator: ", ")
            let detail = "BoatFacts silently refused the submission and returned a fresh empty form — every filled box came back empty (\(names)). The card details never reached the payment gateway, so nothing was charged and no decline happened. Usually one value broke one of the page's own rules: a security code whose length does not match the card type, an expired card, a malformed postcode."
            commit(
                card: card, hin: hin, reference: reference, startedAt: startedAt,
                outcome: .failed, detail: detail,
                milliseconds: Double(attemptClock.elapsedMs)
            )
            log("\(card.brand.rawValue) \(shown) — NOT a decline: BoatFacts wiped the form and refused the submission; nothing was charged (ref \(reference))", .warning)
            trace(.failure, "Recorded as failed (server refused the submission — fresh empty form: \(names))")
            return
        }

        // MARK: The complete-form gate
        //
        // This page answers a press by redisplaying itself: the same form
        // shows again whether the bank really declined or the submission was
        // refused for boxes it never received. A decline wording over a form
        // still missing field values is a refused submission, not a verdict —
        // nothing was charged. Before the wording is believed, every box the
        // press was supposed to send is read back one last time. The gate
        // only judges a form that is still displayed: a page that left the
        // form entirely has no boxes to read, and its wording stands.
        if verdict.verdict != .unread {
            let classAtVerdict = await session.classifyCurrentPage(allowResult: false)
            if classAtVerdict.category == .formPage {
                let gateStandard = await session.verifyFilledValues(intended: filled)
                let gateExtras = await session.verifyExtraFields(
                    intended: extras.map { (id: $0.id, value: $0.value, kind: $0.kind) }
                )
                let gateProblems = Self.completeFormProblems(
                    standard: gateStandard,
                    extras: gateExtras,
                    intendedStandard: filled,
                    intendedExtras: extras.map { (id: $0.id, label: $0.label) }
                )
                trace(
                    .note,
                    "Complete-form gate: standard "
                        + filled.keys
                            .sorted { $0.rawValue < $1.rawValue }
                            .map { "\($0.rawValue)=\(Self.checkLine(gateStandard[$0] ?? .missing))" }
                            .joined(separator: ", ")
                        + " · details "
                        + extras
                            .map { "\($0.id)=\(Self.checkLine(gateExtras[$0.id] ?? .missing))" }
                            .joined(separator: ", ")
                )
                if !gateProblems.isEmpty {
                    let names = gateProblems.joined(separator: ", ")
                    await captureProof(
                        session: session,
                        card: card,
                        hin: hin,
                        email: email,
                        sawOutcomeWording: false,
                        autoResult: .unknown
                    )
                    _ = await session.shredNow()
                    activeSessions.removeAll { $0 === session }
                    if verdict.verdict == .fail {
                        // The form came back with empty boxes: the
                        // submission was refused before any payment could
                        // happen. A decline wording here is the page
                        // repeating itself, not the bank.
                        tally.failed += 1
                        commit(
                            card: card, hin: hin, reference: reference, startedAt: startedAt,
                            outcome: .failed,
                            detail: "The page redisplayed the form with unfilled boxes (\(names)) — the submission was refused before payment, so nothing was charged and no decline was recorded.",
                            milliseconds: Double(attemptClock.elapsedMs)
                        )
                        log("\(card.brand.rawValue) \(shown) — NOT a decline: the form came back with unfilled boxes (\(names)), so nothing was charged (ref \(reference))", .warning)
                        trace(.failure, "Recorded as failed (incomplete form refused the submission — \(names))")
                    } else {
                        // A "paid" wording over a form still missing boxes
                        // is not credible either. Money may have moved, so
                        // the attempt is kept unclear pending the reference,
                        // never trusted as paid.
                        tally.undetermined += 1
                        commit(
                            card: card, hin: hin, reference: reference, startedAt: startedAt,
                            outcome: .undetermined,
                            detail: "The page said the payment succeeded but is still showing the form with unfilled boxes (\(names)). Ask BoatFacts about reference \(reference) before treating it as paid.",
                            milliseconds: Double(attemptClock.elapsedMs)
                        )
                        log("\(card.brand.rawValue) \(shown) — \"paid\" wording over a form still missing \(names); recorded unclear — verify reference \(reference) with BoatFacts", .warning)
                        trace(.warning, "Recorded as undetermined (paid wording over an incomplete form)")
                    }
                    return
                }
                trace(.note, "Every field still holds its value on the redisplayed form — the wording stands")
            }
        }

        // The evidence photo, whatever the ending, taken while the page is
        // still alive: a paid report is money that moved, and the picture is
        // how it gets proved later.
        await captureProof(
            session: session,
            card: card,
            hin: hin,
            email: email,
            sawOutcomeWording: verdict.verdict != .unread,
            autoResult: verdict.verdict == .pass
                ? .pass
                : verdict.verdict == .fail ? .fail : .unknown
        )

        _ = await session.shredNow()
        activeSessions.removeAll { $0 === session }

        switch verdict.verdict {
        case .pass:
            tally.paid += 1
            commit(
                card: card, hin: hin, reference: reference, startedAt: startedAt,
                outcome: .paid,
                detail: verdict.statement ?? "BoatFacts accepted the payment.",
                milliseconds: Double(attemptClock.elapsedMs)
            )
            let statusNote = isProvingRun
                ? "Proving check — card status left untouched."
                : "Card marked Working."
            log(
                "\(card.brand.rawValue) \(shown) — BoatFacts paid \(Self.amountLabel) (hull \(hin), ref \(reference))\(verdict.phrase.map { " — \"\($0)\"" } ?? ""). \(statusNote)",
                .success
            )
        case .fail:
            tally.declined += 1
            commit(
                card: card, hin: hin, reference: reference, startedAt: startedAt,
                outcome: .declined,
                detail: verdict.statement ?? "BoatFacts reported the payment as unsuccessful.",
                milliseconds: Double(attemptClock.elapsedMs)
            )
            let statusNote = isProvingRun ? " Proving check — card status left untouched." : ""
            log(
                "\(card.brand.rawValue) \(shown) — BoatFacts declined at \(Self.amountLabel) (\"\(verdict.phrase ?? "decline wording")\").\(statusNote)",
                .error
            )
        case .unread:
            tally.undetermined += 1
            let baseDetail: String
            if Task.isCancelled {
                baseDetail = "Stopped after the BoatFacts submit was pressed."
            } else if !settleDetail.isEmpty {
                baseDetail = settleDetail
            } else {
                baseDetail = "No verdict landed on the page inside the wait."
            }
            let line = "\(baseDetail) The payment may have gone through — ask BoatFacts about reference \(reference) before resending."
            commit(
                card: card, hin: hin, reference: reference, startedAt: startedAt,
                outcome: .undetermined, detail: line,
                milliseconds: Double(attemptClock.elapsedMs)
            )
            log(
                "\(card.brand.rawValue) \(shown) — still unclear at \(Self.amountLabel), left untouched (ref \(reference))",
                .warning
            )
        }
        trace(
            verdict.verdict == .pass ? .phase : verdict.verdict == .fail ? .failure : .warning,
            "Recorded as \(verdict.verdict == .pass ? "paid" : verdict.verdict == .fail ? "declined" : "undetermined")"
        )
    }

    /// Hands a robot check to the person through the one shared modal, naming
    /// this gateway so nobody is told PayWay while looking at BoatFacts.
    ///
    /// - Returns: true when the person lets the run go on. The page stays
    ///   exactly where it is; the caller presses its own submit afterwards.
    private func handChallengeToPerson(
        session: PPSRWebSession,
        card: TestCard,
        shown: String,
        reference: String,
        log: (String, LogEntry.Level) -> Void
    ) async -> Bool {
        guard let webView = session.liveWebView else { return false }

        // CapSolver first — BoatFacts often draws the same Turnstile family.
        // Headless runs especially need this; person handoff would otherwise
        // be the only way a quiet run can continue past a robot check.
        switch await TurnstileAutoSolver.solveAndInject(in: webView) {
        case .solved:
            log(
                "\(card.brand.rawValue) \(shown) — CapSolver answered BoatFacts Turnstile; continuing.",
                .success
            )
            return true
        case .unavailable(let reason):
            log(
                "\(card.brand.rawValue) \(shown) — CapSolver skipped (\(reason)); handing the page over.",
                .info
            )
        case .failed(let reason):
            log(
                "\(card.brand.rawValue) \(shown) — CapSolver failed (\(reason)); handing the page over.",
                .warning
            )
        }

        log(
            "\(card.brand.rawValue) \(shown) — BoatFacts is asking for a robot check. Handing the page to you.",
            .warning
        )
        let decision = await WayPersonHandoff.shared.ask(
            reason: .securityCheck,
            webView: webView,
            cardLabel: "\(card.brand.rawValue) \(shown)",
            amountLabel: Self.amountLabel,
            reference: reference,
            locatedCheck: false,
            highlight: nil,
            gateway: "BoatFacts"
        )
        switch decision {
        case .goAhead:
            return true
        case .cancel, .timedOut:
            return false
        }
    }

    /// One look-only photograph of the page as it ended, for the debug album,
    /// carrying full origin provenance and respecting any manual crop setting.
    private func captureProof(
        session: PPSRWebSession,
        card: TestCard,
        hin: String,
        email: String,
        sawOutcomeWording: Bool,
        autoResult: DebugScreenshot.AutoDetectedResult
    ) async {
        guard let onProofScreenshot else { return }

        let focus = PPSRWebSession.verdictFocus(for: autoResult)
        var region: CGRect?
        var framing = CaptureFraming.viewport
        var ceiling = focus.maxRegionHeight
        if screenshotCropRect != .zero {
            region = screenshotCropRect
            framing = .manualCrop
            ceiling = PPSRWebSession.VerdictFocus.outcomeBlock.maxRegionHeight
        } else if let located = await session.locateVerdictRegion(focus: focus) {
            region = located.rect
            switch located.source {
            case .debtWord: framing = .verdictWord
            case .outcomePhrase: framing = .outcomePhrase
            case .viewport: framing = .viewport
            }
        }

        guard let rawImage = await session.captureRegion(region, maxHeight: ceiling) else { return }
        let stored = rawImage.compressedForStorage(quality: 0.85)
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
        let provenResult = provenance.isOriginConfirmed ? autoResult : .unknown

        let shot = DebugScreenshot(
            stepName: "boatfacts_result",
            cardDisplayNumber: card.displayNumber,
            cardId: card.id,
            vin: hin,
            email: email,
            image: stored,
            note: "BoatFacts result — \(provenResult == .pass ? "paid" : provenResult == .fail ? "declined" : "unread")",
            autoDetectedResult: provenResult,
            provenance: provenance,
            contextImage: context
        )
        onProofScreenshot(shot)
    }

    /// Writes the record through the sink. The one place an attempt is
    /// fastened to the store, so no ending can forget it.
    private func commit(
        card: TestCard,
        hin: String,
        reference: String,
        startedAt: Date,
        outcome: BoatFactsOutcome,
        detail: String?,
        milliseconds: TimeInterval
    ) {
        let record = BoatFactsRecord(
            cardID: card.id,
            number: card.displayNumber,
            brand: card.brand.rawValue,
            hin: hin,
            amount: Self.amount,
            reference: reference,
            outcome: outcome,
            detail: detail,
            milliseconds: milliseconds,
            startedAt: startedAt,
            isProvingRun: isProvingRun
        )
        recordSink(record)
    }

    // MARK: - Trace wording

    /// The trace level a fill attempt deserves. A verified fill is routine;
    /// an unreachable one is worth a warning; a missing or refusing field
    /// stopped a payment and reads as a failure.
    nonisolated private static func traceLevel(for result: FillResult) -> WayTraceLine.Level {
        switch result {
        case .verified: .note
        case .failed: .warning
        case .notFound, .rejected: .failure
        }
    }

    nonisolated private static func fillResultLine(_ result: FillResult) -> String {
        switch result {
        case .verified: "verified"
        case .notFound: "field not found"
        case .rejected: "value refused"
        case .failed(let why): "could not be reached (\(why))"
        }
    }

    nonisolated private static func checkLine(_ check: FieldCheck) -> String {
        switch check {
        case .verified: "verified"
        case .missing: "missing"
        case .disabled: "disabled"
        case .mismatch: "value changed on the page"
        }
    }

    /// The field names the complete-form gate holds against a verdict: every
    /// box the press was supposed to send that does not read back as filled.
    /// Only fields that were actually filled count — a box never sent is the
    /// page's business, not a hole in the attempt.
    nonisolated static func completeFormProblems(
        standard: [FormField: FieldCheck],
        extras: [String: FieldCheck],
        intendedStandard: [FormField: String],
        intendedExtras: [(id: String, label: String)]
    ) -> [String] {
        intendedStandard.keys
            .filter { standard[$0] != .verified }
            .map { $0.displayName }
            + intendedExtras
                .filter { extras[$0.id] != .verified }
                .map { $0.label }
    }

    // MARK: The page's own rules, checked before the press
    //
    // Verified against the live page (November 2026): the server re-checks
    // every rule its validators carry, and answers a POST it does not like
    // with a bare redirect back to a fresh, empty form — no wording, no
    // error message, ever. A submission that breaks one of these rules can
    // neither be paid nor declined; it just wipes the form. So the app
    // checks the rules itself first, and refuses to press while naming the
    // exact problem.

    /// Every way the card details would break one of the payment page's own
    /// server-side rules. Empty means the press may go ahead.
    nonisolated static func preFlightProblems(
        cardNumber: String,
        cvv: String,
        cardType: String,
        expiryMonth: Int,
        expiryYear: Int,
        on referenceDate: Date = Date()
    ) -> [String] {
        var problems: [String] = []

        let cardDigits = cardNumber.filter(\.isNumber)
        if !(15...16).contains(cardDigits.count) {
            problems.append(
                "the page only accepts 15–16 digit card numbers, and this card has \(cardDigits.count) digits"
            )
        }

        let cvvDigits = cvv.filter(\.isNumber)
        let requiredCVVDigits = cardType == "AmericanExpress" ? 4 : 3
        if cvvDigits.count != requiredCVVDigits {
            problems.append(
                "the page requires a \(requiredCVVDigits)-digit security code for a \(cardType) card, and this card's has \(cvvDigits.count) digits"
            )
        }

        if CardExpiry.hasPassed(
            month: String(format: "%02d", expiryMonth),
            year: String(expiryYear),
            on: referenceDate
        ) {
            problems.append("the card has expired, and the page refuses expired cards")
        }

        return problems
    }

    /// Seven digits, never starting with a zero — the same shape the biller
    /// reference keeps, so the two records remain distinguishable at a glance.
    nonisolated static func makeReference() -> String {
        var digits = String(Int.random(in: 1...9))
        for _ in 0..<6 {
            digits.append(String(Int.random(in: 0...9)))
        }
        return digits
    }
}
