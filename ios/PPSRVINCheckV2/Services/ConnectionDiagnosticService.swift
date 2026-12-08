import Foundation
import Network

nonisolated struct DiagnosticStep: Identifiable, Sendable {
    let id: UUID
    let name: String
    let status: StepStatus
    let detail: String
    let latencyMs: Int?

    nonisolated enum StepStatus: String, Sendable {
        case pending = "Pending"
        case running = "Running"
        case passed = "Passed"
        case failed = "Failed"
        case warning = "Warning"
    }

    init(name: String, status: StepStatus, detail: String, latencyMs: Int? = nil) {
        self.id = UUID()
        self.name = name
        self.status = status
        self.detail = detail
        self.latencyMs = latencyMs
    }
}

nonisolated struct DiagnosticReport: Sendable {
    let steps: [DiagnosticStep]
    let overallHealthy: Bool
    let recommendation: String
    let timestamp: Date

    init(steps: [DiagnosticStep], recommendation: String) {
        self.steps = steps
        self.overallHealthy = steps.allSatisfy { $0.status == .passed || $0.status == .warning }
        self.recommendation = recommendation
        self.timestamp = Date()
    }
}

@MainActor
final class ConnectionDiagnosticService {
    static let shared = ConnectionDiagnosticService()

    private let targetHost = PPSREndpoint.host
    private let targetURL = PPSREndpoint.url

    /// Cached from the System DNS step so the consistency cross-check does not
    /// have to resolve a second time.
    private var systemDNSAddresses: [String] = []

    var isRunning: Bool = false
    var currentStepName: String = ""
    var steps: [DiagnosticStep] = []

    func runFullDiagnostic() async -> DiagnosticReport {
        isRunning = true
        steps = []
        systemDNSAddresses = []
        var allSteps: [DiagnosticStep] = []

        // Revalidate first. No other diagnostic is permitted to create traffic
        // when the selected route is blocked or carries an expired Mullvad proof.
        await NetworkController.shared.refreshGate()
        let routeStep = await testRoute()
        allSteps.append(routeStep)
        steps = allSteps
        guard routeStep.status == .passed else {
            let report = DiagnosticReport(
                steps: allSteps,
                recommendation: "Open Connection, satisfy the selected route, then run diagnostics again. No diagnostic traffic was sent."
            )
            isRunning = false
            return report
        }

        let internetStep = await testInternetConnectivity()
        allSteps.append(internetStep)
        steps = allSteps

        guard internetStep.status != .failed else {
            let report = DiagnosticReport(steps: allSteps, recommendation: "No internet connection detected. Check Wi-Fi or cellular data and try again.")
            isRunning = false
            return report
        }

        let dnsStep = await testDNSResolution()
        allSteps.append(dnsStep)
        steps = allSteps

        let dohStep = await testDoHResolution()
        allSteps.append(dohStep)
        steps = allSteps

        let consistencyStep = await testDNSConsistency()
        allSteps.append(consistencyStep)
        steps = allSteps

        let httpStep = await testHTTPReachability()
        allSteps.append(httpStep)
        steps = allSteps

        guard httpStep.status != .failed else {
            let report = DiagnosticReport(steps: allSteps, recommendation: "PPSR server is unreachable via HTTPS. The server may be down, under maintenance, or blocking your IP. Try switching networks or enabling a VPN.")
            isRunning = false
            return report
        }

        let sslStep = await testSSLCertificate()
        allSteps.append(sslStep)
        steps = allSteps

        let contentStep = await testPageContent()
        allSteps.append(contentStep)
        steps = allSteps

        let recommendation = generateRecommendation(steps: allSteps)
        let report = DiagnosticReport(steps: allSteps, recommendation: recommendation)
        isRunning = false
        return report
    }

    func quickHealthCheck() async -> (healthy: Bool, detail: String) {
        let stopwatch = Stopwatch()
        var request = URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        request.setValue(Self.probeUserAgent, forHTTPHeaderField: "User-Agent")

        do {
            let session = try await NetworkController.shared.authorizedSession()
            let (_, response) = try await session.data(for: request)
            let latencyMs = stopwatch.elapsedMs
            if let http = response as? HTTPURLResponse {
                if http.statusCode >= 200 && http.statusCode < 400 {
                    return (true, "OK (\(http.statusCode)) in \(latencyMs)ms")
                } else {
                    return (false, "HTTP \(http.statusCode) in \(latencyMs)ms")
                }
            }
            return (true, "Response received in \(latencyMs)ms")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    /// What the connection test calls itself.
    ///
    /// A plain tool name that claims to be nothing. This used to be a hardcoded
    /// iPhone running iOS 18 — which matched neither the device a report was
    /// about to claim nor this phone's real identity, so a single connection
    /// announced three different machines within a few seconds of each other.
    /// A diagnostic probe is not pretending to be a browser, so it does not
    /// dress as one.
    nonisolated static let probeUserAgent = "PPSR-VINCheck-Diagnostics/1.0"

    /// Reports what the Connection sheet says about the active route.
    ///
    /// The one step that can explain every other failure: a blocked route
    /// makes connectivity, HTTP and the page test fail together, and that is
    /// the truth the report should lead with rather than bury.
    private func testRoute() async -> DiagnosticStep {
        currentStepName = "Route"
        let controller = NetworkController.shared
        switch controller.gate {
        case .checking:
            return DiagnosticStep(name: "Route", status: .warning, detail: "The \(controller.mode.displayName) route is still being checked")
        case .open(let detail):
            return DiagnosticStep(name: "Route", status: .passed, detail: "\(controller.mode.displayName) — \(detail)")
        case .blocked(let reason):
            return DiagnosticStep(name: "Route", status: .failed, detail: "\(controller.mode.displayName) is blocked — \(reason)")
        }
    }

    private func testInternetConnectivity() async -> DiagnosticStep {
        currentStepName = "Internet Connectivity"

        let testURLs = [
            "https://www.apple.com",
            "https://www.google.com",
            "https://1.1.1.1",
        ].compactMap(URL.init(string:))

        for testURL in testURLs {
            // Timed per attempt so a slow first probe does not inflate the
            // latency reported for the probe that actually succeeded.
            let stopwatch = Stopwatch()
            var request = URLRequest(url: testURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 8)
            request.httpMethod = "HEAD"
            do {
                let session = try await NetworkController.shared.authorizedSession()
                let (_, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode < 400 {
                    return DiagnosticStep(name: "Internet Connectivity", status: .passed, detail: "Connected via \(testURL.host ?? "unknown") (\(http.statusCode))", latencyMs: stopwatch.elapsedMs)
                }
            } catch {
                continue
            }
        }

        return DiagnosticStep(name: "Internet Connectivity", status: .failed, detail: "Cannot reach Apple, Google, or Cloudflare — no internet connection")
    }

    private func testDNSResolution() async -> DiagnosticStep {
        let controller = NetworkController.shared
        switch controller.mode {
        case .encryptedDNS:
            currentStepName = "Encrypted DNS"
            // Asked the way the route asks: the pinned resolver, or a random
            // pass through the enabled pool when Rotate is on. The answer
            // names whichever resolver actually replied.
            if let answer = await controller.resolveAsRouteWould(hostname: targetHost) {
                let who = answer.resolverName ?? controller.dnsResolverLabel
                return DiagnosticStep(name: "Encrypted DNS", status: .passed, detail: "\(who) resolved \(targetHost) → \(answer.addresses.first ?? "?")", latencyMs: answer.latencyMs)
            }
            return DiagnosticStep(name: "Encrypted DNS", status: .failed, detail: controller.dnsRotates ? "None of the enabled resolvers answered" : "The selected resolver did not answer")

        case .socks5:
            currentStepName = "Proxy DNS"
            return DiagnosticStep(name: "Proxy DNS", status: .warning, detail: "Names are resolved by the SOCKS5 route during the HTTPS test; no direct system-DNS probe was sent")

        case .direct, .mullvad:
            currentStepName = "System DNS"
            let stopwatch = Stopwatch()
            switch await SystemDNS.resolveResult(hostname: targetHost) {
            case .failed:
                systemDNSAddresses = []
                return DiagnosticStep(name: "System DNS", status: .failed, detail: "The active system route cannot resolve \(targetHost)")
            case .resolved(let addresses):
                systemDNSAddresses = addresses
                guard !addresses.isEmpty else {
                    return DiagnosticStep(name: "System DNS", status: .failed, detail: "System DNS answered for \(targetHost) with no addresses")
                }
                let preview = addresses.prefix(3).joined(separator: ", ")
                let suffix = addresses.count > 3 ? " (+\(addresses.count - 3) more)" : ""
                return DiagnosticStep(name: "System DNS", status: .passed, detail: "Resolved \(targetHost) → \(preview)\(suffix)", latencyMs: stopwatch.elapsedMs)
            }
        }
    }

    private func testDoHResolution() async -> DiagnosticStep {
        currentStepName = "DoH DNS"

        // In Encrypted DNS mode the chosen resolver *is* the route, so it is
        // probed the same way real traffic is — wire format — and a miss is a
        // real failure, not a warning. In every other mode this step is the
        // Cloudflare cross-check it always was.
        let controller = NetworkController.shared
        if controller.mode == .encryptedDNS {
            let label = controller.dnsResolverLabel
            if let answer = await controller.resolveAsRouteWould(hostname: targetHost) {
                let who = answer.resolverName ?? label
                return DiagnosticStep(name: "DoH DNS", status: .passed, detail: "\(who) resolved \(targetHost) → \(answer.addresses.first ?? "?") — this is the active route", latencyMs: answer.latencyMs)
            }
            return DiagnosticStep(name: "DoH DNS", status: .failed, detail: "\(label) did not answer for \(targetHost) — the Encrypted DNS route is blocked")
        }

        return DiagnosticStep(
            name: "DoH DNS",
            status: .warning,
            detail: "Skipped because DoH is not the active route; no unrelated direct resolver probe was sent"
        )
    }

    /// Cross-checks system DNS against Cloudflare to detect resolver interference.
    ///
    /// Deliberately does *not* warn on a plain IP mismatch: `transact.ppsr.gov.au`
    /// sits behind a load balancer, so two resolvers returning different healthy
    /// addresses is normal and warning on it would just recreate the permanent
    /// false-positive this change set removes. The real interference signal is a
    /// public hostname resolving to a non-routable address.
    private func testDNSConsistency() async -> DiagnosticStep {
        currentStepName = "DNS Consistency"

        guard NetworkController.shared.mode == .direct else {
            return DiagnosticStep(
                name: "DNS Consistency",
                status: .warning,
                detail: "Skipped to avoid bypassing the selected route with a direct Cloudflare cross-check"
            )
        }

        let systemAddresses = systemDNSAddresses.isEmpty
            ? await SystemDNS.resolve(hostname: targetHost)
            : systemDNSAddresses

        guard let answer = await DoHService.resolveViaCloudflare(hostname: targetHost) else {
            guard !systemAddresses.isEmpty else {
                return DiagnosticStep(name: "DNS Consistency", status: .failed, detail: "Neither system DNS nor Cloudflare could resolve \(targetHost) — DNS is not working on this network")
            }
            return DiagnosticStep(name: "DNS Consistency", status: .warning, detail: "Cannot cross-check: Cloudflare returned no A record. System DNS says \(systemAddresses.joined(separator: ", ")).")
        }

        guard !systemAddresses.isEmpty else {
            return DiagnosticStep(name: "DNS Consistency", status: .warning, detail: "Cannot cross-check: system DNS returned no addresses. Cloudflare says \(answer.ip).", latencyMs: answer.latencyMs)
        }

        let hijacked = systemAddresses.filter(SystemDNS.isNonRoutable)
        if !hijacked.isEmpty {
            return DiagnosticStep(name: "DNS Consistency", status: .failed, detail: "System DNS returned a private address (\(hijacked.joined(separator: ", "))) for a public host while Cloudflare returned \(answer.ip) — DNS is being intercepted. Switch networks or change your DNS server.", latencyMs: answer.latencyMs)
        }

        if systemAddresses.contains(answer.ip) {
            return DiagnosticStep(name: "DNS Consistency", status: .passed, detail: "System DNS and Cloudflare agree on \(answer.ip)", latencyMs: answer.latencyMs)
        }

        return DiagnosticStep(name: "DNS Consistency", status: .passed, detail: "Both resolvers returned routable addresses (system: \(systemAddresses.prefix(2).joined(separator: ", ")) · Cloudflare: \(answer.ip)) — normal for a load-balanced host", latencyMs: answer.latencyMs)
    }

    private func testHTTPReachability() async -> DiagnosticStep {
        currentStepName = "HTTPS Reachability"
        let stopwatch = Stopwatch()

        var request = URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue(Self.probeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")

        do {
            let session = try await NetworkController.shared.authorizedSession()
            let (data, response) = try await session.data(for: request)
            let latencyMs = stopwatch.elapsedMs

            if let http = response as? HTTPURLResponse {
                if http.statusCode >= 200 && http.statusCode < 300 {
                    return DiagnosticStep(name: "HTTPS Reachability", status: .passed, detail: "HTTP \(http.statusCode) — \(data.count) bytes received", latencyMs: latencyMs)
                } else if http.statusCode >= 300 && http.statusCode < 400 {
                    let location = http.value(forHTTPHeaderField: "Location") ?? "unknown"
                    return DiagnosticStep(name: "HTTPS Reachability", status: .warning, detail: "HTTP \(http.statusCode) redirect to \(location)", latencyMs: latencyMs)
                } else if http.statusCode == 403 {
                    return DiagnosticStep(name: "HTTPS Reachability", status: .failed, detail: "HTTP 403 Forbidden — the server refused this connection. Changing browser identity has no measured effect; try a different network or wait for the cooldown.", latencyMs: latencyMs)
                } else if http.statusCode == 503 {
                    return DiagnosticStep(name: "HTTPS Reachability", status: .failed, detail: "HTTP 503 Service Unavailable — server is likely under maintenance", latencyMs: latencyMs)
                } else {
                    return DiagnosticStep(name: "HTTPS Reachability", status: .failed, detail: "HTTP \(http.statusCode) — \(Self.textPreview(of: data, limit: 200))", latencyMs: latencyMs)
                }
            }
            return DiagnosticStep(name: "HTTPS Reachability", status: .warning, detail: "Response received but could not parse HTTP status", latencyMs: latencyMs)
        } catch let error as NSError {
            let latencyMs = stopwatch.elapsedMs
            let detail = classifyURLError(error)
            return DiagnosticStep(name: "HTTPS Reachability", status: .failed, detail: detail, latencyMs: latencyMs)
        }
    }

    /// Decodes a response body for display.
    ///
    /// Not every error page is UTF-8 — Australian government infrastructure has
    /// served ISO-8859-1 error documents — so fall back through Latin-1 before
    /// giving up and reporting the byte count.
    private static func textPreview(of data: Data, limit: Int) -> String {
        let slice = data.prefix(limit)
        if let utf8 = String(data: slice, encoding: .utf8) {
            return utf8
        }
        if let latin1 = String(data: slice, encoding: .isoLatin1) {
            return "\(latin1) [decoded as ISO-8859-1]"
        }
        return "(\(data.count) bytes of non-text data)"
    }

    private func testSSLCertificate() async -> DiagnosticStep {
        currentStepName = "SSL/TLS"
        let stopwatch = Stopwatch()

        var request = URLRequest(url: PPSREndpoint.origin)
        request.httpMethod = "HEAD"

        do {
            let session = try await NetworkController.shared.authorizedSession()
            let (_, response) = try await session.data(for: request)
            let latencyMs = stopwatch.elapsedMs
            if let http = response as? HTTPURLResponse {
                return DiagnosticStep(name: "SSL/TLS Certificate", status: .passed, detail: "TLS handshake successful (HTTP \(http.statusCode))", latencyMs: latencyMs)
            }
            return DiagnosticStep(name: "SSL/TLS Certificate", status: .passed, detail: "TLS handshake successful", latencyMs: latencyMs)
        } catch let error as NSError {
            let latencyMs = stopwatch.elapsedMs
            if error.domain == NSURLErrorDomain && (error.code == NSURLErrorServerCertificateUntrusted || error.code == NSURLErrorServerCertificateHasBadDate || error.code == NSURLErrorServerCertificateHasUnknownRoot) {
                return DiagnosticStep(name: "SSL/TLS Certificate", status: .failed, detail: "SSL certificate error: \(error.localizedDescription)", latencyMs: latencyMs)
            }
            return DiagnosticStep(name: "SSL/TLS Certificate", status: .warning, detail: "SSL check inconclusive: \(error.localizedDescription)", latencyMs: latencyMs)
        }
    }

    /// Inspects the *rendered* page rather than the HTML source.
    ///
    /// The previous implementation fetched raw HTML and string-matched for
    /// `<form>`/`vin`/`email`/`card`. CarCheck ships a ~2.5 KB JavaScript app
    /// shell and builds the form client-side, so those tokens are never present
    /// in the source and the step could not pass by construction. This drives a
    /// real WKWebView and reuses the field detection that already works during
    /// live card tests, so the result matches what automation will actually see.
    private func testPageContent() async -> DiagnosticStep {
        currentStepName = "Page Content"
        let stopwatch = Stopwatch()

        let session = PPSRWebSession()
        session.adoptIdentity(BrowserIdentitySettings.shared.peekIdentity())
        await session.adoptProtection(TrackingProtectionSettings.shared.level)
        await session.setUp()
        defer { session.tearDown() }

        let load = await session.loadPage(timeout: 20)
        guard case .loaded = load else {
            let reason = session.lastNavigationError ?? "page did not finish rendering"
            let httpCode = session.lastHTTPStatusCode.map { " (HTTP \($0))" } ?? ""
            return DiagnosticStep(name: "Page Content", status: .failed, detail: "Could not render page: \(reason)\(httpCode)", latencyMs: stopwatch.elapsedMs)
        }

        let visibleText = await session.getPageContent().lowercased()
        let latencyMs = stopwatch.elapsedMs

        // Matched against visible text only, using specific phrases. The old
        // source-based matching hit these words inside inline scripts and CSS.
        let maintenancePhrases = ["under maintenance", "down for maintenance", "temporarily unavailable", "service unavailable"]
        if let phrase = maintenancePhrases.first(where: visibleText.contains) {
            return DiagnosticStep(name: "Page Content", status: .failed, detail: "Page says \"\(phrase)\" — site is temporarily down", latencyMs: latencyMs)
        }

        let blockedPhrases = ["access denied", "access to this page has been blocked", "403 forbidden", "you have been blocked"]
        if let phrase = blockedPhrases.first(where: visibleText.contains) {
            return DiagnosticStep(name: "Page Content", status: .failed, detail: "Page says \"\(phrase)\" — IP may be banned", latencyMs: latencyMs)
        }

        let captchaPhrases = ["captcha", "verify you are human", "unusual traffic", "are you a robot"]
        if let phrase = captchaPhrases.first(where: visibleText.contains) {
            return DiagnosticStep(name: "Page Content", status: .warning, detail: "Challenge detected (\"\(phrase)\") — automation may be blocked", latencyMs: latencyMs)
        }

        let verification = await session.verifyFieldsExist()

        // Thresholds mirror AutomationEngine.performCheck so the diagnostic never
        // disagrees with what a real test would conclude.
        if verification.found == 6 {
            return DiagnosticStep(name: "Page Content", status: .passed, detail: "All 6 form fields rendered and interactive", latencyMs: latencyMs)
        }

        if verification.found > 0 {
            return DiagnosticStep(name: "Page Content", status: .warning, detail: "\(verification.found)/6 fields rendered — missing: \(verification.missing.joined(separator: ", "))", latencyMs: latencyMs)
        }

        let iframes = await session.checkForIframes()
        let iframeHint = iframes > 0 ? " \(iframes) iframe(s) present — fields may be in a cross-origin frame." : ""
        return DiagnosticStep(name: "Page Content", status: .failed, detail: "Page rendered but 0/6 form fields found — DOM structure has likely changed.\(iframeHint)", latencyMs: latencyMs)
    }

    private func classifyURLError(_ error: NSError) -> String {
        guard error.domain == NSURLErrorDomain else {
            return "Error: \(error.localizedDescription)"
        }
        switch error.code {
        case NSURLErrorNotConnectedToInternet:
            return "Device is not connected to the internet"
        case NSURLErrorTimedOut:
            return "Connection timed out — server may be slow or unreachable"
        case NSURLErrorCannotFindHost:
            return "Cannot find host '\(targetHost)' — DNS resolution failed. Try switching DNS or network."
        case NSURLErrorCannotConnectToHost:
            return "Cannot connect to host — server may be down or port blocked"
        case NSURLErrorNetworkConnectionLost:
            return "Network connection was lost during request"
        case NSURLErrorDNSLookupFailed:
            return "DNS lookup failed — try switching to a different network or DNS provider"
        case NSURLErrorSecureConnectionFailed:
            return "Secure connection failed — SSL/TLS handshake error"
        case NSURLErrorServerCertificateUntrusted:
            return "Server certificate is not trusted — possible MITM or expired cert"
        case NSURLErrorServerCertificateHasBadDate:
            return "Server certificate date is invalid — check device date/time settings"
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            return "App Transport Security blocked the connection"
        default:
            return "Network error (\(error.code)): \(error.localizedDescription)"
        }
    }

    private func generateRecommendation(steps: [DiagnosticStep]) -> String {
        let failed = steps.filter { $0.status == .failed }
        let warnings = steps.filter { $0.status == .warning }

        if failed.isEmpty && warnings.isEmpty {
            return "All checks passed. Connection to PPSR is healthy and the CarCheck form renders with all 6 fields."
        }

        if let routeFail = failed.first(where: { $0.name == "Route" }) {
            return "The route is blocked: \(routeFail.detail). Open Connection from the home screen chip and fix the route before running anything."
        }

        if failed.contains(where: { $0.name == "Internet Connectivity" }) {
            return "No internet connection. Connect to Wi-Fi or enable cellular data."
        }

        if failed.contains(where: { $0.name == "DNS Consistency" }) {
            return "Your DNS answers are being intercepted. Try: 1) Switch networks (Wi-Fi ↔ cellular). 2) Set DNS to 1.1.1.1 in device Settings. 3) Disable any content filter or VPN profile."
        }

        if failed.contains(where: { $0.name == "System DNS" }) {
            if steps.first(where: { $0.name == "DoH DNS" })?.status == .passed {
                return "System DNS is failing but DNS-over-HTTPS works. Open Connection from the home screen and pick Encrypted DNS, or switch to a different network/DNS server."
            }
            return "DNS resolution is failing. Try: 1) Switch networks (Wi-Fi ↔ cellular). 2) Change DNS to 1.1.1.1 or 8.8.8.8 in device Settings. 3) Restart your router."
        }

        if let httpFail = failed.first(where: { $0.name == "HTTPS Reachability" }) {
            if httpFail.detail.contains("403") || httpFail.detail.contains("blocking") {
                return "PPSR is refusing requests from this connection. Try: 1) Switch to a different network/IP. 2) Wait for the cooldown and retry. There is no identity setting that changes a server refusal."
            }
            if httpFail.detail.contains("503") || httpFail.detail.contains("maintenance") {
                return "PPSR server is under maintenance or overloaded. Wait and try again later."
            }
            if httpFail.detail.contains("timed out") {
                return "Connection to PPSR is timing out. Try: 1) Switch networks. 2) Check if a VPN is interfering. 3) Try again in a few minutes."
            }
            return "Cannot reach PPSR server. Try switching networks, disabling VPN, or waiting for the server to recover."
        }

        if let contentFail = failed.first(where: { $0.name == "Page Content" }) {
            if contentFail.detail.contains("maintenance") || contentFail.detail.contains("temporarily down") {
                return "PPSR website is under maintenance. Wait for the site to come back online."
            }
            if contentFail.detail.contains("banned") || contentFail.detail.contains("denied") || contentFail.detail.contains("blocked") {
                return "Access to PPSR is being denied. Your IP may be rate-limited. Switch networks or wait before retrying."
            }
            if contentFail.detail.contains("0/6 form fields") {
                return "The page loads but the form no longer renders as expected. The CarCheck page layout has likely changed — field selectors need updating before tests can pass."
            }
            if contentFail.detail.contains("Could not render") {
                return "The CarCheck page would not finish rendering. Try switching networks, then re-run diagnostics."
            }
        }

        if !warnings.isEmpty && failed.isEmpty {
            let warningNames = warnings.map(\.name).joined(separator: ", ")
            return "Connection is usable but has warnings (\(warningNames)). Testing should work and may just be less reliable."
        }

        return "Multiple issues detected. Try: 1) Switch to a different network. 2) Check the Connection sheet's route. 3) Wait for the cooldown and retry."
    }
}
