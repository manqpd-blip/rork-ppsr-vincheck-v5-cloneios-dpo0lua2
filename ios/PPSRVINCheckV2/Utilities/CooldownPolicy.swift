import Foundation

/// How long the run pauses before starting the next paid check, per cause.
///
/// Pure policy with no state: the engine and the run loop ask this for a
/// duration, and honour the server's own Retry-After when it gave one. All
/// values are bounded backoff, not random "human-like" jitter.
nonisolated enum CooldownPolicy {
    /// The longest a cooldown may ever pause the run.
    static let maximumCooldown: TimeInterval = 600

    /// The shortest a cooldown may be — a zero would defeat the point.
    static let minimumCooldown: TimeInterval = 5

    /// Cooldown for a page the run just met, or zero when none is needed.
    ///
    /// - Parameter retryAfter: A Retry-After hint from the response, honoured
    ///   for rate limits and server errors when present.
    static func cooldown(for category: ResponseCategory, retryAfter: TimeInterval?) -> TimeInterval {
        switch category {
        case .rateLimited:
            return clamp(retryAfter ?? 60)
        case .serverError:
            return clamp(retryAfter ?? 30)
        case .challengeRequired:
            return clamp(120)
        case .forbiddenAccess:
            return clamp(180)
        case .maintenance:
            return clamp(300)
        case .consentRequired:
            // Consent needs a human, not a timer. The run pauses for user
            // attention rather than retrying on a schedule.
            return clamp(180)
        case .formPage, .resultPass, .resultFail, .resultUnreadable,
             .redirectBlocked, .changedForm, .unknown:
            return 0
        }
    }

    /// Backoff for a plain connection loss, growing with consecutive failures.
    static func connectionBackoff(failures: Int) -> TimeInterval {
        // 2s, 4s, 8s, 16s, capped at 30s.
        let steps = max(1, failures)
        return min(30, TimeInterval(1 << min(steps, 5)))
    }

    private static func clamp(_ value: TimeInterval) -> TimeInterval {
        min(maximumCooldown, max(minimumCooldown, value))
    }
}
