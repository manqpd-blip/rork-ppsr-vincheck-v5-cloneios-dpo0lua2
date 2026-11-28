import Foundation

/// The single source of truth for the PPSR CarCheck endpoint.
///
/// This URL used to be rebuilt with a force-unwrapped `URL(string:)!` in four
/// separate files. Consolidating it here means the string is validated in one
/// audited place, and a typo fails loudly with a readable message instead of a
/// bare `nil`-unwrap trap somewhere in a diagnostic run.
nonisolated enum PPSREndpoint {
    /// Hostname used for DNS resolution and error messages.
    static let host: String = "transact.ppsr.gov.au"

    /// The CarCheck form the automation drives.
    static let url: URL = makeURL(path: "/CarCheck/")

    /// Origin only — used for the TLS handshake probe, which must not follow the
    /// form's redirects.
    static let origin: URL = makeURL(path: "/")

    private static func makeURL(path: String) -> URL {
        guard let url = URL(string: "https://\(host)\(path)") else {
            preconditionFailure("PPSREndpoint is malformed: https://\(host)\(path)")
        }
        return url
    }
}
