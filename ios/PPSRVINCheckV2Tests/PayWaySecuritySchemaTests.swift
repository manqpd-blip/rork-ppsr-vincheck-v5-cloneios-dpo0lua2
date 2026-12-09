import Foundation
import Testing
@testable import PPSRVINCheckV2

/// Direct-route security-check detection must recognise Turnstile, not only
/// the literal `"recaptcha"` string — CapSolver page fallback depends on it.
struct PayWaySecuritySchemaTests {
    @Test func schemaReaderFlagsTurnstileAsSecurityCheck() {
        let json = #"{"fields":[{"name":"cf-turnstile-response","type":"turnstile"}]}"#
        let shape = PayWaySchemaReader.shape(ofJSON: json)
        #expect(shape.mentionsSecurityCheck)

        let lowered = json.lowercased()
        let carries = PayWaySchemaField.securityCheckTypes.contains { lowered.contains($0) }
        #expect(carries)
        #expect(!json.contains("\"recaptcha\""), "fixture is Turnstile-only")
    }

    @Test func schemaReaderFlagsRecaptchaAsSecurityCheck() {
        let json = #"{"type":"recaptcha","sitekey":"abc"}"#
        let shape = PayWaySchemaReader.shape(ofJSON: json)
        #expect(shape.mentionsSecurityCheck)
    }
}
