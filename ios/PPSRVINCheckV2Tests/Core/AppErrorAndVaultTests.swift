import Foundation
import Testing
@testable import PPSRVINCheckV2

struct AppErrorAndVaultTests {
    @Test func appErrorEquality() {
        #expect(AppError.timeout == AppError.timeout)
        #expect(AppError.network("a") != AppError.network("b"))
    }

    @Test func cardVaultRoundTrip() throws {
        let plain = Data("{\"number\":\"4111111111111111\"}".utf8)
        let sealed = try CardVault.seal(plain)
        #expect(CardVault.isSealedPayload(sealed))
        #expect(!CardVault.isSealedPayload(plain))
        let opened = try CardVault.open(sealed)
        #expect(opened == plain)
    }

    @Test func cardVaultAcceptsLegacyPlaintext() throws {
        let plain = Data("[]".utf8)
        let opened = try CardVault.open(plain)
        #expect(opened == plain)
    }

    @Test func cardDigitsShowFullNumber() {
        let shown = CardDigits.masked("4242424242424242")
        #expect(shown == "4242 4242 4242 4242")
        let pipe = CardDigits.maskedPipeLine("4242424242424242|12|30|123")
        #expect(pipe.hasSuffix("123"))
        #expect(pipe.hasPrefix("4242 4242 4242 4242"))
    }

    @Test func payWayRedactionLeavesPANIntact() {
        let body = #"{"cardNumber":"4111111111111111","cvv":"123"}"#
        let redacted = PayWayRedaction.redactCardData(in: body)
        #expect(redacted.contains("4111111111111111"))
        #expect(redacted.contains("123"))
        #expect(!redacted.contains(PayWayRedaction.panPlaceholder))
        #expect(!redacted.contains(PayWayRedaction.cvvPlaceholder))
    }

    @Test func screenReaderDefaultIsOnDevice() {
        #expect(!ScreenReaderPolicy.default.allowsCloudTier)
        #expect(!ScreenReaderPolicy.default.permittedTiers.contains(.cloudVision))
    }
}
