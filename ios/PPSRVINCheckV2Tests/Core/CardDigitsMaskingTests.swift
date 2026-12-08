import Foundation
import Testing
@testable import PPSRVINCheckV2

struct CardDigitsMaskingTests {
    @Test func maskedShowsFullGroupedNumber() {
        let shown = CardDigits.masked("5555555555554444")
        #expect(shown == "5555 5555 5555 4444")
        #expect(shown.contains("5555"))
    }

    @Test func maskedPipeKeepsCVV() {
        let line = CardDigits.maskedPipeLine("4111111111111111|01|29|999")
        #expect(line.split(separator: "|").last.map(String.init) == "999")
        #expect(line.hasPrefix("4111 1111 1111 1111"))
    }

    @Test func shortNumbersStillShow() {
        #expect(CardDigits.masked("12") == "12")
    }
}
