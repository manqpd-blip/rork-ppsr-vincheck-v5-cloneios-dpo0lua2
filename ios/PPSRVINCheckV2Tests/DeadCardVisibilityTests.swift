//
//  Two rules that kept losing cards: a failed card the search could not reach,
//  and a paid card that quietly left the Working tab.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

/// Failed cards belong to the same list and the same search box as the rest.
///
/// The Cards screen used to split dead cards off *before* the filter ran, so a
/// number that had failed was unreachable: typing it in found nothing, which
/// reads as a card that has gone missing rather than one that is hidden.
struct DeadCardVisibilityTests {
    private func facets(haystack: String, isDead: Bool) -> CardFilterFacets {
        var value = CardFilterFacets()
        value.haystack = haystack
        value.isDead = isDead
        return value
    }

    @Test func deadCardsAreLeftOutUntilTheyAreAskedFor() {
        var filter = CardFilterState()
        let live = facets(haystack: "4242424242424242 Visa", isDead: false)
        let dead = facets(haystack: "4000000000000002 Visa", isDead: true)

        #expect(filter.matches(live))
        #expect(!filter.matches(dead))

        filter.includesDead = true
        #expect(filter.matches(live))
        #expect(filter.matches(dead))
    }

    /// The whole point of the fix: a failed card must be findable by number.
    @Test func searchingReachesADeadCardOnceItIsIncluded() {
        var filter = CardFilterState()
        filter.search = "4000 0000 0000 0002"
        let dead = facets(haystack: "4000000000000002 Visa", isDead: true)

        #expect(!filter.matches(dead))
        filter.includesDead = true
        #expect(filter.matches(dead))
    }

    /// Showing failed cards widens the list, so it must not read as a filter
    /// that is hiding something, or count toward the "hidden by" explanation.
    @Test func includingDeadCardsIsNotAnActiveFilter() {
        var filter = CardFilterState()
        filter.includesDead = true

        #expect(filter.isActive == false)
        #expect(filter.activeCount == 0)
        #expect(filter.activeSummary.isEmpty)
    }

    /// Clear brings cards back. It must never take a screenful away.
    @Test func clearingFiltersLeavesDeadCardsShowing() {
        var filter = CardFilterState()
        filter.includesDead = true
        filter.search = "chase"
        filter.banks = ["Chase"]

        filter.clear()

        #expect(filter.isActive == false)
        #expect(filter.includesDead)
    }

    /// Stacking still narrows: including dead cards does not excuse one from
    /// the search or the facets.
    @Test func aDeadCardStillHasToMatchEverythingElse() {
        var filter = CardFilterState()
        filter.includesDead = true
        filter.search = "altyn"

        #expect(filter.matches(facets(haystack: "516730 Altyn", isDead: true)))
        #expect(!filter.matches(facets(haystack: "411111 Chase", isDead: true)))
    }

    @MainActor
    @Test func aCardsFacetsCarryItsFailure() {
        let card = TestCard(number: "4242424242424242", expiryMonth: "09", expiryYear: "29", cvv: "123")
        #expect(CardFilterFacets(card: card).isDead == false)

        card.status = .dead
        #expect(CardFilterFacets(card: card).isDead)
    }

    /// Applying the filter to real cards has to obey the same rule as matching
    /// one, including when nothing at all has been typed.
    @MainActor
    @Test func applyingToCardsHonoursTheDeadRuleWithNothingTyped() {
        let live = TestCard(number: "4242424242424242", expiryMonth: "09", expiryYear: "29", cvv: "123")
        live.status = .working
        let dead = TestCard(number: "4000000000000002", expiryMonth: "09", expiryYear: "29", cvv: "123")
        dead.status = .dead
        let all: [TestCard] = [live, dead]

        var filter = CardFilterState()
        #expect(filter.apply(to: all).count == 1)

        filter.includesDead = true
        #expect(filter.apply(to: all).count == 2)
    }
}

/// A payment borrows a card's spinner. It never gets to change what the card is.
///
/// Both halves of this were live bugs: tapping Pay on a working card demoted it
/// to untested before PayWay had sent anything, and a run killed mid-payment
/// was swept into the queue on the next launch. Either way the card left the
/// Working tab, taking the badge row with it.
@MainActor
struct BusyStatusRestoreTests {
    private func workingCard() -> TestCard {
        let card = TestCard(number: "4242424242424242", expiryMonth: "09", expiryYear: "29", cvv: "123")
        card.status = .working
        return card
    }

    @Test func busyWorkPutsTheCardBackExactlyAsItWasFound() {
        let card = workingCard()

        let endBusy = card.beginBusy()
        #expect(card.status == .testing)
        #expect(card.busyRestoreStatus == .working)

        endBusy()
        #expect(card.status == .working)
        #expect(card.busyRestoreStatus == nil)
    }

    /// A card already mid-PPSR is left alone: taking its `.testing` away would
    /// hide a live check, and it must not leave a way back behind either.
    @Test func aCardMidCheckIsNotBorrowed() {
        let card = workingCard()
        card.status = .testing

        let endBusy = card.beginBusy()
        #expect(card.busyRestoreStatus == nil)

        endBusy()
        #expect(card.status == .testing)
    }

    /// The kill case: the closure died with the process, so the way back has to
    /// come off the card itself.
    @Test func aPaymentKilledMidRunIsPutBackNotRequeued() {
        let card = workingCard()
        _ = card.beginBusy()

        #expect(card.restoreAfterInterruptedBusyWork())
        #expect(card.status == .working)
        #expect(card.busyRestoreStatus == nil)
    }

    /// A genuine interrupted PPSR check has no way back recorded, so it stays
    /// the queue's problem.
    @Test func anInterruptedCheckIsNotMistakenForAPayment() {
        let card = workingCard()
        card.status = .testing

        #expect(card.restoreAfterInterruptedBusyWork() == false)
        #expect(card.status == .testing)
    }

    /// A payment outcome lands as a badge and leaves the result alone —
    /// including the paid one, which is the case that was going wrong.
    @Test func aPaidPaymentBadgesTheCardWithoutMovingIt() {
        let card = workingCard()
        let endBusy = card.beginBusy()
        let record = WayPaymentRecord(
            cardID: card.id,
            number: card.displayNumber,
            brand: card.brand.rawValue,
            amount: "100.00",
            reference: "1234567",
            cardholderName: "A Person",
            outcome: .paid,
            detail: "Receipt 987654",
            route: .direct,
            fallbackReason: nil,
            steps: [],
            milliseconds: 1_200,
            evidenceNames: [],
            evidenceNotes: [],
            diagnosis: nil,
            trace: [],
            isProvingPayment: false
        )
        card.applyPayment(record)
        endBusy()

        #expect(card.status == .working)
        #expect(card.paymentBadge?.isPaid == true)
        #expect(card.paymentBadge?.amountFigureLabel == "100")
    }
}
