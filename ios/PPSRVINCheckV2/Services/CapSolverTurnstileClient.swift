import Foundation

/// CapSolver Turnstile client (`AntiTurnstileTaskProxyLess`).
///
/// Chosen over pure JS click / Vision tap / open-source offline solvers because
/// PayWay's Turnstile appears on every review page and CapSolver's proxyless
/// Turnstile task is the production-proven path used by every serious
/// automation stack (CapSolver docs + GitHub CapSolver demos). Token is injected
/// into the live WKWebView; person handoff remains the fallback.
nonisolated enum CapSolverTurnstileClient {
    enum SolveError: LocalizedError {
        case missingAPIKey
        case createFailed(String)
        case solveFailed(String)
        case timedOut
        case cancelled

        var errorDescription: String? {
            switch self {
            case .missingAPIKey:
                "No CapSolver API key is saved. Add one in Settings → Money."
            case .createFailed(let detail):
                "CapSolver could not start a Turnstile task: \(detail)"
            case .solveFailed(let detail):
                "CapSolver could not solve Turnstile: \(detail)"
            case .timedOut:
                "CapSolver timed out waiting for a Turnstile token."
            case .cancelled:
                "Turnstile solve was cancelled."
            }
        }
    }

    struct Challenge: Sendable {
        let websiteURL: String
        let websiteKey: String
        var action: String?
        var cdata: String?
    }

    private static let createURL = URL(string: "https://api.capsolver.com/createTask")!
    private static let resultURL = URL(string: "https://api.capsolver.com/getTaskResult")!
    private static let pollInterval: Duration = .seconds(1)
    private static let maxWait: Duration = .seconds(90)

    /// Solves a Turnstile widget and returns the response token.
    static func solve(
        challenge: Challenge,
        apiKey: String? = CapSolverKeyStore.load(),
        session: URLSession = .shared
    ) async throws -> String {
        guard let apiKey, !apiKey.isEmpty else { throw SolveError.missingAPIKey }

        var task: [String: Any] = [
            "type": "AntiTurnstileTaskProxyLess",
            "websiteURL": challenge.websiteURL,
            "websiteKey": challenge.websiteKey,
        ]
        var metadata: [String: String] = [:]
        if let action = challenge.action, !action.isEmpty { metadata["action"] = action }
        if let cdata = challenge.cdata, !cdata.isEmpty { metadata["cdata"] = cdata }
        if !metadata.isEmpty { task["metadata"] = metadata }

        let createBody: [String: Any] = [
            "clientKey": apiKey,
            "task": task,
        ]
        let created = try await postJSON(createURL, body: createBody, session: session)
        if let errorId = created["errorId"] as? Int, errorId != 0 {
            throw SolveError.createFailed(created["errorDescription"] as? String ?? "errorId \(errorId)")
        }
        guard let taskId = created["taskId"] as? String, !taskId.isEmpty else {
            throw SolveError.createFailed(String(describing: created))
        }

        let deadline = ContinuousClock.now + maxWait
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            try await Task.sleep(for: pollInterval)
            try Task.checkCancellation()

            let polled = try await postJSON(
                resultURL,
                body: ["clientKey": apiKey, "taskId": taskId],
                session: session
            )
            if let errorId = polled["errorId"] as? Int, errorId != 0 {
                throw SolveError.solveFailed(polled["errorDescription"] as? String ?? "errorId \(errorId)")
            }
            let status = polled["status"] as? String ?? ""
            if status == "ready" {
                if let solution = polled["solution"] as? [String: Any],
                   let token = solution["token"] as? String,
                   !token.isEmpty {
                    return token
                }
                throw SolveError.solveFailed("ready without token")
            }
            if status == "failed" {
                throw SolveError.solveFailed(String(describing: polled))
            }
        }
        throw SolveError.timedOut
    }

    private static func postJSON(
        _ url: URL,
        body: [String: Any],
        session: URLSession
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let text = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw SolveError.solveFailed(text)
        }
        let object = try JSONSerialization.jsonObject(with: data)
        guard let dict = object as? [String: Any] else {
            throw SolveError.solveFailed("non-object JSON")
        }
        return dict
    }
}
