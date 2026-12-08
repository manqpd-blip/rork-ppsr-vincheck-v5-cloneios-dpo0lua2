import Foundation
import Testing
@testable import PPSRVINCheckV2

struct CardDigitsMaskingTests {
    @Test func maskedKeepsLastFour() {
        let masked = CardDigits.masked("5555555555554444")
        #expect(masked.hasSuffix("4444"))
        #expect(!masked.contains("5555555555554444"))
    }

    @Test func maskedPipeHidesCVV() {
        let line = CardDigits.maskedPipeLine("4111111111111111|01|29|999")
        #expect(line.split(separator: "|").last.map(String.init) == "•••")
        #expect(line.contains("1111"))
    }

    @Test func shortNumbersStillMask() {
        #expect(CardDigits.masked("12") == "••••")
    }
}
