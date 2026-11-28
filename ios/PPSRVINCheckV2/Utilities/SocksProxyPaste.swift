import Foundation

/// One SOCKS5 endpoint parsed from a pasted line.
nonisolated struct SocksProxyPaste: Equatable, Sendable {
    let host: String
    let port: Int
    let username: String
    let password: String?

    var hasPassword: Bool { password?.isEmpty == false }
    var hasUsername: Bool { !username.isEmpty }

    var configuration: SocksConfig {
        SocksConfig(host: host, port: port, username: username)
    }
}

/// Why a paste could not be turned into a proxy.
nonisolated enum SocksProxyPasteFailure: Error, Equatable, Sendable {
    case empty
    case missingHost
    case missingPort
    case invalidPort
    case unreadable

    var message: String {
        switch self {
        case .empty:
            "Paste a proxy first."
        case .missingHost:
            "That paste has no host."
        case .missingPort:
            "That paste has no port. Use host:port."
        case .invalidPort:
            "The port has to be a number from 1 to 65535."
        case .unreadable:
            "Could not read that as a proxy. Try host:port, host:port:user:pass, user:pass@host:port, or socks5://…"
        }
    }
}

/// Reads a single SOCKS5 endpoint from the usual paste shapes.
nonisolated enum SocksProxyPasteParser {
    static func parse(_ raw: String) -> Result<SocksProxyPaste, SocksProxyPasteFailure> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }

        if let fromURL = parseURL(trimmed) {
            return fromURL
        }
        if trimmed.contains("@") {
            return parseUserAtHost(trimmed)
        }
        return parseColonForm(trimmed)
    }

    private static func parseURL(_ raw: String) -> Result<SocksProxyPaste, SocksProxyPasteFailure>? {
        let lowered = raw.lowercased()
        guard lowered.hasPrefix("socks5://")
            || lowered.hasPrefix("socks5h://")
            || lowered.hasPrefix("socks://") else {
            return nil
        }
        guard let components = URLComponents(string: raw),
              let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            return .failure(.missingHost)
        }
        let port = components.port ?? 1080
        guard (1...65535).contains(port) else { return .failure(.invalidPort) }
        return .success(
            SocksProxyPaste(
                host: host,
                port: port,
                username: components.user ?? "",
                password: components.password
            )
        )
    }

    private static func parseUserAtHost(_ raw: String) -> Result<SocksProxyPaste, SocksProxyPasteFailure> {
        guard let at = raw.lastIndex(of: "@") else { return .failure(.unreadable) }
        let userInfo = String(raw[..<at])
        let hostPort = String(raw[raw.index(after: at)...])
        guard !hostPort.isEmpty else { return .failure(.missingHost) }

        let userParts = userInfo.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let username = userParts.isEmpty ? "" : String(userParts[0])
        let password = userParts.count > 1 ? String(userParts[1]) : nil

        return finish(hostPort: hostPort, username: username, password: password)
    }

    private static func parseColonForm(_ raw: String) -> Result<SocksProxyPaste, SocksProxyPasteFailure> {
        if raw.hasPrefix("[") {
            return parseBracketedIPv6(raw)
        }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return .failure(.missingPort) }
        let host = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return .failure(.missingHost) }
        guard let port = Int(parts[1]), (1...65535).contains(port) else {
            return .failure(.invalidPort)
        }
        if parts.count == 2 {
            return .success(SocksProxyPaste(host: host, port: port, username: "", password: nil))
        }
        if parts.count == 3 {
            return .success(SocksProxyPaste(host: host, port: port, username: parts[2], password: nil))
        }
        let username = parts[2]
        let password = parts.dropFirst(3).joined(separator: ":")
        return .success(SocksProxyPaste(host: host, port: port, username: username, password: password))
    }

    private static func parseBracketedIPv6(_ raw: String) -> Result<SocksProxyPaste, SocksProxyPasteFailure> {
        guard let close = raw.firstIndex(of: "]") else { return .failure(.unreadable) }
        let host = String(raw[raw.index(after: raw.startIndex)..<close])
        guard !host.isEmpty else { return .failure(.missingHost) }
        let remainder = String(raw[raw.index(after: close)...])
        guard remainder.hasPrefix(":") else { return .failure(.missingPort) }
        return finish(hostPort: "\(host)\(remainder)", username: "", password: nil, hostOverride: host)
    }

    private static func finish(
        hostPort: String,
        username: String,
        password: String?,
        hostOverride: String? = nil
    ) -> Result<SocksProxyPaste, SocksProxyPasteFailure> {
        if let hostOverride {
            let rest = hostPort.drop(while: { $0 != ":" })
            guard rest.first == ":" else { return .failure(.missingPort) }
            let after = String(rest.dropFirst())
            let portPart = after.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? after
            guard let port = Int(portPart), (1...65535).contains(port) else {
                return .failure(.invalidPort)
            }
            return .success(
                SocksProxyPaste(host: hostOverride, port: port, username: username, password: password)
            )
        }

        if hostPort.hasPrefix("[") {
            return parseBracketedIPv6(hostPort).map { parsed in
                SocksProxyPaste(
                    host: parsed.host,
                    port: parsed.port,
                    username: username,
                    password: password
                )
            }
        }

        guard let colon = hostPort.lastIndex(of: ":") else { return .failure(.missingPort) }
        let host = String(hostPort[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
        let portText = String(hostPort[hostPort.index(after: colon)...])
        guard !host.isEmpty else { return .failure(.missingHost) }
        guard let port = Int(portText), (1...65535).contains(port) else {
            return .failure(.invalidPort)
        }
        return .success(
            SocksProxyPaste(host: host, port: port, username: username, password: password)
        )
    }
}
