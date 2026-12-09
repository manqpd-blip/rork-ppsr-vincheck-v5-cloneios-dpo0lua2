import Testing
import Foundation
@testable import PPSRVINCheckV2

/// The Needs PayWay Verify flow, end to end at the model level.
///
/// A PPSR fail the tokenise test contradicts is never written off: it joins
/// the Verify list, a paid payment returns it to Working, and that payment
/// permanently remembers the card's range as "ppsr ban?".
@MainActor
struct VerifyFlowTests {
    private func failedCard(_ number: String = "4200000000000000") -> TestCard {
        let card = TestCard(
            number: number,
            expiryMonth: "12",
            expiryYear: "29",
            cvv: "123"
        )
        card.recordResult(success: false, vin: "VIN", duration: 1, error: "Financial institution found")
        return card
    }

    @Test func aContradictedFailJoinsVerifyWithoutLosingItsResult() {
        let card = failedCard()
        #expect(card.status == .dead)

        card.markNeedsPayWayVerify()

        #expect(card.needsPayWayVerify)
        #expect(card.status == .dead, "only a PPSR check decides a card — the flag moves the card, not the verdict")
        #expect(!card.needsRetest)
        #expect(card.retestMark == nil)
    }

    @Test func aPaidVerifyPaymentReturnsTheCardToWorking() {
        let card = failedCard()
        card.markNeedsPayWayVerify()

        card.settleVerification(passed: true)

        #expect(card.status == .working)
        #expect(!card.needsPayWayVerify)
        #expect(card.failSettlement == nil)
    }

    @Test func aDeclinedVerifyPaymentLeavesTheCardAsTheReportLeftIt() {
        let card = failedCard()
        card.markNeedsPayWayVerify()

        card.settleVerification(passed: false)

        #expect(card.status == .dead)
        #expect(!card.needsPayWayVerify, "answered, one way or the other")
        #expect(card.failureCount == 1, "the fail is untouched")
    }

    @Test func doubleCheckReviveDoesNotPromoteWorkingViaTokenise() {
        let card = failedCard("4111111111111111")
        #expect(card.status == .dead)
        let record = TokenisationRecord.make(
            cardID: card.id,
            number: card.number,
            brand: card.brand.rawValue,
            formattedExpiry: card.formattedExpiry,
            externalID: "test-revive",
            outcome: .tokenised,
            accountCode: "ACCT1",
            cvv: card.cvv
        )

        card.applyTokenisation(record, promotesWorking: false)

        #expect(card.status == .dead, "double-check revive must wait for Verify, not leap to Working")
        #expect(card.tokenisation?.outcome == .tokenised)
    }

    @Test func standaloneTokeniseStillPromotesWorking() {
        let card = failedCard("4000000000000002")
        let record = TokenisationRecord.make(
            cardID: card.id,
            number: card.number,
            brand: card.brand.rawValue,
            formattedExpiry: card.formattedExpiry,
            externalID: "test-promote",
            outcome: .tokenised,
            accountCode: "ACCT2",
            cvv: card.cvv
        )

        card.applyTokenisation(record)

        #expect(card.status == .working)
    }

    @Test func settlingACardThatWasNeverWaitingDoesNothing() {
        let card = TestCard(number: "4111111111111111", expiryMonth: "12", expiryYear: "29", cvv: "123")

        card.settleVerification(passed: true)

        #expect(card.status == .untested, "a card with no verify question is nobody's verdict to write")
    }

    @Test func aVerifyMembershipSurvivesASave() {
        let card = failedCard("4333440000000009")
        card.markNeedsPayWayVerify()
        #expect(card.needsPayWayVerify)

        // Round-trip through the same PersistenceService encode/decode path
        // that `saveCards` / `loadCards` use, restoring whatever was already
        // on disk afterwards so the test does not strand the suite's library.
        let previous = PersistenceService.shared.loadCards()
        defer {
            PersistenceService.shared.saveCardsNow(previous, allowingEmptyLibrary: true)
        }

        PersistenceService.shared.saveCardsNow([card], allowingEmptyLibrary: true)
        let loaded = PersistenceService.shared.loadCards()
        let restored = loaded.first { $0.id == card.id } ?? loaded.first { $0.number == card.number }

        #expect(restored != nil)
        #expect(restored?.needsPayWayVerify == true, "needsPayWayVerify must survive the card save path")
        #expect(restored?.status == .dead)
    }

    @Test func aVerifyCardIsNotFilteredOutAsDead() {
        let card = failedCard()
        #expect(CardFilterFacets(card: card).isDead == true)

        card.markNeedsPayWayVerify()
        #expect(CardFilterFacets(card: card).isDead == false, "waiting in Verify, not dead")
    }

    // MARK: - The range memory

    @Test func theStoreRemembersARangeForGood() {
        PPSRBanStore.removeAll()
        defer { PPSRBanStore.removeAll() }

        let card = failedCard("4111110000000001")
        PPSRBanStore.mark(bin: card.binPrefix)

        #expect(PPSRBanStore.isSettled(bin: "411111"))
        #expect(!PPSRBanStore.isSettled(bin: "422222"))
        #expect(PPSRBanStore.hasSettledBINs(in: [card]))
        #expect(PPSRBanStore.settledBINs(in: [card]) == ["411111"])
    }

    @Test func markingTheSameRangeTwiceStoresItOnce() {
        PPSRBanStore.removeAll()
        defer { PPSRBanStore.removeAll() }

        PPSRBanStore.mark(bin: "411111")
        PPSRBanStore.mark(bin: "411111")

        #expect(PPSRBanStore.settledBINs(in: [failedCard("4111110000000001")]) == ["411111"])
    }

    @Test func anEmptyBINIsNeverRemembered() {
        PPSRBanStore.removeAll()
        defer { PPSRBanStore.removeAll() }

        PPSRBanStore.mark(bin: "")

        #expect(!PPSRBanStore.isSettled(bin: ""))
        #expect(!PPSRBanStore.hasSettledBINs(in: [failedCard()]))
    }

    // MARK: - Register conflict & BIN compatibility

    @Test func ppsrPassAndBoatFactsDeclineProducesRegisterConflict() {
        let card = TestCard(number: "4555550000000001", expiryMonth: "12", expiryYear: "29", cvv: "123")
        card.recordResult(success: true, vin: "VIN1", duration: 1.0)
        #expect(card.registerConflict == nil)

        card.applyBoatFacts(
            BoatFactsRecord(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                hin: "AU-ABC12345A626",
                reference: "BF1",
                outcome: .declined,
                detail: "Card declined",
                milliseconds: 900
            )
        )

        #expect(card.registerConflict == .ppsrPassedBoatFactsDeclined)
        #expect(card.registerConflict?.passedRegister == .ppsr)
        #expect(card.registerConflict?.failedRegister == .boatFacts)
    }

    @Test func boatFactsPaidAndPPSRFailProducesRegisterConflict() {
        let card = failedCard("4666660000000002")
        #expect(card.registerConflict == nil)

        card.applyBoatFacts(
            BoatFactsRecord(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                hin: "AU-ABC12345A626",
                reference: "BF2",
                outcome: .paid,
                detail: nil,
                milliseconds: 900
            )
        )

        #expect(card.registerConflict == .boatFactsPaidPPSRFailed)
        #expect(card.registerConflict?.passedRegister == .boatFacts)
        #expect(card.registerConflict?.failedRegister == .ppsr)
    }

    @Test func unclearBoatFactsAttemptDoesNotTriggerFalseConflict() {
        let card = TestCard(number: "4777770000000003", expiryMonth: "12", expiryYear: "29", cvv: "123")
        card.recordResult(success: true, vin: "VIN1", duration: 1.0)
        card.applyBoatFacts(
            BoatFactsRecord(
                cardID: card.id,
                number: card.number,
                brand: card.brand.rawValue,
                hin: "AU-ABC12345A626",
                reference: "BF3",
                outcome: .undetermined,
                detail: "Timeout",
                milliseconds: 900
            )
        )

        #expect(card.registerConflict == nil)
    }

    @Test func binCompatibilityStoreTracksPPSRBoatFactsAndBoth() {
        let store = BINCompatibilityStore.shared
        store.removeAll()
        defer { store.removeAll() }

        store.setIncompatibility(for: "411122", tests: [.boatFacts])
        #expect(store.isIncompatible(bin: "411122", with: .boatFacts))
        #expect(!store.isIncompatible(bin: "411122", with: .ppsr))
        #expect(store.badgeLabel(for: "411122") == "BIN · No BoatFacts")

        store.setIncompatibility(for: "411122", tests: [.ppsr, .boatFacts])
        #expect(store.isIncompatible(bin: "411122", with: .ppsr))
        #expect(store.isIncompatible(bin: "411122", with: .boatFacts))
        #expect(store.badgeLabel(for: "411122") == "BIN · No PPSR / BoatFacts")

        let bannedCard = TestCard(number: "4111220000000001", expiryMonth: "12", expiryYear: "29", cvv: "123")
        let cleanCard = TestCard(number: "4999990000000001", expiryMonth: "12", expiryYear: "29", cvv: "123")
        let prompt = PPSRBanPrompt(cards: [bannedCard, cleanCard], description: "BoatFacts", target: .boatFacts)
        #expect(prompt.matchingCards.map(\.id) == [bannedCard.id])
        #expect(prompt.compatibleCards.map(\.id) == [cleanCard.id])

        store.clearIncompatibility(for: "411122")
        #expect(!store.hasAnyIncompatibility(bin: "411122"))
    }

    // MARK: - Audited register provenance, mode mutual exclusion, and persistence

    @Test func verifyFailedRegisterDistinguishesPPSRBoatFactsAndPayWay() {
        // 1. PayWay-only decline -> nil (so settling Verify does not falsely ban PPSR or BoatFacts)
        let payWayCard = TestCard(number: "4333330000000001", expiryMonth: "12", expiryYear: "29", cvv: "123")
        payWayCard.applyPayWay(
            PayWayRecord(
                cardID: payWayCard.id,
                number: payWayCard.number,
                brand: payWayCard.brand.rawValue,
                amount: 5,
                reference: "PW1",
                outcome: .declined,
                detail: "Declined",
                milliseconds: 500
            )
        )
        payWayCard.markNeedsPayWayVerify()
        #expect(payWayCard.verifyFailedRegister == nil)

        // 2. BoatFacts decline -> .boatFacts
        let boatCard = TestCard(number: "4333330000000002", expiryMonth: "12", expiryYear: "29", cvv: "123")
        boatCard.applyBoatFacts(
            BoatFactsRecord(
                cardID: boatCard.id,
                number: boatCard.number,
                brand: boatCard.brand.rawValue,
                hin: "AU-ABC12345A626",
                reference: "BF-DECLINE",
                outcome: .declined,
                detail: "Card declined",
                milliseconds: 700
            )
        )
        boatCard.markNeedsPayWayVerify()
        #expect(boatCard.verifyFailedRegister == .boatFacts)

        // 3. PPSR fail -> .ppsr
        let ppsrCard = failedCard("4333330000000003")
        ppsrCard.markNeedsPayWayVerify()
        #expect(ppsrCard.verifyFailedRegister == .ppsr)
    }

    @Test func captureProvenanceConfirmsBoatFactsAndPPSROrigins() {
        let boatProvenance = CaptureProvenance(
            kind: .vehicleCheck,
            capturedAt: Date(),
            targetURLString: "https://www.boatfacts.com.au/checkout",
            committedURLString: "https://www.boatfacts.com.au/report/complete",
            pageTitle: "BoatFacts Report",
            httpStatus: 200,
            isLoading: false,
            contentPixelBounds: CaptureProvenance.PixelRect(x: 0, y: 0, width: 390, height: 844),
            contentSignature: 12345
        )
        #expect(boatProvenance.isOriginConfirmed)
        #expect(boatProvenance.unconfirmedReason == nil)

        let unconfirmedProvenance = CaptureProvenance(
            kind: .vehicleCheck,
            capturedAt: Date(),
            targetURLString: "https://www.boatfacts.com.au/checkout",
            committedURLString: "https://auth.somebank.example.com/3ds",
            pageTitle: "Challenge",
            httpStatus: 200,
            isLoading: false,
            contentPixelBounds: CaptureProvenance.PixelRect(x: 0, y: 0, width: 390, height: 844),
            contentSignature: 12345
        )
        #expect(!unconfirmedProvenance.isOriginConfirmed)
    }

    @Test func runModeMutualExclusionAndBarCases() {
        let vm = AutomationViewModel()
        let prevDoubleCheck = vm.doubleCheckFailedWithTokenise
        let prevTokenise = vm.tokeniseModeEnabled
        let prevBoatFacts = vm.boatFactsCheckEnabled
        defer {
            vm.doubleCheckFailedWithTokenise = prevDoubleCheck
            vm.tokeniseModeEnabled = prevTokenise
            vm.boatFactsCheckEnabled = prevBoatFacts
        }

        vm.doubleCheckFailedWithTokenise = false
        vm.cardRunMode = .tokenise
        #expect(vm.tokeniseModeEnabled)
        #expect(!vm.boatFactsCheckEnabled)
        #expect(CardRunMode.barCases(for: vm).contains(.tokenise))

        // Switching to BoatFacts clears Tokenise
        vm.cardRunMode = .boatFacts
        #expect(vm.boatFactsCheckEnabled)
        #expect(!vm.tokeniseModeEnabled)
        #expect(vm.cardRunMode == .boatFacts)

        // Enabling tokenise confirmation disables standalone tokenise mode and hides it from picker
        vm.cardRunMode = .tokenise
        vm.doubleCheckFailedWithTokenise = true
        #expect(!vm.tokeniseModeEnabled)
        #expect(!CardRunMode.barCases(for: vm).contains(.tokenise))
    }

    @Test func pendingDeathCertificatesPersistAndAllIncompatibleBINsSortCleanly() {
        let previousCerts = PersistenceService.shared.loadPendingDeathCertificates()
        defer { PersistenceService.shared.savePendingDeathCertificates(previousCerts) }

        let idA = UUID()
        let idB = UUID()
        PersistenceService.shared.savePendingDeathCertificates([idA, idB])
        let loaded = PersistenceService.shared.loadPendingDeathCertificates()
        #expect(loaded == [idA, idB])
        PersistenceService.shared.savePendingDeathCertificates([])
        #expect(PersistenceService.shared.loadPendingDeathCertificates().isEmpty)

        let store = BINCompatibilityStore.shared
        let savedDict = UserDefaults.standard.dictionary(forKey: "bin_incompatibility_store_v1")
        store.removeAll()
        defer {
            store.removeAll()
            if let savedDict = savedDict as? [String: [String]] {
                for (bin, rawTests) in savedDict {
                    let tests = Set(rawTests.compactMap(RegisterTest.init(rawValue:)))
                    store.setIncompatibility(for: bin, tests: tests)
                }
            }
        }
        store.markIncompatible(bin: "499999", with: .boatFacts)
        store.markIncompatible(bin: "411111", with: .ppsr)
        #expect(store.allIncompatibleBINs == ["411111", "499999"])
    }

    @Test func boatFactsProvingRunIsolationAndSessionWording() {
        let pan = "4" + String(repeating: "2", count: 15)
        let card = TestCard(number: pan, expiryMonth: "12", expiryYear: "29", cvv: "123")
        #expect(card.status == .untested)

        let provingRecord = BoatFactsRecord(
            cardID: card.id,
            number: card.number,
            brand: card.brand.rawValue,
            hin: "AU-ABC12345A626",
            reference: "BF-PROVE-1",
            outcome: .paid,
            detail: "Receipt confirmed",
            milliseconds: 1200,
            isProvingRun: true
        )
        card.applyBoatFacts(provingRecord)
        // Proving runs record history badges for observability without mutating card status,
        // tallies, register conflicts, or the permanent CardLedger.
        #expect(card.status == .untested)
        #expect(!card.needsPayWayVerify)
        #expect(card.boatFactsHistory.count == 1)
        #expect(card.boatFactsConclusiveCount == 0)
        #expect(card.lastBoatFactsSuccess == nil)
        #expect(card.lastConclusiveAt == nil)
        #expect(!CardLedger.shared.hasFailed(pan))
        CardLedger.shared.forget(number: pan)

        // Completion proof reads clean paid/declined records and distinguishes unclear attempts.
        let emptyProof = BoatFactsCompletionProof.read(from: [])
        #expect(!emptyProof.isProven)
        let proof = BoatFactsCompletionProof.read(from: [provingRecord])
        #expect(proof.isProven)
        #expect(proof.wasDeliberate)
        #expect(proof.reference == "BF-PROVE-1")
        #expect(proof.outcome == .paid)

        // BoatFactsWording and PPSRWebSession wording configuration
        let session = PPSRWebSession()
        session.outcomePhrasesJSArray = BoatFactsWording.outcomePhrasesJSArray
        session.verdictWord = nil
        #expect(session.verdictWord == nil)
        #expect(session.outcomePhrasesJSArray.contains("payment successful"))
        #expect(BoatFactsWording.read(statements: ["Card was declined by issuer"]).verdict == .fail)
        #expect(BoatFactsWording.read(statements: ["Payment successful — your report is ready"]).verdict == .pass)
    }

    @Test func boatFactsLedgerSettlementAndLastConclusiveParity() {
        let prefix = "498765432109876"
        let check = Luhn.expectedCheckDigit(forPrefix: prefix) ?? 0
        let pan = prefix + String(check)
        defer { CardLedger.shared.forget(number: pan) }

        let card = TestCard(number: pan, expiryMonth: "12", expiryYear: "29", cvv: "123")
        card.markForRetestAfterDoubleCheck(
            RetestMark(accountCode: "ACCT99", contradicts: "Tokenise accepted")
        )

        let declinedAt = Date(timeIntervalSince1970: 1_800_000_100)
        let declineRecord = BoatFactsRecord(
            cardID: card.id,
            number: pan,
            brand: card.brand.rawValue,
            hin: "AU-ABC12345A626",
            reference: "BF-DEC-1",
            outcome: .declined,
            detail: "Declined by issuer",
            startedAt: declinedAt,
            milliseconds: 1100
        )
        card.applyBoatFacts(declineRecord)

        #expect(card.status == .dead)
        #expect(card.failSettlement != nil)
        #expect(card.lastConclusiveAt == declinedAt)
        #expect(card.lastConclusiveVerdict == false)
        // FailSettlement from the retest loop is set, but permanent ledger
        // exclusion still waits for DeathCertaintyPolicy (3/4 systems).
        #expect(!card.isCertainDead)
        #expect(!CardLedger.shared.hasFailed(pan))

        // Settling Verify via PayWay restores Working.
        card.markNeedsPayWayVerify()
        card.settleVerification(passed: true)
        #expect(card.status == .working)
        #expect(card.failSettlement == nil)
        #expect(!CardLedger.shared.hasFailed(pan))
    }
}
