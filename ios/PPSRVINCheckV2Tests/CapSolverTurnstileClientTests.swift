import Foundation
import Testing
@testable import PPSRVINCheckV2

struct CapSolverTurnstileClientTests {
    @Test func missingAPIKeyFailsClosed() async {
        await #expect(throws: CapSolverTurnstileClient.SolveError.self) {
            _ = try await CapSolverTurnstileClient.solve(
                challenge: .init(
                    websiteURL: "https://example.com",
                    websiteKey: "0x4TEST"
                ),
                apiKey: nil
            )
        }
    }

    @Test func emptyAPIKeyFailsClosed() async {
        do {
            _ = try await CapSolverTurnstileClient.solve(
                challenge: .init(
                    websiteURL: "https://example.com",
                    websiteKey: "0x4TEST"
                ),
                apiKey: ""
            )
            Issue.record("expected missingAPIKey")
        } catch let error as CapSolverTurnstileClient.SolveError {
            guard case .missingAPIKey = error else {
                Issue.record("unexpected \(error)")
                return
            }
        } catch {
            Issue.record("unexpected \(error)")
        }
    }
}
