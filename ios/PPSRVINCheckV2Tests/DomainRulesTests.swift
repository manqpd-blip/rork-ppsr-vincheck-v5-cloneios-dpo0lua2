import Testing
import Foundation
@testable import PPSRVINCheckV2

/// Domain rule units that every import and queue path must agree on.
struct DomainRulesTests {

    // MARK: - CardNumberRules brand detect

    @Test func mastercardFrom51Prefix() {
        #expect(CardNumberRules.detectBrand("5100000000000000") == .mastercard)
        #expect(CardNumberRules.detectBrand("5500000000000000") == .mastercard)
    }

    @Test func mastercardFrom2221Range() {
        #expect(CardNumberRules.detectBrand("2221000000000000") == .mastercard)
        #expect(CardNumberRules.detectBrand("2720000000000000") == .mastercard)
    }

    @Test func bare2xxxIsNotMastercard() {
        // A bare "2" prefix used to mis-label unrelated BINs as Mastercard.
        #expect(CardNumberRules.detectBrand("2000000000000000") != .mastercard)
        #expect(CardNumberRules.detectBrand("2111000000000000") != .mastercard)
        #expect(CardNumberRules.detectBrand("2220000000000000") != .mastercard)
    }

    @Test func visaAndAmexPrefixes() {
        #expect(CardNumberRules.detectBrand("4111111111111111") == .visa)
        #expect(CardNumberRules.detectBrand("340000000000000") == .amex)
        #expect(CardNumberRules.detectBrand("370000000000000") == .amex)
    }

    // MARK: - CardCVVRules lengths

    @Test func amexExpectsFourDigitCVV() {
        #expect(CardCVVRules.expectedLength(for: .amex) == 4)
        #expect(CardCVVRules.isValidDigits("1234", brand: .amex))
        #expect(!CardCVVRules.isValidDigits("123", brand: .amex))
    }

    @Test func visaExpectsThreeDigitCVV() {
        #expect(CardCVVRules.expectedLength(for: .visa) == 3)
        #expect(CardCVVRules.isValidDigits("123", brand: .visa))
        #expect(!CardCVVRules.isValidDigits("1234", brand: .visa))
    }

    // MARK: - QueueRules waves

    @Test func wavesNeededRoundsUp() {
        #expect(QueueRules.wavesNeeded(queued: 0, cap: 10) == 0)
        #expect(QueueRules.wavesNeeded(queued: 10, cap: 0) == 0)
        #expect(QueueRules.wavesNeeded(queued: 10, cap: 10) == 1)
        #expect(QueueRules.wavesNeeded(queued: 11, cap: 10) == 2)
        #expect(QueueRules.wavesNeeded(queued: 25, cap: 10) == 3)
    }

    // MARK: - PaymentHistoryPolicy

    @Test func clearingBadgeKeepsPaymentHistory() {
        let paid = CardPaymentBadge(
            outcome: .paid,
            amount: "50.00",
            reference: "1234567"
        )
        let existing = [paid]
        let afterClear = PaymentHistoryPolicy.syncedHistory(badge: nil, existing: existing)
        #expect(afterClear == existing, "Clearing the badge must not wipe history")

        let second = CardPaymentBadge(
            outcome: .paid,
            amount: "100.00",
            reference: "7654321"
        )
        let withNew = PaymentHistoryPolicy.syncedHistory(badge: second, existing: existing)
        #expect(withNew.first == second)
        #expect(withNew.count == 2)
        #expect(withNew.contains(paid))
    }
}
