/// Pure Swift mirror of the app target's `AppError` for SPM / Linux static checks.
public enum AppError: Error, Sendable, Equatable {
    case cancelled
    case invalidConfiguration(String)
    case authenticationRequired
    case authenticationFailed(String)
    case network(String)
    case timeout
    case persistence(String)
    case decoding(String)
    case notFound(String)
    case conflict(String)
    case security(String)
    case unavailable(String)
}
