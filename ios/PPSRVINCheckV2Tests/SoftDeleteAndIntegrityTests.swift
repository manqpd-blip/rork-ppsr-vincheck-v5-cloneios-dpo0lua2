import Testing
import Foundation
@testable import PPSRVINCheckV2

/// Locks soft-delete and money-status integrity rules from the rewrite.
@MainActor
struct SoftDeleteAndIntegrityTests {

    @Test func removeDuplicateCardsSoftDeletesIntoRemoved() {
        let vm = AutomationViewModel()
        let previousCards = PersistenceService.shared.loadCards()
        let previousRemoved = PersistenceService.shared.loadRemovedCards()
        defer {
            PersistenceService.shared.saveCardsNow(previousCards, allowingEmptyLibrary: true)
            PersistenceService.shared.saveRemovedCards(previousRemoved)
        }

        let keeper = TestCard(number: "4111111111111111", expiryMonth: "12", expiryYear: "29", cvv: "123")
        keeper.recordResult(success: true, vin: "TESTVIN000000001", duration: 1)
        let duplicate = TestCard(number: "4111111111111111", expiryMonth: "12", expiryYear: "29", cvv: "123")
        vm.cards = [keeper, duplicate]
        let removedBefore = vm.removedCards.count

        let count = vm.removeDuplicateCards(silent: true)
        #expect(count == 1)
        #expect(vm.cards.count == 1)
        #expect(vm.cards.first?.id == keeper.id)
        #expect(vm.removedCards.count == removedBefore + 1)
        #expect(vm.removedCards.contains { $0.card.id == duplicate.id })
    }

    @Test func settleVerificationDocsMatchAnsweredRule() {
        #expect(VerifyPolicy.failClearsMembership)
        let card = TestCard(number: "4111111111111111", expiryMonth: "12", expiryYear: "29", cvv: "123")
        card.status = .dead
        card.markNeedsPayWayVerify()
        card.settleVerification(passed: false)
        #expect(!card.needsPayWayVerify)
        #expect(card.status == .dead)
    }

    @Test func boatFactsDeclineWhileVerifyDoesNotWriteDead() {
        let card = TestCard(number: "4111111111111111", expiryMonth: "12", expiryYear: "29", cvv: "123")
        card.status = .working
        card.markNeedsPayWayVerify()
        #expect(!StatusPolicy.boatFactsDeclineShouldWriteDead(needsPayWayVerify: true))

        let record = BoatFactsRecord(
            cardID: card.id,
            number: card.displayNumber,
            brand: card.brand.rawValue,
            hin: "AU-TEST123456789",
            amount: 15,
            reference: "bf-1",
            outcome: .declined,
            detail: "declined",
            milliseconds: 1000,
            isProvingRun: false
        )
        card.applyBoatFacts(record)
        #expect(card.status == .working, "status unchanged — still waiting on Verify")
        #expect(card.needsPayWayVerify)
    }

    @Test func paymentBadgeClearKeepsHistoryOnCard() {
        let card = TestCard(number: "4111111111111111", expiryMonth: "12", expiryYear: "29", cvv: "123")
        let badge = CardPaymentBadge(
            outcome: .paid,
            amount: "20.00",
            reference: "ABC1234"
        )
        card.paymentBadge = badge
        #expect(card.paymentHistory.count == 1)
        card.paymentBadge = nil
        #expect(card.paymentHistory.count == 1, "clearing the badge must not wipe history")
    }
}
