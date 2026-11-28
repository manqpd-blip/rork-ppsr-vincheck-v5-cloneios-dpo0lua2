import Foundation
import WebKit
import UIKit

/// Marks for one page load, in milliseconds since the load started.
///
/// Recorded by the navigation delegate, so the attempt timeline can separate
/// network waiting from rendering and scanning without guessing.
nonisolated struct LoadMarks: Sendable, Equatable {
    /// Time spent in `authorizeTraffic` before the request was built.
    var routeAuthorizationMs: Int = 0
    /// First main-frame response received (redirect or final).
    var firstResponseMs: Int?
    /// First content committed to the document.
    var firstContentMs: Int?
    /// Navigation finished (success or failure).
    var navigationFinishMs: Int?
}

/// Where the form-readiness wait ended.
nonisolated struct FormReadiness: Sendable, Equatable {
    let found: Int
    let missing: [String]
    let details: [String: String]
    /// A category that cannot become the form by waiting, when detected.
    let blockingCategory: ResponseCategory?
}

@MainActor
final class PPSRWebSession: NSObject {
    private var webView: WKWebView?

    /// The live page, for handing it to a person when a robot check needs one.
    /// Nil whenever no page is open. Read-only: the session drives its own
    /// web view, everything else only looks at it.
    var liveWebView: WKWebView? { webView }

    /// This session's own throwaway data store, held so it can be erased on
    /// purpose rather than dropped and assumed gone. Taken (set to nil) by
    /// whichever ending gets there first, so no store is erased twice.
    private var dataStore: WKWebsiteDataStore?

    /// Names this session in the erase log. A lane number, never a host.
    var label: String = "session"

    /// Progress notes from long waits, so a slow page never looks like a dead
    /// one. Set by the engine, which routes these onto the check's own log.
    var onProgress: ((String) -> Void)?

    private var pageLoadContinuation: CheckedContinuation<Bool, Never>?
    private var loadTimeoutTask: Task<Void, Never>?
    private var isAborted: Bool = false
    private var configuredRouteEpoch: UInt64?
    private var configuredRouteGeneration: UInt64?
    private var routeChangeObserver: (any NSObjectProtocol)?
    var lastNavigationError: String?

    /// Which route actually carried the last page load.
    ///
    /// Read back by the engine and copied onto the check, so a verdict can say
    /// truthfully whether it went out on the chosen route or a fallback.
    private(set) var lastRouteStamp: RouteStamp?

    // MARK: - Navigation record

    /// What the last load actually did: main-frame status only, the redirect
    /// chain, the final address, Retry-After, and phase marks.
    ///
    /// Main-frame only on purpose: a frame inside the page loading its own
    /// document must never overwrite the response code the page produced.
    private(set) var navigationRecord = NavigationRecord()

    /// Alias kept for the diagnostic service's older reads.
    var lastHTTPStatusCode: Int? { navigationRecord.mainStatusCode }

    /// Marks for the last load, exposed for the attempt timeline.
    private(set) var lastLoadMarks = LoadMarks()

    /// Clock for the load currently in flight; delegate callbacks read it.
    private var loadClock: Stopwatch?

    /// The last attempt's Retry-After hint, when the server gave one.
    var lastRetryAfter: TimeInterval? { navigationRecord.retryAfter }

    // MARK: - Submit observation

    /// True when the page started a provisional navigation after a submit press.
    ///
    /// Set by the delegate while press observation is armed. The engine reads
    /// this to tell "the click ran and nothing happened" from "the click may
    /// have started a request".
    private(set) var didStartProvisionalAfterPress: Bool = false
    private var isPressObservationArmed: Bool = false

    static let targetURL = PPSREndpoint.url

    /// The address this session loads. PPSR's register by default; another
    /// gateway with the same six-field shape (BoatFacts) points this at its
    /// own page before the run and everything else — routing, readiness,
    /// classification, submission — works unchanged.
    var targetURL: URL = PPSREndpoint.url

    /// How many of the known fields must be present before the form counts as
    /// ready. Six for PPSR. A gateway whose page carries one field fewer (the
    /// hull number travels in its address, not a box) sets five, and the
    /// readiness loop and classifier then judge that page by its own shape.
    var requiredFieldCount: Int = 6

    /// True while WebKit reports a navigation or subframe load in progress.
    var isPageLoading: Bool { webView?.isLoading ?? false }

    /// Exact button wordings the submit press accepts, lowercased. The PPSR
    /// register's verified wording by default; a second gateway names its own.
    var submitExactPhrases: [String] = ["show my results"]

    /// Word pairs where both must appear in the button's text — the partial
    /// match behind the exact one. Empty disables the partial pass.
    var submitPartialPairs: [[String]] = [["show", "result"]]

    /// Last resort when no wording matched: press the main form's own submit
    /// button. Off for PPSR — a wrong press there costs a paid search — and a
    /// gateway may turn it on when its button text is not worth a hardcoded
    /// list.
    var pressMainFormSubmitAsFallback: Bool = false

    /// Identity this session will send. Set before `setUp` or via `adoptIdentity`.
    private(set) var appliedIdentity = BrowserIdentityAssignment(selection: .thisDevice)

    /// Tracking-protection level baked into this WebView's configuration.
    private(set) var trackingLevel: TrackingProtectionLevel = .maximum

    var appliedIdentityLabel: String { appliedIdentity.label }

    var appliedProtectionLabel: String { trackingLevel.displayName }

    // MARK: - Lifecycle

    func ensureSetUp() async {
        if webView != nil { return }
        await setUp()
    }

    func setUp() async {
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
        isAborted = false
        configuredRouteEpoch = NetworkController.shared.routeEpoch
        configuredRouteGeneration = NetworkController.shared.routeGeneration
        // Delivered on the posting thread, then hopped onto the main actor rather
        // than asserting isolation inside an `OperationQueue` block — that assertion
        // is a hard runtime trap when the block runs on the main thread but not on
        // the main actor's executor. The abort therefore lands a turn later, which
        // is also safer: the route change is announced from inside a property
        // observer, and tearing a live WebView down underneath that is not.
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: .networkRouteDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.lastNavigationError = "Connection route changed during the request"
                self?.abortInFlightWork()
            }
        }
        let config = WKWebViewConfiguration()
        // The route comes from one place: NetworkController. Every lane adopts
        // whatever proxy the active mode runs at the moment it is created, so a
        // page load can never quietly use the phone's own network when the mode
        // says otherwise. There is no global store update any more — each lane
        // is configured directly from the active route.
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = NetworkController.shared.webKitProxyConfigurations
        config.websiteDataStore = store
        dataStore = store
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        await BrowserSessionConfigurator.configure(
            config,
            protection: trackingLevel,
            identity: appliedIdentity
        )

        // The app's own window, not the display. On an iPad sharing the screen
        // those are different numbers, and the page must be laid out at the width
        // the run is actually happening at — otherwise auto-fit zoom, the verdict
        // crop and the field rects all describe a page nobody rendered.
        //
        // A desktop identity overrides that with its own claimed width, so the
        // site serves the layout the identity says it should. Everything
        // downstream measures this frame, so the zoom, the crop and the field
        // rects all follow it without needing to know why it changed.
        let size = BrowserSessionConfigurator.laneSize(
            for: appliedIdentity,
            window: DeviceLayout.windowSize
        )
        let webView = WKWebView(
            frame: CGRect(origin: .zero, size: size),
            configuration: config
        )
        webView.customUserAgent = appliedIdentity.userAgent
        webView.navigationDelegate = self
        webView.uiDelegate = self
        self.webView = webView
    }

    /// Adopts an identity, rebuilding when the change is more than a header.
    ///
    /// The User-Agent can be swapped on a live WebView, but the device script
    /// runs at document start and the lane's frame is fixed at creation — so a
    /// change of device has to be built rather than assigned, or the header
    /// would say one thing while everything a page reads said another. Called
    /// before `setUp` in the normal path, where there is nothing to rebuild.
    func adoptIdentity(_ assignment: BrowserIdentityAssignment) {
        let needsRebuild = webView != nil && assignment.device != appliedIdentity.device
        appliedIdentity = assignment
        guard needsRebuild else {
            webView?.customUserAgent = assignment.userAgent
            return
        }
        tearDown()
    }

    /// Rebuilds when the protection level baked into the WebView has changed.
    func adoptProtection(_ level: TrackingProtectionLevel) async {
        let needsRebuild = webView != nil && trackingLevel != level
        trackingLevel = level
        if needsRebuild {
            tearDown()
            await setUp()
        }
    }

    /// The zoom last applied to this session, for the session row and evidence.
    private(set) var appliedZoomLabel: String = PageZoomChoice.autoFit.label

    /// Sizes the page to the remembered zoom after a load finishes.
    func applyCurrentZoom() async {
        guard let webView else { return }
        appliedZoomLabel = await PageZoomApplier.apply(to: webView)
    }

    /// Releases the WebView and its observers without touching stored data.
    private func detachWebView() {
        isAborted = true
        loadTimeoutTask?.cancel()
        loadTimeoutTask = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView = nil
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
            self.routeChangeObserver = nil
        }
        configuredRouteEpoch = nil
        configuredRouteGeneration = nil
        resumePageLoad(with: false)
    }

    /// Ends the session and erases what it stored.
    ///
    /// The erase continues past this call returning: the shredder holds the store
    /// until WebKit acknowledges, which is what makes this safe to call from the
    /// endings that cannot wait — a synchronous teardown, or the app suspending.
    /// Where the caller *can* wait, `shredNow` reports what was erased.
    func tearDown() {
        detachWebView()
        guard let store = dataStore else { return }
        dataStore = nil
        IncognitoShredder.shared.shredDetached(store, label: label)
    }

    /// Ends the session, erases what it stored, and waits for confirmation.
    @discardableResult
    func shredNow() async -> ShredReceipt {
        detachWebView()
        guard let store = dataStore else { return .nothingToDo }
        dataStore = nil
        return await IncognitoShredder.shared.shred(store, label: label)
    }

    /// Rebuilds the WebView when what carries traffic has changed under it.
    ///
    /// A health transition deliberately does not bump the route epoch, because
    /// that would abort the run this whole design exists to protect. But a
    /// WKWebView captures its proxy configuration when it is built, so without
    /// this it would keep trying the route that just failed. Called between page
    /// loads, where remaking the WebView costs nothing.
    private func adoptLiveRouteIfChanged() async {
        let controller = NetworkController.shared
        guard let generation = configuredRouteGeneration,
              generation != controller.routeGeneration else { return }
        // Erases the old store on the way out: a rebuilt session starts blank
        // rather than inheriting whatever the abandoned route had accumulated.
        // Awaited rather than detached: the caller is about to load a page, and
        // a WebView that does not exist yet cannot carry one.
        tearDown()
        await setUp()
    }

    /// Unblocks everything the session is waiting on, without destroying the WebView.
    func abortInFlightWork() {
        isAborted = true
        loadTimeoutTask?.cancel()
        loadTimeoutTask = nil
        webView?.stopLoading()
        resumePageLoad(with: false)
    }

    /// Prepares the session for another card on the same lane.
    ///
    /// `abortInFlightWork` marks the session aborted to release a losing check;
    /// reuse requires clearing that mark and any leftover press observation.
    /// The WebView itself is kept — that continuity is the point of a lane.
    func resetForNextCard() {
        isAborted = false
        lastNavigationError = nil
        didStartProvisionalAfterPress = false
        isPressObservationArmed = false
        webView?.stopLoading()
    }

    /// Resumes the pending `loadPage` continuation exactly once.
    private func resumePageLoad(with loaded: Bool) {
        guard let continuation = pageLoadContinuation else { return }
        pageLoadContinuation = nil
        continuation.resume(returning: loaded)
    }

    // MARK: - Page load

    /// Loads the PPSR form and classifies what came back.
    ///
    /// Returns `.loaded` with a classification even for an error page: a
    /// finished navigation is not the same as a usable form, and the engine
    /// routes on the classification rather than reloading blindly.
    func loadPage(timeout: TimeInterval = 30) async -> LoadOutcome {
        guard !isAborted, !Task.isCancelled else {
            lastNavigationError = "Cancelled before page load started"
            return .failed
        }
        guard timeout > 0 else {
            lastNavigationError = "No time left in the check budget for a page load"
            return .failed
        }
        await adoptLiveRouteIfChanged()

        guard let webView else {
            lastNavigationError = "WebView not initialized"
            return .failed
        }
        guard let configuredRouteEpoch else {
            lastNavigationError = "Connection route was not configured"
            return .failed
        }

        var marks = LoadMarks()
        let routeClock = Stopwatch()
        do {
            lastRouteStamp = try await NetworkController.shared.authorizeTraffic(expectedEpoch: configuredRouteEpoch)
        } catch {
            lastNavigationError = "Route blocked — \(error.localizedDescription)"
            return .failed
        }
        marks.routeAuthorizationMs = routeClock.elapsedMs
        guard !isAborted, configuredRouteEpoch == NetworkController.shared.routeEpoch else {
            lastNavigationError = "Connection route changed before the page load"
            return .failed
        }

        lastNavigationError = nil
        navigationRecord = NavigationRecord()
        lastLoadMarks = LoadMarks(routeAuthorizationMs: marks.routeAuthorizationMs)

        let clock = Stopwatch()
        loadClock = clock
        let request = URLRequest(
            url: targetURL,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: timeout
        )
        webView.load(request)

        let loaded = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            self.pageLoadContinuation = continuation

            // Weak on purpose. This task outlives the call that made it by up to
            // the full timeout, and capturing the session strongly kept the whole
            // web view — a live web content process — alive for that long after
            // whatever asked for the page had already gone away.
            self.loadTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled, let self, self.pageLoadContinuation != nil else { return }
                self.lastNavigationError = self.lastNavigationError ?? "Page load timed out after \(Int(timeout))s"
                self.resumePageLoad(with: false)
            }
        }

        loadTimeoutTask?.cancel()
        loadTimeoutTask = nil
        if lastLoadMarks.navigationFinishMs == nil {
            lastLoadMarks.navigationFinishMs = clock.elapsedMs
        }
        loadClock = nil

        guard loaded else { return .failed }
        await applyCurrentZoom()
        let classification = await classifyCurrentPage()
        return .loaded(classification: classification)
    }

    /// What the current page is, from the main response code, visible text,
    /// address and field count.
    func classifyCurrentPage(allowResult: Bool = true) async -> PageClassification {
        let verification = await verifyFieldsExist()
        let didReadFields = verification.didAnswer
        // Only gathered when a verdict may be read, so the form-readiness loop
        // does not pay for a round trip it cannot act on.
        let statements = allowResult ? await outcomeStatements() : []
        return PageClassifier.classify(
            PageSignals(
                statusCode: navigationRecord.mainStatusCode,
                title: await getPageTitle(),
                visibleText: await getPageContent(),
                host: webView?.url?.host?.lowercased() ?? "",
                expectedHost: targetURL.host?.lowercased() ?? "",
                fieldCount: verification.found,
                outcomeStatements: statements,
                didReadFields: didReadFields
            ),
            allowResult: allowResult,
            requiredFields: requiredFieldCount
        )
    }

    // MARK: - Form readiness

    /// Waits until all of this page's known fields are present or the page
    /// proves it cannot become the form, whichever comes first.
    ///
    /// One shared 400ms sampling cadence — the same the settle loop uses — and
    /// no fixed "wait N seconds" sleep: a fast form returns on the first scan,
    /// a slow one gets the whole budget, and a partial one keeps being watched
    /// rather than failing field by field.
    func waitForFormReady(deadline: Deadline) async -> FormReadiness {
        var latest = await verifyFieldsExist()
        var emptyWatch = EmptyPageWatch()
        var lastProgressNote = Date()

        while true {
            if isAborted || Task.isCancelled { break }

            // The decision belongs to `FormReadinessPolicy`, which the tests
            // cover in full. This loop used to make the same judgement inline
            // and could drift from the rule being tested.
            let category = latest.found >= requiredFieldCount
                ? ResponseCategory.formPage
                : await classifyCurrentPage(allowResult: false).category

            // Only the rendered-but-empty case needs the page's text, so a
            // normal render never pays for the extra round trip.
            let pageText = (latest.found == 0 && category == .changedForm)
                ? await getPageContent()
                : ""
            let heldEmptyFor = emptyWatch.note(
                found: latest.found,
                category: category,
                pageText: pageText,
                now: Date()
            )

            switch FormReadinessPolicy.state(
                found: latest.found,
                category: category,
                hasTimeLeft: deadline.hasRoom(for: 3),
                emptyRenderedFor: heldEmptyFor,
                requiredFields: requiredFieldCount
            ) {
            case .ready, .timedOut:
                return FormReadiness(
                    found: latest.found,
                    missing: latest.missing,
                    details: latest.details,
                    blockingCategory: nil
                )

            case .gaveUpEmpty(let held):
                onProgress?(
                    "The page rendered with no form boxes and did not change for \(Int(held))s — giving up on it instead of waiting out the budget"
                )
                return FormReadiness(
                    found: latest.found,
                    missing: latest.missing,
                    details: latest.details,
                    blockingCategory: nil
                )

            case .blocked(let blocking):
                return FormReadiness(
                    found: latest.found,
                    missing: latest.missing,
                    details: latest.details,
                    blockingCategory: blocking
                )

            case .waiting:
                break
            }

            // A line every 5 seconds, so a wait that is still going is visibly
            // still going rather than indistinguishable from a freeze.
            if Date().timeIntervalSince(lastProgressNote) >= 5 {
                lastProgressNote = Date()
                let title = await getPageTitle()
                onProgress?(
                    "Still waiting for the form: \(latest.found)/\(requiredFieldCount) boxes visible on \"\(title)\""
                )
            }

            do {
                try await Task.sleep(for: .milliseconds(400))
            } catch {
                break
            }
            latest = await verifyFieldsExist()
        }
        return FormReadiness(
            found: latest.found,
            missing: latest.missing,
            details: latest.details,
            blockingCategory: nil
        )
    }

    // MARK: - Field detection

    /// Shared JS finder used by every fill and verification command.
    ///
    /// Strategies are app-defined JSON, never user input. The value itself is
    /// passed as a safe argument via `callAsyncJavaScript`, so an unusual but
    /// valid card value can never break out of the command.
    private static let findFieldJS = """
    function findField(strategies) {
        for (var i = 0; i < strategies.length; i++) {
            var s = strategies[i];
            var el = null;
            try {
                if (s.type === 'id') {
                    el = document.getElementById(s.value);
                } else if (s.type === 'name') {
                    var els = document.getElementsByName(s.value);
                    if (els.length > 0) el = els[0];
                } else if (s.type === 'placeholder') {
                    el = document.querySelector('input[placeholder*="' + s.value + '"], textarea[placeholder*="' + s.value + '"]');
                } else if (s.type === 'label') {
                    var labels = document.querySelectorAll('label');
                    for (var j = 0; j < labels.length; j++) {
                        var txt = (labels[j].textContent || '').trim().toLowerCase();
                        if (txt.indexOf(s.value.toLowerCase()) !== -1) {
                            var forId = labels[j].getAttribute('for');
                            if (forId) {
                                el = document.getElementById(forId);
                            } else {
                                el = labels[j].querySelector('input, textarea, select');
                            }
                            if (el) break;
                        }
                    }
                } else if (s.type === 'css') {
                    el = document.querySelector(s.value);
                } else if (s.type === 'ariaLabel') {
                    el = document.querySelector('[aria-label*="' + s.value + '"]');
                }
            } catch(e) {}
            if (el && !el.disabled && el.offsetParent !== null) return el;
            if (el && !el.disabled) return el;
        }
        return null;
    }
    """

    private static func strategiesJSON(_ strategies: [[String: String]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: strategies),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }

    // MARK: - Filling

    /// Fills one field and verifies what the page accepted.
    ///
    /// The value travels as a named argument, never as interpolated text. The
    /// page's accepted value is read back and normalised against the intended
    /// one; a mismatch goes through one correction step (clear and set again)
    /// and then stops as `.rejected` — a fill is never silently assumed.
    func fill(_ field: FormField, value: String) async -> FillResult {
        guard !isAborted, !Task.isCancelled, let webView else {
            return .failed("Session not usable")
        }

        let body = """
        \(Self.findFieldJS)
        const strategies = JSON.parse(strategiesJSON);
        const el = findField(strategies);
        if (!el) return { status: 'NOT_FOUND' };

        if (el.tagName === 'SELECT') {
            const digits = (s) => String(s == null ? '' : s).replace(/[^0-9]/g, '');
            const want = digits(valueArg);
            const fullWant = parseInt(want, 10);
            let picked = null;
            for (let i = 0; i < el.options.length; i++) {
                const o = el.options[i];
                const ov = parseInt(digits(o.value), 10);
                const ot = parseInt(digits(o.textContent), 10);
                if (ov === fullWant || ot === fullWant) { picked = o; break; }
            }
            if (!picked) {
                // Two-digit values can sit inside full years ("29" in "2029").
                for (let i = 0; i < el.options.length; i++) {
                    const o = el.options[i];
                    const ov = parseInt(digits(o.value), 10);
                    if (!isNaN(ov) && ov % 100 === fullWant) { picked = o; break; }
                }
            }
            if (!picked) return { status: 'NOT_FOUND' };
            el.selectedIndex = picked.index;
            el.dispatchEvent(new Event('change', {bubbles: true}));
            el.dispatchEvent(new Event('blur', {bubbles: true}));
            return { status: 'OK', accepted: picked.value || picked.textContent };
        }

        el.focus();
        const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value');
        const set = (v) => {
            if (setter && setter.set) { setter.set.call(el, v); } else { el.value = v; }
        };
        set('');
        set(valueArg);
        el.dispatchEvent(new Event('input', {bubbles: true}));
        el.dispatchEvent(new Event('change', {bubbles: true}));
        el.dispatchEvent(new Event('blur', {bubbles: true}));
        if (el.value !== valueArg) {
            // Correction step: some frameworks swallow the first set.
            set(valueArg);
            el.dispatchEvent(new Event('input', {bubbles: true}));
            el.dispatchEvent(new Event('change', {bubbles: true}));
        }
        return { status: 'OK', accepted: el.value };
        """

        do {
            let result = try await webView.callAsyncJavaScript(
                body,
                arguments: ["strategiesJSON": Self.strategiesJSON(field.strategies), "valueArg": value],
                in: nil,
                contentWorld: .defaultClient
            )
            guard let dict = result as? [String: Any],
                  let status = dict["status"] as? String else {
                return .failed("The page gave no answer to the fill")
            }
            if status == "NOT_FOUND" { return .notFound }
            let accepted = dict["accepted"] as? String ?? ""
            if FieldValueVerifier.matches(pageValue: accepted, intended: value, kind: field.fieldKind) {
                return .verified
            }
            return .rejected
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Re-reads every field immediately before submission.
    ///
    /// Returns a per-field verdict; the engine refuses to press unless all six
    /// are `.verified`. Values are compared in-process and never logged.
    func verifyFilledValues(intended: [FormField: String]) async -> [FormField: FieldCheck] {
        var results: [FormField: FieldCheck] = [:]
        for field in FormField.allCases {
            guard let expected = intended[field] else {
                results[field] = .missing
                continue
            }
            let readback = await readFieldValue(field)
            switch readback {
            case .notFound:
                results[field] = .missing
            case .disabled:
                results[field] = .disabled
            case .value(let accepted):
                results[field] = FieldValueVerifier.matches(pageValue: accepted, intended: expected, kind: field.fieldKind)
                    ? .verified
                    : .mismatch
            }
        }
        return results
    }

    private enum ReadBack {
        case value(String)
        case disabled
        case notFound
    }

    private func readFieldValue(_ field: FormField) async -> ReadBack {
        guard !isAborted, !Task.isCancelled, let webView else { return .notFound }
        let body = """
        \(Self.findFieldJS)
        const strategies = JSON.parse(strategiesJSON);
        const el = findField(strategies);
        if (!el) return { state: 'missing' };
        if (el.disabled) return { state: 'disabled' };
        let v = '';
        if (el.tagName === 'SELECT') {
            const o = el.options[el.selectedIndex];
            v = o ? (o.value || o.textContent) : '';
        } else {
            v = el.value;
        }
        return { state: 'present', value: v };
        """
        do {
            let result = try await webView.callAsyncJavaScript(
                body,
                arguments: ["strategiesJSON": Self.strategiesJSON(field.strategies)],
                in: nil,
                contentWorld: .defaultClient
            )
            guard let dict = result as? [String: Any],
                  let state = dict["state"] as? String else { return .notFound }
            switch state {
            case "missing": return .notFound
            case "disabled": return .disabled
            default: return .value(dict["value"] as? String ?? "")
            }
        } catch {
            return .notFound
        }
    }

    /// Visible validation error wording, whole, for the "which field needs
    /// correcting" report.
    ///
    /// The wording used to have its digit runs blanked before it left the page.
    /// That defeated the report: "card number 4242… is not valid for this
    /// merchant" carries the answer, and the same line with the number blanked
    /// carries none of it.
    func detectFieldErrors() async -> [String] {
        guard !isAborted, !Task.isCancelled else { return [] }
        let js = """
        (function() {
            var nodes = document.querySelectorAll('[aria-invalid="true"],[role="alert"],.error,.errors,.is-invalid,.invalid-feedback,.field-error,.field-validation-error,.validation-summary-errors,.help-block');
            var out = [];
            for (var i = 0; i < nodes.length; i++) {
                var el = nodes[i];
                if (el.offsetParent === null) continue;
                var s = (el.innerText || '').trim();
                if (s.length < 2) continue;
                // Reported as written, digits included: a value the page echoed
                // back is the most useful part of the message.
                out.push(s.substring(0, 80));
                if (out.length >= 4) break;
            }
            return JSON.stringify(out);
        })();
        """
        guard let raw = await executeJS(js),
              let data = raw.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return []
        }
        return list
    }

    // MARK: - Extra gateway fields

    /// Kinds of page field the shared six `FormField` cases never cover —
    /// a gateway page's own extra boxes, selects and checkboxes.
    nonisolated enum ExtraFieldKind: Sendable {
        /// A text input. The value is compared back exactly.
        case text
        /// A select whose options carry word values ("Visa"), not numbers.
        /// Matched case-insensitively against every option's value and text.
        case select
        /// A checkbox that must end checked.
        case checkbox

        /// The name the fill script switches on.
        var jsName: String {
            switch self {
            case .text: "text"
            case .select: "select"
            case .checkbox: "checkbox"
            }
        }

        /// Whether what the page accepted represents what was intended.
        func matches(accepted: String, intended: String) -> Bool {
            switch self {
            case .checkbox:
                return accepted.lowercased() == "true"
            case .select, .text:
                return accepted.trimmingCharacters(in: .whitespaces)
                    .caseInsensitiveCompare(intended.trimmingCharacters(in: .whitespaces)) == .orderedSame
            }
        }
    }

    /// Fills one extra gateway field by its element id, and verifies what the
    /// page accepted.
    ///
    /// For the fields a second gateway carries that the shared six do not —
    /// BoatFacts' first name, postcode, card-type select and terms checkbox.
    /// The same discipline as `fill`: the page's accepted value is read back
    /// and compared against what was intended, and a field that cannot be
    /// found, reached or matched never reports success.
    func fillExtraField(id: String, value: String, kind: ExtraFieldKind) async -> FillResult {
        guard !isAborted, !Task.isCancelled, let webView else {
            return .failed("Session not usable")
        }

        let body = """
        const el = document.getElementById(idArg);
        if (!el) return { status: 'NOT_FOUND' };
        if (el.disabled) return { status: 'DISABLED' };

        if (kindArg === 'checkbox') {
            if (!el.checked) {
                // A real click first: it fires every listener the page attached
                // in the order a person's tap would. Verified on the live
                // BoatFacts page.
                el.click();
            }
            if (!el.checked) {
                // Fallback without a click: set the checked state directly.
                // No synthetic 'click' event here — a page listening for clicks
                // would toggle straight back off.
                const checked = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'checked');
                if (checked && checked.set) { checked.set.call(el, true); } else { el.checked = true; }
                el.dispatchEvent(new Event('input', {bubbles: true}));
                el.dispatchEvent(new Event('change', {bubbles: true}));
            }
            return { status: 'OK', accepted: el.checked ? 'true' : 'false' };
        }

        if (kindArg === 'select') {
            const want = String(valueArg).toLowerCase().trim();
            let picked = null;
            for (let i = 0; i < el.options.length; i++) {
                const o = el.options[i];
                if (String(o.value).toLowerCase().trim() === want || String(o.textContent).toLowerCase().trim() === want) { picked = o; break; }
            }
            if (!picked) return { status: 'NO_MATCH' };
            el.selectedIndex = picked.index;
            el.dispatchEvent(new Event('change', {bubbles: true}));
            el.dispatchEvent(new Event('blur', {bubbles: true}));
            const valMatch = String(picked.value || '').toLowerCase().trim() === want;
            return { status: 'OK', accepted: valMatch ? picked.value : (picked.textContent || picked.value) };
        }

        el.focus();
        const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value');
        const set = (v) => {
            if (setter && setter.set) { setter.set.call(el, v); } else { el.value = v; }
        };
        set('');
        set(valueArg);
        el.dispatchEvent(new Event('input', {bubbles: true}));
        el.dispatchEvent(new Event('change', {bubbles: true}));
        el.dispatchEvent(new Event('blur', {bubbles: true}));
        if (el.value !== valueArg) {
            // Correction step, as in `fill`: some frameworks swallow the first set.
            set(valueArg);
            el.dispatchEvent(new Event('input', {bubbles: true}));
            el.dispatchEvent(new Event('change', {bubbles: true}));
        }
        return { status: 'OK', accepted: el.value };
        """

        do {
            let result = try await webView.callAsyncJavaScript(
                body,
                arguments: ["idArg": id, "valueArg": value, "kindArg": kind.jsName],
                in: nil,
                contentWorld: .defaultClient
            )
            guard let dict = result as? [String: Any],
                  let status = dict["status"] as? String else {
                return .failed("The page gave no answer to the fill")
            }
            switch status {
            case "NOT_FOUND": return .notFound
            case "DISABLED": return .rejected
            case "NO_MATCH": return .rejected
            default: break
            }
            let accepted = dict["accepted"] as? String ?? ""
            if kind.matches(accepted: accepted, intended: value) {
                return .verified
            }
            return .rejected
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Fills one standard `FormField` with bounded retry on transient DOM/lookup misses
    /// and a single correction retry on value mismatch, matching PPSR's fill discipline.
    func fillWithRetry(
        _ field: FormField,
        value: String,
        deadline: Deadline? = nil,
        onRetry: ((Int, FillResult) -> Void)? = nil
    ) async -> FillResult {
        for attempt in 1...3 {
            if isAborted || Task.isCancelled { return .failed("cancelled") }
            let result = await fill(field, value: value)
            switch result {
            case .verified:
                return .verified
            case .rejected:
                if attempt < 2 {
                    onRetry?(attempt, result)
                    continue
                }
                return .rejected
            case .notFound, .failed:
                onRetry?(attempt, result)
                guard attempt < 3, deadline?.hasRoom(for: 5) ?? true else { return result }
                do {
                    try await Task.sleep(for: .milliseconds(500))
                } catch {
                    return .failed("cancelled")
                }
            }
        }
        return .failed("attempts exhausted")
    }

    /// Fills one extra gateway field with bounded retry on transient DOM/lookup misses
    /// and a single correction retry on value mismatch.
    func fillExtraFieldWithRetry(
        id: String,
        value: String,
        kind: ExtraFieldKind,
        deadline: Deadline? = nil,
        onRetry: ((Int, FillResult) -> Void)? = nil
    ) async -> FillResult {
        for attempt in 1...3 {
            if isAborted || Task.isCancelled { return .failed("cancelled") }
            let result = await fillExtraField(id: id, value: value, kind: kind)
            switch result {
            case .verified:
                return .verified
            case .rejected:
                if attempt < 2 {
                    onRetry?(attempt, result)
                    continue
                }
                return .rejected
            case .notFound, .failed:
                onRetry?(attempt, result)
                guard attempt < 3, deadline?.hasRoom(for: 5) ?? true else { return result }
                do {
                    try await Task.sleep(for: .milliseconds(500))
                } catch {
                    return .failed("cancelled")
                }
            }
        }
        return .failed("attempts exhausted")
    }

    /// Re-reads every extra gateway field immediately before submission so a script
    /// that cleared or reset a box, select, or checkbox stops before payment.
    func verifyExtraFields(
        intended: [(id: String, value: String, kind: ExtraFieldKind)]
    ) async -> [String: FieldCheck] {
        var results: [String: FieldCheck] = [:]
        for item in intended {
            guard !isAborted, !Task.isCancelled, let webView else {
                results[item.id] = .missing
                continue
            }
            let body = """
            const el = document.getElementById(idArg);
            if (!el) return { state: 'missing' };
            if (el.disabled) return { state: 'disabled' };
            if (kindArg === 'checkbox') {
                return { state: 'present', value: el.checked ? 'true' : 'false', altValue: '' };
            }
            if (kindArg === 'select') {
                const o = el.options[el.selectedIndex];
                return {
                    state: 'present',
                    value: o ? String(o.value || '') : '',
                    altValue: o ? String(o.textContent || '') : ''
                };
            }
            return { state: 'present', value: String(el.value || ''), altValue: '' };
            """
            do {
                let raw = try await webView.callAsyncJavaScript(
                    body,
                    arguments: ["idArg": item.id, "kindArg": item.kind.jsName],
                    in: nil,
                    contentWorld: .defaultClient
                )
                guard let dict = raw as? [String: Any],
                      let state = dict["state"] as? String else {
                    results[item.id] = .missing
                    continue
                }
                switch state {
                case "missing":
                    results[item.id] = .missing
                case "disabled":
                    results[item.id] = .disabled
                default:
                    let accepted = dict["value"] as? String ?? ""
                    let altAccepted = dict["altValue"] as? String ?? ""
                    let ok = item.kind.matches(accepted: accepted, intended: item.value)
                        || (!altAccepted.isEmpty && item.kind.matches(accepted: altAccepted, intended: item.value))
                    results[item.id] = ok ? .verified : .mismatch
                }
            } catch {
                results[item.id] = .missing
            }
        }
        return results
    }

    /// Runs an Encrypted-DNS preflight for `targetURL.host` when Encrypted DNS is the
    /// active connection mode, logging the resolver and latency.
    func runDoHPreflightIfNeeded(onNote: (String, LogEntry.Level) -> Void) async {
        guard let host = targetURL.host else { return }
        let controller = NetworkController.shared
        guard controller.mode == .encryptedDNS else { return }
        let label = controller.dnsResolverLabel
        onNote("DoH preflight: resolving \(host) via the active \(label) route", .info)
        if let result = await controller.resolveAsRouteWould(hostname: host) {
            let address = result.addresses.first ?? "?"
            let who = result.resolverName ?? label
            onNote("DoH: \(host) → \(address) via \(who) (\(result.latencyMs)ms)", .info)
        } else {
            onNote("DoH preflight unavailable via \(label)", .warning)
        }
    }

    /// Clears every form value on the current page, for lane reuse.
    ///
    /// - Returns: True only when the page confirmed the sweep ran. A lane that
    ///   cannot confirm it is not reused: the next card would be typed into a
    ///   form still holding the last card's values, and the register would be
    ///   paid to search a mixture of the two.
    @discardableResult
    func clearFieldValues() async -> Bool {
        guard !isAborted, !Task.isCancelled else { return false }
        let js = """
        (function() {
            var els = document.querySelectorAll('input, select, textarea');
            for (var i = 0; i < els.length; i++) {
                var el = els[i];
                if (el.tagName === 'SELECT') { el.selectedIndex = -1; }
                else {
                    var setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value');
                    if (setter && setter.set) { setter.set.call(el, ''); } else { el.value = ''; }
                }
                el.dispatchEvent(new Event('input', {bubbles: true}));
                el.dispatchEvent(new Event('change', {bubbles: true}));
            }
            return 'OK';
        })();
        """
        return await executeJS(js) == "OK"
    }

    // MARK: - Submit

    /// Arms press observation: the next provisional navigation marks the press
    /// as possibly sent.
    func armPressObservation() {
        didStartProvisionalAfterPress = false
        isPressObservationArmed = true
    }

    /// Ends press observation; `didStartProvisionalAfterPress` keeps its value.
    func endPressObservation() {
        isPressObservationArmed = false
    }

    /// Locates the submit button a press would use — without pressing it.
    ///
    /// The troubleshooter's check. The same candidate scan
    /// `pressSubmitButton` runs, with the click taken out, so a wording that
    /// has drifted or a button that has moved is caught on a page nobody is
    /// paying on. Returns the method the real press would use, or nil when
    /// nothing qualifies.
    func locateSubmitElement() async -> String? {
        guard !isAborted, !Task.isCancelled, let webView else { return nil }
        func jsArray(_ values: [String]) -> String {
            "[" + values
                .map { $0.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "'", with: "\\'") }
                .map { "'\($0)'" }
                .joined(separator: ",") + "]"
        }
        let exactArray = jsArray(submitExactPhrases)
        let pairsArray = "[" + submitPartialPairs.map(jsArray).joined(separator: ",") + "]"
        var fallbackJS = ""
        if pressMainFormSubmitAsFallback {
            fallbackJS = """
                var form = document.querySelector('form');
                if (form && form.querySelector('input[type="submit"], button[type="submit"], button:not([type])')) {
                    return { found: true, method: 'form-fallback' };
                }
                """
        }
        let body = """
            var candidates = document.querySelectorAll('button, input[type="submit"], a.btn, a.button, [role="button"]');
            var text = function(el) { return (el.textContent || el.value || '').toLowerCase().trim(); };
            var exact = \(exactArray);
            var pairs = \(pairsArray);
            for (var e = 0; e < exact.length; e++) {
                for (var i = 0; i < candidates.length; i++) {
                    if (text(candidates[i]).indexOf(exact[e]) !== -1) {
                        return { found: true, method: 'text-exact' };
                    }
                }
            }
            for (var p = 0; p < pairs.length; p++) {
                for (var j = 0; j < candidates.length; j++) {
                    var t = text(candidates[j]);
                    var all = true;
                    for (var w = 0; w < pairs[p].length; w++) {
                        if (t.indexOf(pairs[p][w]) === -1) { all = false; break; }
                    }
                    if (all) {
                        return { found: true, method: 'text-partial' };
                    }
                }
            }
            \(fallbackJS)
            return { found: false };
            """
        do {
            let result = try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .defaultClient)
            guard let dict = result as? [String: Any],
                  dict["found"] as? Bool == true else { return nil }
            return dict["method"] as? String ?? "button"
        } catch {
            return nil
        }
    }

    /// One armed press of the verified submit button.
    ///
    /// The wordings live in `submitExactPhrases` / `submitPartialPairs`, both
    /// instance properties so a second gateway names its own. For PPSR they
    /// are exactly the one verified wording this press has always accepted —
    /// never the last submit button, never an arbitrary form — and the
    /// main-form fallback stays off. If the click's answer is lost to a
    /// navigation, the result says `.possiblySent`.
    func pressSubmitButton() async -> SubmitPressResult {
        guard !isAborted, !Task.isCancelled, let webView else {
            return .failed("Session not usable")
        }
        func jsArray(_ values: [String]) -> String {
            "[" + values
                .map { $0.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "'", with: "\\'") }
                .map { "'\($0)'" }
                .joined(separator: ",") + "]"
        }
        let exactArray = jsArray(submitExactPhrases)
        let pairsArray = "[" + submitPartialPairs.map(jsArray).joined(separator: ",") + "]"
        var fallbackJS = ""
        if pressMainFormSubmitAsFallback {
            fallbackJS = """
                // Last resort, only when the gateway asked for it: the main
                // form's own submit button, and nothing else.
                var form = document.querySelector('form');
                if (form) {
                    var fallback = form.querySelector('input[type="submit"], button[type="submit"], button:not([type])');
                    if (fallback) { fallback.click(); return { status: 'PRESSED', method: 'form-fallback' }; }
                }
                """
        }
        let body = """
            var candidates = document.querySelectorAll('button, input[type="submit"], a.btn, a.button, [role="button"]');
            var text = function(el) { return (el.textContent || el.value || '').toLowerCase().trim(); };
            var exact = \(exactArray);
            var pairs = \(pairsArray);

            // The verified wording, exact first.
            for (var e = 0; e < exact.length; e++) {
                for (var i = 0; i < candidates.length; i++) {
                    if (text(candidates[i]).indexOf(exact[e]) !== -1) {
                        candidates[i].click();
                        return { status: 'PRESSED', method: 'text-exact' };
                    }
                }
            }
            // Partial wording: every word of a pair present.
            for (var p = 0; p < pairs.length; p++) {
                for (var j = 0; j < candidates.length; j++) {
                    var t = text(candidates[j]);
                    var all = true;
                    for (var w = 0; w < pairs[p].length; w++) {
                        if (t.indexOf(pairs[p][w]) === -1) { all = false; break; }
                    }
                    if (all) {
                        candidates[j].click();
                        return { status: 'PRESSED', method: 'text-partial' };
                    }
                }
            }
            \(fallbackJS)
            return { status: 'NOT_FOUND' };
            """
        do {
            let result = try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .defaultClient)
            if let dict = result as? [String: Any],
               let status = dict["status"] as? String {
                if status == "PRESSED" {
                    return .pressed(method: dict["method"] as? String ?? "button")
                }
                return .notFound
            }
            return .failed("The page gave no answer to the press")
        } catch {
            if didStartProvisionalAfterPress {
                return .possiblySent
            }
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - Page reading

    /// Counts the form fields present, visible and enabled.
    ///
    /// `didAnswer` is false when the page could not be asked at all. That case
    /// used to be indistinguishable from a genuine zero, so a swallowed error
    /// read as "the form has no fields", concluded the site had changed, and
    /// stepped the user's tracking protection down on the strength of it.
    func verifyFieldsExist() async -> (found: Int, missing: [String], details: [String: String], didAnswer: Bool) {
        guard !isAborted, !Task.isCancelled, let webView else {
            return (0, FormField.allCases.map(\.rawValue), [:], false)
        }
        let js = """
        \(Self.findFieldJS)
        var fieldDefs = defs;
        var found = 0;
        var missing = [];
        var details = {};
        for (var name in fieldDefs) {
            var el = findField(fieldDefs[name]);
            if (el) {
                found++;
                details[name] = 'found:' + (el.id || el.name || el.placeholder || el.tagName).substring(0, 30);
            } else {
                missing.push(name);
                details[name] = 'missing';
            }
        }
        return { found: found, missing: missing, details: details };
        """
        var defs: [String: Any] = [:]
        for field in FormField.allCases {
            defs[field.rawValue] = field.strategies
        }
        do {
            let result = try await webView.callAsyncJavaScript(
                js,
                arguments: ["defs": defs],
                in: nil,
                contentWorld: .defaultClient
            )
            if let dict = result as? [String: Any],
               let found = dict["found"] as? Int,
               let missing = dict["missing"] as? [String],
               let details = dict["details"] as? [String: String] {
                return (found, missing, details, true)
            }
        } catch {
            // Deliberately not treated as "zero fields": see `didAnswer`.
        }
        return (0, FormField.allCases.map(\.rawValue), [:], false)
    }

    func dumpPageStructure() async -> String {
        let js = """
        (function() {
            var info = {};
            info.title = document.title;
            info.url = window.location.href;
            info.readyState = document.readyState;

            var inputs = document.querySelectorAll('input, select, textarea');
            info.inputCount = inputs.length;
            info.inputs = [];
            for (var i = 0; i < Math.min(inputs.length, 20); i++) {
                var inp = inputs[i];
                info.inputs.push({
                    tag: inp.tagName,
                    type: inp.type || '',
                    id: inp.id || '',
                    name: inp.name || '',
                    placeholder: inp.placeholder || '',
                    ariaLabel: inp.getAttribute('aria-label') || '',
                    visible: inp.offsetParent !== null
                });
            }

            var buttons = document.querySelectorAll('button, input[type="submit"], [role="button"]');
            info.buttonCount = buttons.length;
            info.buttons = [];
            for (var i = 0; i < Math.min(buttons.length, 10); i++) {
                var btn = buttons[i];
                info.buttons.push({
                    tag: btn.tagName,
                    type: btn.type || '',
                    id: btn.id || '',
                    text: (btn.textContent || btn.value || '').trim().substring(0, 50)
                });
            }

            var iframes = document.querySelectorAll('iframe');
            info.iframeCount = iframes.length;

            var bodyText = (document.body ? document.body.innerText : '').substring(0, 500);
            info.bodyPreview = bodyText;

            return JSON.stringify(info);
        })();
        """
        return await executeJS(js) ?? "{}"
    }

    private func getContentSize() async -> CGSize? {
        guard let wStr = await executeJS("document.documentElement.scrollWidth"),
              let hStr = await executeJS("document.documentElement.scrollHeight"),
              let w = Double(wStr), let h = Double(hStr) else { return nil }
        return CGSize(width: w, height: h)
    }

    // MARK: - Outcome observation

    /// Wording that settles the verdict, plus the surrounding result copy.
    ///
    /// Defaults to `ResultWording.outcomePhrasesJSArray` for PPSR; a second
    /// gateway (such as BoatFacts) sets its own array so `pageActivity()`,
    /// `outcomeStatements()`, and `locateVerdictRegion(focus:)` read and frame
    /// that gateway's own receipt and decline wording.
    var outcomePhrasesJSArray: String = ResultWording.outcomePhrasesJSArray

    /// Wording a form uses to complain about what was typed into it.
    private static let fieldErrorPhrases: [String] = [
        "invalid card",
        "card number is",
        "enter a valid",
        "is required",
        "please enter",
        "check your details",
        "expired",
    ]

    private static var fieldErrorPhrasesJSArray: String {
        "[" + fieldErrorPhrases.map { "'\($0)'" }.joined(separator: ",") + "]"
    }

    /// One reading of whether the response page is doing anything at all.
    func pageActivity() async -> PageActivity? {
        guard !isAborted, !Task.isCancelled, let webView else { return nil }

        var js = "(function(){"
        js += "if(!document.body)return 'A,0,0,0,0';"
        js += "var t=document.body.innerText||'';var low=t.toLowerCase();"
        js += "var p=\(outcomePhrasesJSArray);var o=0;"
        js += "for(var i=0;i<p.length;i++){if(low.indexOf(p[i])!==-1){o=1;break;}}"
        js += "var e=0;"
        js += "var q=\(Self.fieldErrorPhrasesJSArray);"
        js += "var nodes=document.querySelectorAll('[aria-invalid=\"true\"],[role=\"alert\"],.error,.errors,.is-invalid,.invalid-feedback,.field-error,.field-validation-error,.validation-summary-errors,.help-block');"
        js += "for(var j=0;j<nodes.length;j++){var el=nodes[j];"
        js += "if(el.offsetParent===null)continue;"
        js += "var s=(el.innerText||'').trim();if(s.length>2){e=1;break;}}"
        js += "if(e===0){for(var k=0;k<q.length;k++){if(low.indexOf(q[k])!==-1){e=1;break;}}}"
        js += "var sample=low.length>4000?low.substring(0,4000):low;var h=0;"
        js += "for(var n=0;n<sample.length;n++){h=((h<<5)-h+sample.charCodeAt(n))|0;}"
        js += "return 'A,'+t.length+','+h+','+o+','+e;"
        js += "})();"

        guard let raw = await executeJS(js) else { return nil }
        let fields = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 5, fields[0] == "A" else { return nil }

        return PageActivity(
            url: webView.url?.absoluteString ?? "",
            textLength: Int(fields[1]) ?? 0,
            textDigest: Int(fields[2]) ?? 0,
            // Asked of WebKit rather than of the page: a fetch the page started
            // and never rendered is exactly the traffic worth waiting for.
            isLoading: webView.isLoading,
            statesOutcome: fields[3] == "1",
            showsFieldError: fields[4] == "1"
        )
    }

    // MARK: - Verdict capture

    /// The word that settles a pass crop first, when the gateway uses one
    /// (`"debt"` on PPSR; `nil` on gateways like BoatFacts that frame directly
    /// on `outcomePhrasesJSArray`).
    var verdictWord: String? = "debt"

    /// Where the verdict crop came from, for the log line and for tests.
    nonisolated enum VerdictRegionSource: String, Sendable {
        /// Centred on the first occurrence of "debt" in reading order.
        case debtWord = "first 'debt'"
        /// The tightest element containing any other outcome wording.
        case outcomePhrase = "outcome wording"
        /// Neither was on the page, so the visible page is used.
        case viewport = "visible page"
    }

    /// What the crop should aim at, chosen by what the page said.
    nonisolated enum VerdictFocus: String, Sendable {
        /// A pass: aim at the first "debt", fall back to the outcome block.
        case debtWord
        /// A fail or an uncertain result: aim at the outcome block only.
        case outcomeBlock

        /// Tallest crop worth keeping for this focus, in page points.
        var maxRegionHeight: CGFloat {
            switch self {
            case .debtWord: return 260
            case .outcomeBlock: return 420
            }
        }
    }

    /// Shortest crop that still reads as a sentence rather than a sliver.
    private nonisolated static let minVerdictRegionHeight: CGFloat = 96

    /// Picks the framing from what the page said.
    nonisolated static func verdictFocus(for result: DebugScreenshot.AutoDetectedResult) -> VerdictFocus {
        switch result {
        case .pass: return .debtWord
        case .fail, .unknown: return .outcomeBlock
        }
    }

    /// Locates the region of the page to photograph for the verdict.
    func locateVerdictRegion(focus: VerdictFocus) async -> (rect: CGRect, source: VerdictRegionSource)? {
        guard !isAborted, webView != nil else { return nil }

        var js = "(function(){"
        js += "if(!document.body)return 'NONE';"
        js += "function vis(el){if(!el)return false;var s=window.getComputedStyle(el);"
        js += "return s&&s.visibility!=='hidden'&&s.display!=='none'&&s.opacity!=='0';}"
        if focus == .debtWord, let word = verdictWord, !word.isEmpty {
            // First pass: the word itself, in document order.
            js += "var w=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT,null,false);var n;"
            js += "while((n=w.nextNode())){"
            js += "var raw=n.nodeValue||'';var t=raw.toLowerCase();var k=t.indexOf('\(word)');"
            js += "if(k===-1)continue;"
            js += "var pe=n.parentElement;if(!vis(pe))continue;"
            js += "var tag=pe?pe.tagName:'';if(tag==='SCRIPT'||tag==='STYLE'||tag==='NOSCRIPT')continue;"
            js += "var rg=document.createRange();rg.setStart(n,k);rg.setEnd(n,k+\(word.count));"
            js += "var r=rg.getBoundingClientRect();"
            js += "if(r.width<1||r.height<1)continue;"
            js += "return 'W,'+(r.left+window.scrollX)+','+(r.top+window.scrollY)+','+r.width+','+r.height;"
            js += "}"
        }
        // The tightest element stating outcome wording.
        js += "var p=\(outcomePhrasesJSArray);var best=null;"
        js += "var els=document.querySelectorAll('p,span,div,td,li,h1,h2,h3,h4,strong,b');"
        js += "for(var i=0;i<els.length;i++){"
        js += "var el=els[i];var s=(el.innerText||'').toLowerCase();if(!s)continue;"
        js += "var hit=false;for(var j=0;j<p.length;j++){if(s.indexOf(p[j])!==-1){hit=true;break;}}"
        js += "if(!hit||!vis(el))continue;"
        js += "var er=el.getBoundingClientRect();"
        js += "if(er.width<40||er.height<12)continue;"
        js += "var a=er.width*er.height;"
        js += "if(best===null||a<best.a){best={x:er.left+window.scrollX,y:er.top+window.scrollY,w:er.width,h:er.height,a:a};}"
        js += "}"
        js += "if(best===null)return 'NONE';"
        js += "return 'P,'+best.x+','+best.y+','+best.w+','+best.h;"
        js += "})();"

        guard let raw = await executeJS(js), raw != "NONE" else { return nil }

        let fields = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 5 else { return nil }
        let numbers = fields.dropFirst().compactMap { Double($0) }
        guard numbers.count == 4 else { return nil }

        let hit = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        let pageWidth = max(webView?.bounds.width ?? hit.width, 1)

        if fields[0] == "W" {
            return (Self.band(around: hit, pageWidth: pageWidth, maxHeight: focus.maxRegionHeight), .debtWord)
        }
        return (Self.padded(hit, pageWidth: pageWidth, maxHeight: focus.maxRegionHeight), .outcomePhrase)
    }

    /// A full-width readable band centred on a matched word.
    nonisolated static func band(around word: CGRect, pageWidth: CGFloat, maxHeight: CGFloat) -> CGRect {
        let height = min(maxHeight, max(minVerdictRegionHeight, word.height * 7))
        let y = max(0, word.midY - height / 2)
        return CGRect(x: 0, y: y, width: pageWidth, height: height)
    }

    /// An element rect padded so its text is not cropped flush to the edge.
    nonisolated static func padded(_ rect: CGRect, pageWidth: CGFloat, maxHeight: CGFloat) -> CGRect {
        let padding: CGFloat = 16
        let x = max(0, rect.minX - padding)
        let width = min(pageWidth - x, rect.width + padding * 2)
        let height = min(maxHeight, max(minVerdictRegionHeight, rect.height + padding * 2))
        return CGRect(
            x: x,
            y: max(0, rect.minY - padding),
            width: max(1, width),
            height: height
        )
    }

    /// The widest a verdict photo is rendered at.
    ///
    /// Snapshots default to the device's own scale, so a full-width crop on a 3x
    /// phone is a bitmap around three times wider than the page it came from, and
    /// it stays decoded in memory for as long as the photo is kept. Pinning the
    /// width holds a capture to roughly a tenth of that while staying comfortably
    /// legible for reading a verdict.
    static let captureWidth: CGFloat = 640

    /// Photographs one region of the page at exactly 1.00x.
    func captureRegion(_ region: CGRect?, maxHeight: CGFloat) async -> UIImage? {
        guard !isAborted, let webView else { return nil }

        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true

        if let region, region != .zero {
            let contentHeight = await getContentSize()?.height ?? webView.bounds.height
            config.rect = Self.clampRegion(
                region,
                pageWidth: max(webView.bounds.width, 1),
                contentHeight: max(contentHeight, webView.bounds.height),
                maxHeight: maxHeight
            )
        } else {
            config.rect = webView.bounds
        }

        // Measured off the crop that is actually being taken, not off the page, so
        // a narrow region keeps its own width instead of being stretched to the
        // cap. Left unset, this defaults to the device's scale factor.
        config.snapshotWidth = NSNumber(value: Double(min(Self.captureWidth, max(config.rect.width, 1))))

        do {
            return try await webView.takeSnapshot(configuration: config)
        } catch {
            return nil
        }
    }

    /// Keeps a region inside the page and inside a sane bitmap size.
    nonisolated static func clampRegion(
        _ region: CGRect,
        pageWidth: CGFloat,
        contentHeight: CGFloat,
        maxHeight: CGFloat
    ) -> CGRect {
        let width = max(1, min(region.width, pageWidth))
        let height = max(1, min(region.height, maxHeight))
        let x = min(max(0, region.minX), max(0, pageWidth - width))
        let y = min(max(0, region.minY), max(0, contentHeight - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    func getPageTitle() async -> String {
        await executeJS("document.title") ?? "Unknown"
    }

    func getCurrentURL() async -> String {
        webView?.url?.absoluteString ?? "N/A"
    }

    /// Ceiling on page text read into the app.
    ///
    /// Not a reading window — the register's result pages are a fraction of
    /// this. It exists only so a pathological page cannot pull an unbounded
    /// string across the bridge. The old 3,000-character limit *was* a reading
    /// window, and any verdict below it was invisible: the search was paid for,
    /// the answer was on the page, and the card went round again.
    private static let pageTextLimit = 200_000

    func getPageContent() async -> String {
        let js = "document.body ? document.body.innerText.substring(0, \(Self.pageTextLimit)) : ''"
        return await executeJS(js) ?? ""
    }

    /// The page's own result statements, innermost first-found order.
    ///
    /// Only visible elements carrying outcome wording, with navigation,
    /// banners, footers, headers and links excluded, and only the innermost
    /// element that states it — so a wrapper containing the whole page is never
    /// mistaken for the page's verdict. This is what a pass or fail is read
    /// from; the page's full text never decides a verdict on its own.
    func outcomeStatements() async -> [String] {
        guard !isAborted, !Task.isCancelled, webView != nil else { return [] }

        var js = "(function(){"
        js += "if(!document.body)return '[]';"
        js += "var p=\(outcomePhrasesJSArray);"
        js += "function vis(el){var s=window.getComputedStyle(el);"
        js += "return s&&s.visibility!=='hidden'&&s.display!=='none'&&s.opacity!=='0';}"
        js += "function hit(s){for(var i=0;i<p.length;i++){if(s.indexOf(p[i])!==-1)return true;}return false;}"
        js += "function skip(el){var n=el;"
        js += "while(n&&n!==document.body){var t=n.tagName;"
        js += "if(t==='NAV'||t==='FOOTER'||t==='HEADER'||t==='ASIDE'||t==='A'||t==='BUTTON'"
        js += "||t==='SCRIPT'||t==='STYLE'||t==='NOSCRIPT')return true;"
        js += "var r=n.getAttribute?n.getAttribute('role'):null;"
        js += "if(r==='navigation'||r==='banner'||r==='contentinfo')return true;"
        js += "n=n.parentElement;}return false;}"
        js += "var out=[];"
        js += "var els=document.querySelectorAll('p,span,div,td,th,li,h1,h2,h3,h4,h5,strong,b,em,label,dd,dt');"
        js += "for(var i=0;i<els.length&&out.length<12;i++){var el=els[i];"
        js += "var txt=(el.innerText||'').trim();"
        js += "if(!txt||txt.length>400)continue;"
        js += "if(!hit(txt.toLowerCase()))continue;"
        js += "if(!vis(el)||skip(el))continue;"
        js += "var kids=el.querySelectorAll('*');var nested=false;"
        js += "for(var k=0;k<kids.length;k++){var kt=(kids[k].innerText||'').toLowerCase();"
        js += "if(kt&&hit(kt)){nested=true;break;}}"
        js += "if(nested)continue;"
        js += "out.push(txt.replace(/\\s+/g,' '));}"
        js += "return JSON.stringify(out);"
        js += "})();"

        guard let raw = await executeJS(js), let data = raw.data(using: .utf8) else { return [] }
        guard let parsed = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return parsed
    }

    func checkForIframes() async -> Int {
        let result = await executeJS("document.querySelectorAll('iframe').length")
        return Int(result ?? "0") ?? 0
    }

    // MARK: - JS plumbing

    /// Reads the page with a plain evaluation; `nil` when the page cannot be
    /// reached, which callers treat as the end of whatever they were waiting for.
    private func executeJS(_ js: String) async -> String? {
        guard !isAborted, !Task.isCancelled, let webView else { return nil }
        do {
            let result = try await webView.evaluateJavaScript(js)
            if let str = result as? String {
                return str
            }
            if let num = result as? NSNumber {
                return "\(num)"
            }
            return nil
        } catch {
            return nil
        }
    }

    // MARK: - Navigation policy

    /// Whether a navigation should ever be let through.
    ///
    /// Restricting this to plain http and https removes the system handoff
    /// entirely — a batch check is deliberately allowed to keep running after
    /// the app leaves the foreground, and the system refuses that handoff for an
    /// app that is not in front, which took whole runs down.
    nonisolated static func isNavigable(_ url: URL?) -> Bool {
        guard let scheme = url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}

// MARK: - Navigation record

/// What the last load actually did.
///
/// Kept as a value so the engine and the timeline can copy it without touching
/// WebKit state. Main-frame only: `decidePolicyFor navigationResponse` fires
/// for subframes too, and recording those was what let a frame's 404 overwrite
/// the page's own code.
nonisolated struct NavigationRecord: Sendable, Equatable {
    /// The final main-frame response code.
    var mainStatusCode: Int?
    /// Each server redirect hop, oldest first.
    var redirectChain: [String] = []
    /// The address the page finished at.
    var finalURL: String = ""
    /// A Retry-After hint from the main response, when the server gave one.
    var retryAfter: TimeInterval?

    /// One log-friendly line, without sensitive content.
    var summaryLine: String {
        var parts: [String] = []
        parts.append("HTTP \(mainStatusCode.map(String.init) ?? "—")")
        if !redirectChain.isEmpty {
            parts.append("\(redirectChain.count) redirect\(redirectChain.count == 1 ? "" : "s")")
        }
        if !finalURL.isEmpty {
            parts.append(finalURL)
        }
        return parts.joined(separator: " · ")
    }
}

// `WKNavigationDelegate` is declared `WK_SWIFT_UI_ACTOR`, so every requirement is
// already main-actor isolated — as is this class. These methods therefore must NOT
// be marked `nonisolated`, and the completion-handler variants must not be used.
extension PPSRWebSession: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if isPressObservationArmed {
            didStartProvisionalAfterPress = true
        }
        if navigationRecord.finalURL.isEmpty, let url = webView.url?.absoluteString {
            navigationRecord.finalURL = url
        }
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        if let url = webView.url?.absoluteString {
            navigationRecord.redirectChain.append(url)
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if lastLoadMarks.firstContentMs == nil, let clock = loadClock {
            lastLoadMarks.firstContentMs = clock.elapsedMs
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url?.absoluteString {
            navigationRecord.finalURL = url
        }
        resumePageLoad(with: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let detail = classifyNavigationError(error)
        lastNavigationError = detail
        // Tells the controller to recheck now rather than at the next scheduled
        // tick, so the retry a moment from here already has a working route.
        NetworkController.shared.noteRouteTrouble(detail)
        resumePageLoad(with: false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let detail = classifyNavigationError(error)
        lastNavigationError = detail
        NetworkController.shared.noteRouteTrouble(detail)
        resumePageLoad(with: false)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        BrowserSessionConfigurator.apply(
            preferences: preferences,
            identity: appliedIdentity,
            protection: trackingLevel
        )
        let policy: WKNavigationActionPolicy = Self.isNavigable(navigationAction.request.url) ? .allow : .cancel
        return (policy, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        // Main frame only: a subframe's own document response must never
        // overwrite the page's.
        guard navigationResponse.isForMainFrame,
              let httpResponse = navigationResponse.response as? HTTPURLResponse else {
            return .allow
        }
        navigationRecord.mainStatusCode = httpResponse.statusCode
        if lastLoadMarks.firstResponseMs == nil, let clock = loadClock {
            lastLoadMarks.firstResponseMs = clock.elapsedMs
        }
        if let retryValue = httpResponse.value(forHTTPHeaderField: "Retry-After") {
            navigationRecord.retryAfter = Self.parseRetryAfter(retryValue)
        }
        return .allow
    }

    /// Reads a `Retry-After` header in either form the spec allows.
    ///
    /// Delta-seconds (`120`) or an HTTP-date (`Wed, 21 Oct 2026 07:28:00 GMT`).
    /// Only the first was understood before, so a server that answered in the
    /// second form was ignored and the app substituted a guess of its own —
    /// against the one instruction the register had actually given it.
    nonisolated static func parseRetryAfter(
        _ value: String,
        now: Date = Date()
    ) -> TimeInterval? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let seconds = TimeInterval(trimmed) {
            return seconds >= 0 ? seconds : nil
        }

        guard let date = retryAfterDateFormatter.date(from: trimmed) else { return nil }
        let interval = date.timeIntervalSince(now)
        return interval > 0 ? interval : 0
    }

    /// IMF-fixdate, the form `Retry-After` and `Date` use. Fixed locale and zone:
    /// the header is not written in the user's locale.
    private nonisolated static let retryAfterDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()

    private func classifyNavigationError(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorNotConnectedToInternet:
                return "No internet connection"
            case NSURLErrorTimedOut:
                return "Connection timed out — server unreachable or very slow"
            case NSURLErrorCannotFindHost:
                return "DNS resolution failed — cannot find host '\(PPSREndpoint.host)'"
            case NSURLErrorCannotConnectToHost:
                return "Cannot connect to server — host may be down or port blocked"
            case NSURLErrorNetworkConnectionLost:
                return "Network connection lost during page load"
            case NSURLErrorDNSLookupFailed:
                return "DNS lookup failed — try switching network or DNS"
            case NSURLErrorSecureConnectionFailed:
                return "SSL/TLS handshake failed"
            case NSURLErrorServerCertificateUntrusted:
                return "Server SSL certificate not trusted"
            case NSURLErrorServerCertificateHasBadDate:
                return "Server SSL certificate has expired or invalid date"
            default:
                return "Network error (\(nsError.code)): \(nsError.localizedDescription)"
            }
        }
        if nsError.domain == "WebKitErrorDomain" {
            switch nsError.code {
            case 102:
                return "Frame load interrupted — page redirected during load"
            case 101:
                return "Request cancelled"
            default:
                return "WebKit error (\(nsError.code)): \(nsError.localizedDescription)"
            }
        }
        return "Navigation error: \(error.localizedDescription)"
    }
}

// Keeps expected popup flows inside the same lane instead of spawning a second
// browser the app never shows. Unexpected external links are already cancelled
// by the navigation policy above; what the site opens in a new window stays in
// this one, inside the approved flow.
extension PPSRWebSession: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard Self.isNavigable(navigationAction.request.url) else { return nil }
        webView.load(navigationAction.request)
        return nil
    }
}
