import Foundation

/// Typed application errors for cross-layer `throws(AppError)` contracts.
nonisolated enum AppError: Error, Sendable, Equatable {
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

    var category: String {
        switch self {
        case .cancelled: "cancelled"
        case .invalidConfiguration: "configuration"
        case .authenticationRequired, .authenticationFailed: "auth"
        case .network, .timeout: "network"
        case .persistence, .decoding: "persistence"
        case .notFound, .conflict: "state"
        case .security: "security"
        case .unavailable: "unavailable"
        }
    }
}

extension AppError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .cancelled:
            "The operation was cancelled."
        case .invalidConfiguration(let detail):
            detail
        case .authenticationRequired:
            "Sign-in is required."
        case .authenticationFailed(let detail):
            detail
        case .network(let detail):
            detail
        case .timeout:
            "The operation timed out."
        case .persistence(let detail):
            detail
        case .decoding(let detail):
            detail
        case .notFound(let detail):
            detail
        case .conflict(let detail):
            detail
        case .security(let detail):
            detail
        case .unavailable(let detail):
            detail
        }
    }
}
