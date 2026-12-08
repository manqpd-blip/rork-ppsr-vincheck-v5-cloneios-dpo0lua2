import Foundation

/// Surfaces network fallback as first-class state so UI never claims SOCKS/DNS
/// while bytes leave on Direct.
@MainActor
@Observable
final class NetworkSessionCoordinator {
    var isOnFallback: Bool = false
    var fallbackReason: String?

    func noteFallback(reason: String?) {
        isOnFallback = true
        fallbackReason = reason
    }

    func clearFallback() {
        isOnFallback = false
        fallbackReason = nil
    }
}
