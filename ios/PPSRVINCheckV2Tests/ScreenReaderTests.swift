//
//  The two reader switches, the second look behind one of them, and the queue
//  the Continue button draws from.
//
//  These cover the parts where being wrong costs money rather than looks bad: a
//  screenshot leaving the phone when it was told not to, a guessed digit going
//  straight to a paid search, and a button offering a card that is not there.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

// MARK: - The two switches

struct ScreenReaderPolicyTests {
    /// A fresh install behaves exactly as the app did before these switches existed.
    @Test func theDefaultLeavesTodaysBehaviourAlone() {
        #expect(!ScreenReaderPolicy.default.allowsCloudTier)
        #expect(ScreenReaderPolicy.default.confirmsRepairedNumber)
    }

    /// With the cloud off, nothing in the permitted chain can leave the phone.
    ///
    /// Asserted through `permittedTiers` because that is the same property the
    /// reader's own guard consults — a test of a rule the runtime does not use
    /// would pass forever while the feature quietly broke.
    @Test func switchingTheCloudOffRemovesTheOnlyTierThatLeavesTheDevice() {
        let off = ScreenReaderPolicy.onDeviceOnly
        #expect(!off.allowsCloudTier)
        #expect(!off.permittedTiers.contains(.cloudVision))
        #expect(
            off.permittedTiers.allSatisfy { !$0.leftTheDevice },
            "a permitted tier still leaves the phone with the cloud switched off"
        )
        #expect(off.permittedTiers == [.document, .onDeviceModel])
    }

    /// On, the cloud is last rather than merely present.
    @Test func theCloudTierIsAlwaysTheLastResort() {
        let tiers = ScreenReaderPolicy.default.permittedTiers
        #expect(!tiers.contains(.cloudVision))
        #expect(ScreenReaderPolicy(allowsCloudTier: true, confirmsRepairedNumber: true).permittedTiers.last == .cloudVision)
        #expect(tiers.count == 3)
        // Everything before it stays on the phone.
        #expect(tiers.dropLast().allSatisfy { !$0.leftTheDevice })
    }

    /// Only the cloud tier may ever raise the "left the device" warning.
    @Test func onlyTheCloudTierCountsAsHavingLeftTheDevice() {
        #expect(ScreenCheckActivityAttributes.ReadTier.cloudVision.leftTheDevice)
        for tier in [ScreenCheckActivityAttributes.ReadTier.pending, .document, .onDeviceModel] {
            #expect(!tier.leftTheDevice, "\(tier) wrongly claims to have left the phone")
        }
    }
}

// MARK: - What a corrected digit is allowed to cost

struct RepairConfirmationTests {
    /// Exactly one outcome may stop a search, and it is the uncorroborated one.
    @Test func onlyAnUnconfirmedRepairBlocksSpending() {
        #expect(RepairConfirmation.unconfirmed.blocksSpending)
        for confirmation: RepairConfirmation in [
            .notRepaired, .notChecked, .replacedByAlternative, .upheldByAlternative, .upheldByModel,
        ] {
            #expect(!confirmation.blocksSpending, "\(confirmation) wrongly blocks a search")
        }
    }

    /// A clean read says nothing; everything else explains itself.
    @Test func everyOutcomeExceptACleanReadCarriesAnExplanation() {
        #expect(RepairConfirmation.notRepaired.note == nil)
        for confirmation: RepairConfirmation in [
            .notChecked, .replacedByAlternative, .upheldByAlternative, .upheldByModel, .unconfirmed,
        ] {
            let note = confirmation.note ?? ""
            #expect(note.count > 20, "\(confirmation) has no explanation worth reading")
            // These are read aloud on a Lock Screen, and they are explanations
            // rather than card values, so they carry no digits of their own.
            let hasDigits = note.contains { $0.isNumber }
            #expect(!hasDigits, "\(confirmation) carried digits: \(note)")
        }
    }
}

// MARK: - The second look

/// The rebuilt second look, working from readings already gathered.
///
/// `4111111111111111` is a public Visa test number. `…1112` is that number with its
/// last digit knocked out, which is what a misread looks like: it fails the checksum
/// and sits one digit away from a real card. `…1129` is a second genuinely valid
/// number two digits away from the same misreading — the rival that makes an
/// automatic choice unsafe.
struct RepairedNumberSecondLookTests {
    private let asRead = "4111111111111112"
    private let clean = "4111111111111111"
    private let rival = "4111111111111129"

    /// The premise, checked rather than assumed.
    @Test func theFixturesAreWhatTheyClaimToBe() {
        #expect(!Luhn.isValid(asRead), "the misreading should fail its checksum")
        #expect(Luhn.isValid(clean))
        #expect(Luhn.isValid(rival))
        #expect(RepairedNumberSecondLook.drift(clean, asRead) == 1)
        #expect(RepairedNumberSecondLook.drift(rival, asRead) == 2)
    }

    /// A clean reading of the same line beats the reader's guess.
    @Test func aCleanReadingReplacesTheGuess() {
        let verdict = RepairedNumberSecondLook.verdict(
            preRepair: asRead,
            repaired: rival,
            texts: ["Card \(clean)", "exp 12/28"]
        )
        #expect(verdict == .replaced(number: clean))
    }

    /// A clean reading that agrees with the correction confirms it.
    @Test func anAgreeingReadingUpholdsTheCorrection() {
        let verdict = RepairedNumberSecondLook.verdict(
            preRepair: asRead,
            repaired: clean,
            texts: ["\(clean)", "12/28  123"]
        )
        #expect(verdict == .upheld)
    }

    /// Nothing corroborating means nothing is spent.
    @Test func nothingCorroboratingLeavesItUnconfirmed() {
        let verdict = RepairedNumberSecondLook.verdict(
            preRepair: asRead,
            repaired: clean,
            texts: ["Order #48122", "Total $19.95", "Thanks for your purchase"]
        )
        #expect(verdict == .unconfirmed)
    }

    /// Two clean rivals leave nothing to choose between, so neither is taken.
    @Test func twoCleanRivalsAreRefusedRatherThanGuessedBetween() {
        let verdict = RepairedNumberSecondLook.verdict(
            preRepair: asRead,
            repaired: "4111111111111120",
            texts: ["\(clean)", "\(rival)"]
        )
        #expect(verdict == .unconfirmed)
    }

    /// A different card elsewhere on the screen is not evidence about this one.
    @Test func anUnrelatedCardOnTheSameScreenIsIgnored() {
        let verdict = RepairedNumberSecondLook.verdict(
            preRepair: asRead,
            repaired: clean,
            // A valid Mastercard, but nothing like the number that was misread.
            texts: ["5555555555554444", "Saved card ending 4444"]
        )
        #expect(verdict == .unconfirmed)
    }

    /// A number written in fours is still found, which is how cards are written.
    @Test func aGroupedReadingIsFoundJustAsABareOneIs() {
        let candidates = RepairedNumberSecondLook.numberCandidates(in: "Card: 4111 1111 1111 1111  12/28")
        #expect(candidates.contains(clean))

        let verdict = RepairedNumberSecondLook.verdict(
            preRepair: asRead,
            repaired: rival,
            texts: ["Card: 4111 1111 1111 1111"]
        )
        #expect(verdict == .replaced(number: clean))
    }

    /// A number of a different length cannot be a reading of the same line.
    @Test func aReadingOfADifferentLengthIsNotARivalReading() {
        // A valid Amex, fifteen digits against the sixteen that were misread.
        let found = RepairedNumberSecondLook.cleanReadings(near: asRead, in: ["378282246310005"])
        #expect(found.isEmpty)
    }

    /// Letters standing in for digits are undone before the evidence is weighed.
    @Test func aReadingWithMisreadLettersStillCounts() {
        // The leading 4 misread as an A, which cannot legally appear in a number.
        let candidates = RepairedNumberSecondLook.numberCandidates(in: "A111111111111111")
        #expect(candidates.contains(clean))
    }

    /// Drift is only meaningful between numbers of the same length.
    @Test func driftRefusesToCompareDifferentLengths() {
        #expect(RepairedNumberSecondLook.drift("4111", "41111") == Int.max)
        #expect(RepairedNumberSecondLook.drift("4111", "4111") == 0)
    }

    /// The tolerance is tight on purpose: this is a same-line check, not a search.
    @Test func theToleranceStaysTight() {
        #expect(RepairedNumberSecondLook.maximumDrift == 2)
    }

}

// MARK: - Reporting a read nobody could confirm

struct DoubtfulStageTests {
    /// Doubtful is finished, but it is not a verdict about the card.
    @Test func doubtfulIsSettledWithoutBeingAVerdict() {
        let stage = ScreenCheckActivityAttributes.Stage.doubtful
        #expect(stage.isSettled)
        #expect(!stage.isVerdict)
        // The chain stopped at the reading, so the track must not look complete.
        #expect(stage.stepIndex == 1)
        #expect(stage.stepIndex < ScreenCheckActivityAttributes.Stage.totalSteps)
    }

    /// The queue is untouched by a doubtful read, so carrying on still makes sense.
    @Test func doubtfulStillOffersToCarryOn() {
        #expect(ScreenCheckActivityAttributes.Stage.doubtful.offersContinue)
    }

    /// It has to read as its own outcome rather than as "no card on screen".
    @Test func doubtfulSaysSomethingDifferentFromNoCard() {
        let doubtful = ScreenCheckActivityAttributes.ContentState(
            stage: .doubtful,
            tier: .document,
            cardLabel: "VISA 4111111111111111",
            detail: "",
            settledAt: nil
        )
        let nothing = ScreenCheckActivityAttributes.ContentState(
            stage: .noCard,
            tier: .document,
            cardLabel: "",
            detail: "",
            settledAt: nil
        )
        #expect(doubtful.headline != nothing.headline)
        #expect(doubtful.subheadline != nothing.subheadline)
        #expect(ScreenCheckActivityAttributes.Stage.doubtful.word == "Unsure")
    }
}

// MARK: - The queue behind the Continue button

/// What the Continue button and the Lock Screen control will actually find.
///
/// The ordering rule and the count on the button come from the same two members of
/// `TestCard`, and the whole point of that is that the button cannot promise a card
/// the chain will not run. Nothing checked this until now.
struct ContinueQueueTests {
    /// A card that is untested and in date, with a controllable history.
    private func card(
        _ number: String,
        addedDaysAgo: Int,
        requeues: Int = 0,
        passes: Int = 0
    ) -> TestCard {
        let card = TestCard(number: number, expiryMonth: "12", expiryYear: "35", cvv: "123")
        card.overrideAddedAt(Date().addingTimeInterval(TimeInterval(-86_400 * addedDaysAgo)))
        for index in 0..<requeues {
            card.recordRequeuedAttempt(
                vin: "VIN\(index)",
                duration: 12,
                reason: "No verdict reached"
            )
        }
        for index in 0..<passes {
            card.recordResult(success: true, vin: "VINP\(index)", duration: 9, error: nil)
        }
        card.status = .untested
        return card
    }

    /// A card nobody has tried goes first, oldest of those leading.
    @Test func theOldestUntriedCardGoesFirst() throws {
        let newest = card("4111111111111111", addedDaysAgo: 1)
        let oldest = card("4242424242424242", addedDaysAgo: 30)
        let middle = card("5555555555554444", addedDaysAgo: 10)

        let next = try #require(TestCard.nextInQueue(from: [newest, oldest, middle]))
        #expect(next.number == "4242424242424242")
    }

    /// A rescued card falls in behind everything untried.
    ///
    /// The same treatment a batch run gives it. Handing a card straight back to the
    /// step that just failed to get an answer out of it spends a second search on
    /// the same silence.
    @Test func aRequeuedCardWaitsBehindTheUntriedOnes() throws {
        // The requeued card is far older, so age alone would put it first.
        let requeued = card("4242424242424242", addedDaysAgo: 90, requeues: 1)
        let untried = card("4111111111111111", addedDaysAgo: 2)

        let next = try #require(TestCard.nextInQueue(from: [requeued, untried]))
        #expect(next.number == "4111111111111111", "a rescued card jumped the untried ones")
    }

    /// A card that has burned three searches without an answer is left alone.
    @Test func aCardStuckInARequeueLoopIsSkipped() {
        let stuck = card("4242424242424242", addedDaysAgo: 30, requeues: 3)
        #expect(stuck.isStuckInRequeueLoop)
        #expect(!stuck.isWaitingInQueue)
        #expect(TestCard.nextInQueue(from: [stuck]) == nil)

        // And it is skipped over rather than blocking the queue behind it.
        let healthy = card("4111111111111111", addedDaysAgo: 1)
        #expect(TestCard.nextInQueue(from: [stuck, healthy])?.number == "4111111111111111")
    }

    /// A card that got an answer, even after requeues, is not considered stuck.
    @Test func requeuesAloneDoNotCondemnACardThatEventuallyAnswered() {
        let answered = card("4242424242424242", addedDaysAgo: 5, requeues: 4, passes: 1)
        #expect(!answered.isStuckInRequeueLoop)
    }

    /// An expired card is a paid search with a known answer.
    @Test func anExpiredCardIsNeverPickedUpUnattended() {
        let expired = TestCard(number: "4242424242424242", expiryMonth: "01", expiryYear: "20", cvv: "123")
        expired.status = .untested
        #expect(expired.isExpired)
        #expect(!expired.isWaitingInQueue)
        #expect(TestCard.nextInQueue(from: [expired]) == nil)
    }

    /// The number on the button and the card pressing it finds must agree.
    ///
    /// The button's count is the number of cards `isWaitingInQueue` accepts, and the
    /// card it runs is whatever `nextInQueue` picks from that same set. A button
    /// reading "1 left" that then finds nothing is the failure this prevents.
    @Test func theCountOnTheButtonMatchesWhatPressingItFinds() {
        let cards = [
            card("4111111111111111", addedDaysAgo: 1),
            card("4242424242424242", addedDaysAgo: 30, requeues: 3),
            TestCard(number: "5555555555554444", expiryMonth: "01", expiryYear: "20", cvv: "123"),
            card("6011000990139424", addedDaysAgo: 4, requeues: 1),
        ]
        cards[2].status = .untested

        let waiting = cards.filter(\.isWaitingInQueue).count
        #expect(waiting == 2, "the stuck card and the expired one should both be excluded")
        #expect((TestCard.nextInQueue(from: cards) != nil) == (waiting > 0))

        // Empty the queue and the button must stop offering.
        let none = cards.filter { !$0.isWaitingInQueue }
        #expect(none.filter(\.isWaitingInQueue).isEmpty)
        #expect(TestCard.nextInQueue(from: none) == nil)
    }

    /// A card already being tested is not handed out a second time.
    @Test func aCardAlreadyRunningIsNotOfferedAgain() {
        let running = card("4111111111111111", addedDaysAgo: 1)
        running.status = .testing
        #expect(!running.isWaitingInQueue)
        #expect(TestCard.nextInQueue(from: [running]) == nil)
    }
}
