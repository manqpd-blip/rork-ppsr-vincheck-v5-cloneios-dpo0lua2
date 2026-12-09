import Foundation
import Testing
@testable import PPSRVINCheckV2

struct TokenisationPacingTests {
    @Test func interCardDelayGrowsAndCaps() {
        var pacing = TokenisationPacing(
            baseDelayMs: 2_000,
            growthMs: 450,
            maxDelayMs: 8_000,
            rateLimitBackoffMs: [8_000, 16_000]
        )
        pacing.beginRun()
        let first = pacing.nextInterCardDelayMs()
        let second = pacing.nextInterCardDelayMs()
        #expect(first >= 1_500) // ±25% jitter floor on 2000
        #expect(first <= 2_500)
        #expect(second >= first - 500) // grows with cardsSeen, jitter aside
        #expect(second <= 8_000)
    }

    @Test func rateLimitBackoffExhausts() {
        let pacing = TokenisationPacing(
            baseDelayMs: 2_000,
            growthMs: 450,
            maxDelayMs: 8_000,
            rateLimitBackoffMs: [8_000, 16_000, 32_000]
        )
        #expect(pacing.backoffDelayMs(afterAttempts: 0) != nil)
        #expect(pacing.backoffDelayMs(afterAttempts: 2) != nil)
        #expect(pacing.backoffDelayMs(afterAttempts: 3) == nil)
    }
}
