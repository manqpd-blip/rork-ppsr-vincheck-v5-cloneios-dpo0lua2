import Testing
import Foundation
@testable import PPSRVINCheckV2

/// The figures the front page now leads with.
///
/// Every one of these is a number someone will act on — stop importing a range,
/// keep buying from a bank, decide a run went badly. The arithmetic behind them is
/// small enough to get wrong quietly, which is exactly why it is pinned down here
/// rather than checked by looking at the screen once.
struct FrontPageStatsTests {
    private func record(
        passed: Int,
        dead: Int,
        requeued: Int = 0,
        daysAgo: Int = 0
    ) -> BatchRecord {
        BatchRecord(
            finishedAt: Date().addingTimeInterval(TimeInterval(-daysAgo * 86_400)),
            passed: passed,
            dead: dead,
            requeued: requeued,
            total: passed + dead + requeued,
            stoppedEarly: false
        )
    }

    // MARK: - Valid rate

    /// Rate is measured against checks that settled, never against the whole batch.
    ///
    /// The distinction that matters most here: twenty timeouts is a network
    /// problem, not twenty dead cards, and counting them as failures would have
    /// good cards thrown away.
    @Test func requeuedChecksDoNotCountAgainstTheRate() {
        let batch = record(passed: 5, dead: 5, requeued: 90)
        #expect(batch.conclusive == 10)
        #expect(batch.validPercent == 50, "90 requeues must not drag this to 5%")
    }

    @Test func aBatchThatSettledNothingIsZeroRatherThanACrash() {
        let batch = record(passed: 0, dead: 0, requeued: 12)
        #expect(batch.conclusive == 0)
        #expect(batch.validPercent == 0)
    }

    /// The rolling figure weights by evidence, not by run.
    ///
    /// A run of four cards and a run of four hundred are not worth the same. An
    /// average of the two percentages would say they were.
    @Test func theRollingRateWeightsBySizeNotByRun() {
        let trend = ValidRateTrend(records: [
            record(passed: 4, dead: 0),
            record(passed: 0, dead: 396),
        ])
        // Averaging the percentages would give 50%. The truth is 1%.
        #expect(trend.rollingPercent == 1)
        #expect(trend.rollingSample == 400)
    }

    @Test func theDeltaComparesTheLastTwoRuns() {
        let trend = ValidRateTrend(records: [
            record(passed: 3, dead: 7),
            record(passed: 1, dead: 9),
        ])
        #expect(trend.latest?.validPercent == 30)
        #expect(trend.previous?.validPercent == 10)
        #expect(trend.delta == 20)
    }

    @Test func oneRunHasNoDeltaAndNoTrend() {
        let trend = ValidRateTrend(records: [record(passed: 2, dead: 8)])
        #expect(trend.delta == nil)
        #expect(!trend.hasEnoughForATrend)
    }

    /// Bars read left to right, oldest first, while the list is newest first.
    @Test func theBarsRunOldestToNewest() {
        let trend = ValidRateTrend(records: [
            record(passed: 9, dead: 1, daysAgo: 0),
            record(passed: 5, dead: 5, daysAgo: 1),
            record(passed: 1, dead: 9, daysAgo: 2),
        ])
        #expect(trend.chronological.map(\.validPercent) == [10, 50, 90])
        #expect(trend.latest?.validPercent == 90)
    }

    // MARK: - Which BINs and banks are working

    private func cohort(_ value: String, alive: Int, settled: Int, total: Int? = nil) -> CardCohort {
        CardCohort(
            value: value,
            settled: settled,
            alive: alive,
            total: total ?? settled,
            brand: "Visa"
        )
    }

    /// The single most misleading number this screen could show is 100% off two
    /// cards. It is allowed to exist; it is not allowed to lead.
    @Test func aTinySampleNeverTopsTheRanking() {
        let cohorts = [
            cohort("411111", alive: 2, settled: 2),
            cohort("422222", alive: 12, settled: 20),
        ]
        let best = CardIntelligence.best(cohorts)
        #expect(best.count == 1)
        #expect(best.first?.value == "422222")
    }

    /// On equal rates, more evidence wins — the order a person would rank them in.
    @Test func equalRatesAreBrokenByHowMuchIsBehindThem() {
        let cohorts = [
            cohort("411111", alive: 4, settled: 8),
            cohort("422222", alive: 30, settled: 60),
        ]
        #expect(CardIntelligence.best(cohorts).first?.value == "422222")
    }

    /// The worst list is the one that saves money, so it has to be honest too.
    @Test func theWorstListIsRankedFromTheBottomAndAlsoNeedsEvidence() {
        let cohorts = [
            cohort("400000", alive: 0, settled: 2),
            cohort("411111", alive: 1, settled: 20),
            cohort("422222", alive: 15, settled: 20),
        ]
        let worst = CardIntelligence.worst(cohorts)
        #expect(worst.first?.value == "411111", "Two dead cards is not a dead range")
        #expect(!worst.contains { $0.value == "400000" })
    }

    /// A group nobody has checked is never presented as good or bad.
    @Test func anUncheckedGroupIsNeitherBestNorWorst() {
        let cohorts = [cohort("411111", alive: 0, settled: 0, total: 40)]
        #expect(CardIntelligence.best(cohorts).isEmpty)
        #expect(CardIntelligence.worst(cohorts).isEmpty)
        #expect(cohorts[0].evidence == "40 cards, never checked")
    }

    /// Every rate carries the count it was built on, in words.
    @Test func everyCohortSaysWhatItsRateIsBuiltOn() {
        let partly = cohort("411111", alive: 3, settled: 10, total: 25)
        #expect(partly.percent == 30)
        #expect(partly.untested == 15)
        #expect(partly.evidence == "3 of 10 alive · 15 untested")
    }

    /// Banks with no name at all must not become a blank row on the front page.
    @Test func namelessBanksAreDroppedFromTheReport() {
        let report = CardIntelligence.make(
            bins: [cohort("411111", alive: 4, settled: 8)],
            banks: [cohort("", alive: 4, settled: 8), cohort("Chase", alive: 4, settled: 8)]
        )
        #expect(report.bins.count == 1)
        #expect(report.banks.map(\.value) == ["Chase"])
    }

    /// The tally is what the view model builds while walking the cards once.
    @Test func theTallyCountsSettledAliveAndTotalSeparately() {
        var tally = CohortTally()
        tally.add(isSettled: true, isAlive: true, brand: "Visa")
        tally.add(isSettled: true, isAlive: false, brand: "Visa")
        tally.add(isSettled: false, isAlive: false, brand: "Visa")

        let built = tally.cohort(value: "411111")
        #expect(built.total == 3)
        #expect(built.settled == 2)
        #expect(built.alive == 1)
        #expect(built.untested == 1)
        #expect(built.percent == 50)
        #expect(built.brand == "Visa", "One brand across the group is worth showing")
    }

    /// A mixed-brand group must not claim a brand it does not have.
    @Test func aMixedBrandGroupClaimsNoBrand() {
        var tally = CohortTally()
        tally.add(isSettled: true, isAlive: true, brand: "Visa")
        tally.add(isSettled: true, isAlive: true, brand: "Mastercard")
        #expect(tally.cohort(value: "4").brand.isEmpty)
    }

    // MARK: - History

    /// Twelve runs, newest first, and nothing older survives a save.
    @Test func theHistoryKeepsATrendAndNotAnArchive() {
        let records = (0..<30).map { record(passed: $0, dead: 10, daysAgo: $0) }
        BatchHistoryStore.save(records)
        defer { BatchHistoryStore.clear() }

        let loaded = BatchHistoryStore.load()
        #expect(loaded.count == BatchHistoryStore.limit)
        #expect(loaded.first?.passed == 0, "Newest first is preserved across a round trip")
        #expect(loaded.last?.passed == BatchHistoryStore.limit - 1)
    }

    @Test func aRoundTripKeepsEveryFigure() {
        let original = record(passed: 7, dead: 3, requeued: 2, daysAgo: 1)
        BatchHistoryStore.save([original])
        defer { BatchHistoryStore.clear() }

        guard let loaded = BatchHistoryStore.load().first else {
            Issue.record("A saved run should come back")
            return
        }
        #expect(loaded.passed == 7)
        #expect(loaded.dead == 3)
        #expect(loaded.requeued == 2)
        #expect(loaded.total == 12)
        #expect(abs(loaded.finishedAt.timeIntervalSince(original.finishedAt)) < 0.01)
    }
}
