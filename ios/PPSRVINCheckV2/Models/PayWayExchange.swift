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
            url: PayWayRedaction.sanitize(url, token: token),
            requestHeaders: PayWayRedaction.headers(requestHeaders, token: token),
            requestBody: requestBody.map { PayWayRedaction.sanitize($0, token: token) },
            status: status,
            responseHeaders: PayWayRedaction.headers(responseHeaders, token: token),
            responseBody: responseBody.map { PayWayRedaction.sanitize($0, token: token) },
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

/// Folds live session tokens and cardholder data out of exported exchanges.
///
/// Exports are shared files. Scope tokens remain live handles; PANs/CVVs must
/// never leave the device in plaintext. Placeholders keep field presence visible
/// for diagnostics without shipping CHD.
nonisolated enum PayWayRedaction {
    /// What a folded session token reads as in a report.
    static let tokenPlaceholder = "{scope-token}"
    static let panPlaceholder = "{card-number}"
    static let cvvPlaceholder = "{security-code}"

    private static let sensitiveHeaderNames: Set<String> = [
        "cardnumber", "card_number", "pan", "cvv", "cvc", "cvn",
        "securitycode", "security_code", "cardholdername", "cardholder_name",
    ]

    /// Header values, with session tokens and CHD folded away.
    static func headers(_ headers: [String: String], token: String?) -> [String: String] {
        var folded: [String: String] = [:]
        for (name, value) in headers {
            if sensitiveHeaderNames.contains(name.lowercased().replacingOccurrences(of: "-", with: "")) {
                folded[name] = name.lowercased().contains("cardholder") ? "{cardholder}" : panPlaceholder
                continue
            }
            folded[name] = sanitize(value, token: token)
        }
        return folded
    }

    /// Token fold + CHD redaction for free text.
    static func sanitize(_ text: String, token: String?) -> String {
        redactCardData(in: foldToken(in: text, token: token))
    }

    /// A URL, a body, or any other free text, with the session token folded.
    static func foldToken(in text: String, token: String?) -> String {
        // Short tokens are not folded: a value of a few characters appears by
        // coincidence all over a JSON body, and replacing those would corrupt
        // the very bodies the report exists to carry.
        guard let token, token.count >= 6 else { return text }
        return text.replacingOccurrences(of: token, with: tokenPlaceholder)
    }

    /// Masks digit runs that look like PANs in free text / JSON bodies.
    ///
    /// Operator UI shows full CHD (product decision). Shared exports / troubleshoot
    /// dumps still scrub PAN/CVV so Copy/Share cannot ship plaintext off-device.
    /// Session tokens are folded separately via `foldToken` / `sanitize`.
    static func redactCardData(in text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var i = text.startIndex
        while i < text.endIndex {
            if text[i].isNumber {
                var j = i
                var count = 0
                while j < text.endIndex, text[j].isNumber {
                    j = text.index(after: j)
                    count += 1
                }
                if (13...19).contains(count) {
                    out.append(panPlaceholder)
                } else {
                    out.append(contentsOf: text[i..<j])
                }
                i = j
            } else {
                out.append(text[i])
                i = text.index(after: i)
            }
        }
        for key in ["\"cvv\"", "\"cvc\"", "\"cvn\"", "\"securityCode\""] {
            out = replaceJSONStringValue(in: out, key: key, with: cvvPlaceholder)
        }
        return out
    }

    private static func replaceJSONStringValue(in text: String, key: String, with placeholder: String) -> String {
        var result = text
        var searchStart = result.startIndex
        while let keyRange = result.range(of: key, options: .caseInsensitive, range: searchStart..<result.endIndex) {
            guard let colon = result[keyRange.upperBound...].firstIndex(of: ":") else {
                searchStart = keyRange.upperBound
                continue
            }
            var cursor = result.index(after: colon)
            while cursor < result.endIndex, result[cursor].isWhitespace { cursor = result.index(after: cursor) }
            guard cursor < result.endIndex, result[cursor] == "\"" else {
                searchStart = keyRange.upperBound
                continue
            }
            let valueStart = result.index(after: cursor)
            guard let valueEnd = result[valueStart...].firstIndex(of: "\"") else {
                searchStart = keyRange.upperBound
                continue
            }
            let value = result[valueStart..<valueEnd]
            if value.count == 3 || value.count == 4, value.allSatisfy(\.isNumber) {
                result.replaceSubrange(valueStart..<valueEnd, with: placeholder)
                searchStart = result.index(valueStart, offsetBy: placeholder.count, limitedBy: result.endIndex) ?? result.endIndex
            } else {
                searchStart = valueEnd
            }
        }
        return result
    }
}
