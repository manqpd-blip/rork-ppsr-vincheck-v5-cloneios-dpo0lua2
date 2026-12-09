import Foundation
import Testing
@testable import PPSRVINCheckV2

/// Locks the 3/4 certain-dead bar: PPSR / PayWay / BoatFacts / Tokenise.
@MainActor
struct DeathCertaintyPolicyTests {
    private func card(_ number: String = "4111111111111111") -> TestCard {
        TestCard(number: number, expiryMonth: "12", expiryYear: "29", cvv: "123")
    }

    @Test func singleRegisterFailIsNotCertainDead() {
        let c = card()
        c.recordResult(success: false, vin: "VIN", duration: 1, error: "institution")
        #expect(c.status == .dead)
        #expect(!c.isCertainDead)
        #expect(DeathCertaintyPolicy.snapshot(for: c).failVotes == 1)
        #expect(!CardLedger.shared.hasFailed(c.number), "provisional fail must not seal the ledger")
        CardLedger.shared.forget(number: c.number)
    }

    @Test func threeSystemsSealCertainDeadAndLedger() {
        let pan = "4000000000000002"
        defer { CardLedger.shared.forget(number: pan) }
        let c = card(pan)
        c.recordResult(success: false, vin: "VIN", duration: 1, error: "institution")

        let boat = BoatFactsRecord(
            cardID: c.id,
            number: pan,
            brand: c.brand.rawValue,
            hin: "AU-ABC12345A626",
            reference: "BF-1",
            outcome: .declined,
            detail: "declined",
            milliseconds: 500
        )
        c.applyBoatFacts(boat)
        #expect(!c.isCertainDead, "two votes is not enough")

        let tok = TokenisationRecord.make(
            cardID: c.id,
            number: pan,
            brand: c.brand.rawValue,
            formattedExpiry: c.formattedExpiry,
            externalID: "tok-fail",
            outcome: .declined,
            errorMessage: "declined",
            cvv: c.cvv
        )
        c.applyTokenisation(tok)
        #expect(c.isCertainDead)
        #expect(c.failSettlement != nil)
        #expect(CardLedger.shared.hasFailed(pan))
    }

    @Test func payWayDeclineCountsTowardCertainty() {
        let pan = "4222222222222220"
        defer { CardLedger.shared.forget(number: pan) }
        let c = card(pan)
        c.recordResult(success: false, vin: "VIN", duration: 1, error: "fail")
        c.applyBoatFacts(
            BoatFactsRecord(
                cardID: c.id,
                number: pan,
                brand: c.brand.rawValue,
                hin: "AU-XYZ98765Z111",
                reference: "BF-2",
                outcome: .declined,
                detail: "no",
                milliseconds: 400
            )
        )
        let pay = WayPaymentRecord(
            cardID: c.id,
            number: pan,
            brand: c.brand.rawValue,
            amount: "20.00",
            reference: "1234567",
            outcome: .declined,
            isProvingPayment: false
        )
        c.applyPayment(pay)
        #expect(DeathCertaintyPolicy.snapshot(for: c).failVotes == 3)
        #expect(c.isCertainDead)
    }
}
