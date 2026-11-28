import Foundation

/// What one call cost, split into the phases that fail for different reasons.
///
/// A single "took 9 seconds" cannot be repaired. The same 9 seconds shown as
/// `dns 8400ms · connect 40ms · first byte 60ms` names a resolver, and
/// `dns 4ms · connect 12ms · first byte 8900ms` names the biller's service.
/// Everything except the total comes from the system's own task metrics, so
/// each figure is optional: a reused connection resolves and connects nothing.
nonisolated struct PayWayTiming: Sendable, Codable, Equatable {
    /// Whole-call time measured by the app. Always present.
    let totalMs: Int
    /// Name resolution.
    let dnsMs: Int?
    /// Opening the connection, TLS included.
    let connectMs: Int?
    /// The TLS handshake inside that connection.
    let tlsMs: Int?
    /// Request sent to the first byte of the answer.
    let firstByteMs: Int?

    static func measured(totalMs: Int) -> PayWayTiming {
        PayWayTiming(totalMs: totalMs, dnsMs: nil, connectMs: nil, tlsMs: nil, firstByteMs: nil)
    }

    /// The breakdown as one line, omitting whatever the system did not measure.
    var line: String {
        var parts: [String] = []
        if let dnsMs { parts.append("dns \(dnsMs)ms") }
        if let connectMs { parts.append("connect \(connectMs)ms") }
        if let tlsMs { parts.append("tls \(tlsMs)ms") }
        if let firstByteMs { parts.append("first byte \(firstByteMs)ms") }
        parts.append("total \(totalMs)ms")
        return parts.joined(separator: " · ")
    }
}

/// One request and the answer it got, whole.
///
/// Recorded for every call a check makes, whether it worked or not. This is the
/// part of a report a repair actually reads: a step that says "refused" is a
/// symptom, and the request that was refused plus the words the service used
/// are the diagnosis.
///
/// Recorded whole. Nothing is hidden, in the report or anywhere else: this is
/// the user's own card being sent to the user's own biller, and a report that
/// blanks out the very field that was refused cannot be used to diagnose the
/// refusal. Only the live session token is folded away, and for a reason that
/// is not privacy — an exported token is a session someone else could resume.
nonisolated struct PayWayExchange: Identifiable, Sendable, Codable, Equatable {
    let id: String
    /// The check this call belongs to.
    let step: String
    /// `route` or `phone network` — a comparison is worthless if the two
    /// halves cannot be told apart.
    let routeLabel: String
    /// Which pass of the sequence made this call.
    let pass: Int
    let method: String
    let url: String
    let requestHeaders: [String: String]
    let requestBody: String?
    let status: Int?
    let responseHeaders: [String: String]
    let responseBody: String?
    let responseBytes: Int
    let timing: PayWayTiming
    /// `h2`, `http/1.1`, and so on.
    let protocolName: String?
    let remoteAddress: String?
    /// Whether the system says this call went through a proxy. The one honest
    /// answer to "is my route actually carrying the payment".
    let viaProxy: Bool?
    let reusedConnection: Bool?
    /// Set when the call never completed at all.
    let transportError: String?

    init(
        id: String = UUID().uuidString,
        step: String,
        routeLabel: String,
        pass: Int,
        method: String,
        url: String,
        requestHeaders: [String: String],
        requestBody: String?,
        status: Int?,
        responseHeaders: [String: String],
        responseBody: String?,
        responseBytes: Int,
        timing: PayWayTiming,
        protocolName: String? = nil,
        remoteAddress: String? = nil,
        viaProxy: Bool? = nil,
        reusedConnection: Bool? = nil,
        transportError: String? = nil
    ) {
        self.id = id
        self.step = step
        self.routeLabel = routeLabel
        self.pass = pass
        self.method = method
        self.url = url
        self.requestHeaders = requestHeaders
        self.requestBody = requestBody
        self.status = status
        self.responseHeaders = responseHeaders
        self.responseBody = responseBody
        self.responseBytes = responseBytes
        self.timing = timing
        self.protocolName = protocolName
        self.remoteAddress = remoteAddress
        self.viaProxy = viaProxy
        self.reusedConnection = reusedConnection
        self.transportError = transportError
    }

    /// A copy with a token folded away that was not known at capture time.
    ///
    /// The call that opens a payment session is written down before its answer
    /// has been read, and that answer is the thing carrying the token. Without
    /// this, the single most useful exchange in the report would be the one
    /// holding a live session token — not a privacy matter but a live handle
    /// that anyone holding the export could resume the session with.
    func rescrubbed(token: String) -> PayWayExchange {
        PayWayExchange(
            id: id,
            step: step,
            routeLabel: routeLabel,
            pass: pass,
            method: method,
            url: PayWayRedaction.foldToken(in: url, token: token),
            requestHeaders: PayWayRedaction.headers(requestHeaders, token: token),
            requestBody: requestBody.map { PayWayRedaction.foldToken(in: $0, token: token) },
            status: status,
            responseHeaders: PayWayRedaction.headers(responseHeaders, token: token),
            responseBody: responseBody.map { PayWayRedaction.foldToken(in: $0, token: token) },
            responseBytes: responseBytes,
            timing: timing,
            protocolName: protocolName,
            remoteAddress: remoteAddress,
            viaProxy: viaProxy,
            reusedConnection: reusedConnection,
            transportError: transportError
        )
    }

    /// The connection facts as one line, for the export.
    var connectionLine: String {
        var parts: [String] = []
        if let protocolName, !protocolName.isEmpty { parts.append(protocolName) }
        if let remoteAddress, !remoteAddress.isEmpty { parts.append(remoteAddress) }
        if let viaProxy { parts.append(viaProxy ? "via proxy" : "no proxy") }
        if let reusedConnection, reusedConnection { parts.append("reused connection") }
        return parts.joined(separator: " · ")
    }
}

/// Folds the live session token out of a recorded exchange, and nothing else.
///
/// **This used to remove card data and no longer does, deliberately.** It hid
/// the card number, the security code, the cardholder name and every field
/// whose name merely resembled one of those — which meant the one report whose
/// entire purpose is showing what was sent to the biller showed `[removed]`
/// exactly where the answer was. A refused field cannot be diagnosed from a
/// report that blanks the field. These are the user's own cards, going to the
/// user's own biller, read on the user's own phone, so the report now carries
/// them whole.
///
/// The scope token is still folded away, and not for privacy: it is a live
/// handle on an open payment session, and an export is a file that gets mailed
/// around. A token in one is a session a stranger could resume. It is replaced
/// rather than deleted so the report still shows where it appeared.
nonisolated enum PayWayRedaction {
    /// What a folded session token reads as in a report.
    static let tokenPlaceholder = "{scope-token}"

    /// Header values, with any session token folded away.
    static func headers(_ headers: [String: String], token: String?) -> [String: String] {
        var folded: [String: String] = [:]
        for (name, value) in headers {
            folded[name] = foldToken(in: value, token: token)
        }
        return folded
    }

    /// A URL, a body, or any other free text, with the session token folded.
    static func foldToken(in text: String, token: String?) -> String {
        // Short tokens are not folded: a value of a few characters appears by
        // coincidence all over a JSON body, and replacing those would corrupt
        // the very bodies the report exists to carry.
        guard let token, token.count >= 6 else { return text }
        return text.replacingOccurrences(of: token, with: tokenPlaceholder)
    }
}
