import Testing
import Foundation
@testable import PPSRVINCheckV2

/// The optimal card is proven on both systems: at least one vehicle check
/// pass and at least one paid PayWay, every payment counted. Diamond needs a
/// perfect 3+ record across the two and $100+ paid in total; fire needs 5+
/// and $200+. A single conclusive fail drops both.
@MainActor
struct CardPrestigeTests {
    private func card(passes: Int, fails: Int = 0) -> TestCard {
        let card = TestCard(
            number: "4111111111111111",
            expiryMonth: "12",
            expiryYear: "29",
            cvv: "123"
        )
        for index in 0..<passes {
            card.recordResult(success: true, vin: "WVWZZZ1JZXW00000\(index)", duration: 1)
        }
        for index in 0..<fails {
            card.recordResult(success: false, vin: "FAILVIN00000000\(index)", duration: 1)
        }
        return card
    }

    private func paid(_ dollars: Int, on card: TestCard) {
        card.paymentBadge = CardPaymentBadge(
            outcome: .paid,
            amount: "\(dollars).00",
            reference: "1234567"
        )
    }

    @Test func threePerfectAndAHundredIsDiamond() {
        let card = card(passes: 3)
        paid(100, on: card)
        #expect(card.prestige == .diamond)
    }

    @Test func fivePerfectAndTwoHundredIsOnFire() {
        let card = card(passes: 5)
        paid(200, on: card)
        #expect(card.prestige == .onFire)
    }

    @Test func fivePerfectAndAHundredStaysDiamond() {
        let card = card(passes: 5)
        paid(100, on: card)
        #expect(card.prestige == .diamond)
    }

    /// Four checks plus the one payment is five perfect answers — that is
    /// fire's number, and $200 is fire's money.
    @Test func fourChecksAndAPaymentReachesFire() {
        let card = card(passes: 4)
        paid(200, on: card)
        #expect(card.prestige == .onFire)
    }

    /// Every payment counts, not just the newest: three small payments add up
    /// to the $100 a tier needs.
    @Test func multiplePaymentsEachCount() {
        let card = card(passes: 2)
        paid(40, on: card)
        paid(40, on: card)
        paid(40, on: card)
        #expect(card.payWaySuccessCount == 3)
        #expect(card.payWayConclusiveCount == 3)
        #expect(card.payWayPaidDollarsTotal == 120)
        #expect(card.combinedSuccessCount == 5)
        #expect(card.combinedConclusiveCount == 5)
        #expect(card.prestige == .diamond, "2 checks + 3 payments, $120 paid — proven on both, 5 perfect answers")
    }

    /// A card that only ever pays — however many times — is half a card, and
    /// earns no tier without a vehicle check pass of its own.
    @Test func aCardThatOnlyEverPaysEarnsNoTier() {
        let card = TestCard(number: "4111111111111111", expiryMonth: "12", expiryYear: "29", cvv: "123")
        for _ in 0..<6 {
            paid(50, on: card)
        }
        #expect(card.payWayPaidDollarsTotal == 300)
        #expect(card.combinedConclusiveCount == 6)
        #expect(card.hasPerfectCombinedRecord)
        #expect(card.prestige == .none, "no vehicle check pass, no tier")
    }

    /// The tally line reads per system, so a card proven on both is visible
    /// at a glance.
    @Test func theTallyLineReadsPerSystem() {
        let card = card(passes: 2)
        paid(40, on: card)
        #expect(card.combinedTallyText == "2/2 checks · 1/1 PayWay")

        let paymentsOnly = TestCard(number: "4111111111111111", expiryMonth: "12", expiryYear: "29", cvv: "123")
        paid(20, on: paymentsOnly)
        #expect(paymentsOnly.combinedTallyText == "1/1 PayWay")

        #expect(TestCard(number: "4111111111111111", expiryMonth: "12", expiryYear: "29", cvv: "123").combinedTallyText.isEmpty)
    }

    @Test func aFailDropsPrestigeEvenWithAPaidBadge() {
        let card = card(passes: 3, fails: 1)
        paid(200, on: card)
        #expect(card.prestige == .none)
    }

    @Test func fiftyPaidIsNotDiamond() {
        let card = card(passes: 3)
        paid(50, on: card)
        #expect(card.prestige == .none)
    }

    /// A declined payment counts in the tally as a fail, so it breaks the
    /// perfect record the same way a vehicle-check fail does.
    @Test func declinedBadgeCountsAsAFail() {
        let card = card(passes: 5)
        card.paymentBadge = CardPaymentBadge(
            outcome: .declined,
            amount: "200.00",
            reference: "1234567"
        )
        #expect(card.combinedConclusiveCount == 6)
        #expect(card.combinedSuccessCount == 5)
        #expect(card.prestige == .none)
    }

    /// Full participation: a paid payment is a pass on the scoreboard, which
    /// is why three vehicle checks and one paid payment can carry diamond
    /// even though only three were vehicle checks.
    @Test func aPaidPaymentCountsAsAPassInTheTally() {
        let card = card(passes: 2)
        paid(100, on: card)
        #expect(card.combinedSuccessCount == 3)
        #expect(card.combinedConclusiveCount == 3)
        #expect(card.prestige == .diamond)
    }

    @Test func anUnclearPaymentCountsNothing() {
        let card = card(passes: 3)
        card.paymentBadge = CardPaymentBadge(
            outcome: .undetermined,
            amount: "100.00",
            reference: "1234567"
        )
        #expect(card.combinedConclusiveCount == 3)
        #expect(card.prestige == .none, "three checks and no $100 payment is not diamond")
    }

    @Test func amountFigureDropsTheCents() {
        let badge = CardPaymentBadge(outcome: .paid, amount: "100.00", reference: "1")
        #expect(badge.amountDollars == 100)
        #expect(badge.amountFigureLabel == "100")
        #expect(badge.isPaid)
        #expect(badge.paidDollars == 100)
    }

    @Test func paymentBadgeLabelIsPayWay() {
        #expect(CardBadgeSource.payment.label == "PayWay")
    }
}
