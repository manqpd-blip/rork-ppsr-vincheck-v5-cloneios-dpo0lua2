//
//  Pins down the BoatFacts runner's lane pool: the same concurrency the PPSR
//  engine offers, clamped the same way, with a proving run always kept to one
//  card in flight and the tally counting every concurrent worker's ending.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

@MainActor
struct BoatFactsConcurrencyTests {
    /// A card whose expiry cannot be read. The runner fails it before any
    /// page is opened, so a whole batch of these drains through the real
    /// concurrent dispatcher without touching the network.
    private func unreadableExpiryCard() -> TestCard {
        TestCard(
            number: "4200000000000000",
            expiryMonth: "13",
            expiryYear: "29",
            cvv: "123"
        )
    }

    // MARK: - The lane ceiling

    /// Both registers measure against the same ceiling, so "the same
    /// concurrency potential" is literal.
    @Test func theLaneCeilingMatchesThePPSRPool() {
        #expect(BoatFactsRunner.maxLanes == AutomationEngine.maxLanes)
    }

    /// The dial clamps exactly as the engine's does: never below one lane,
    /// never above the ceiling the pool can actually build.
    @Test func concurrencyClampsToTheLaneCeiling() {
        let runner = BoatFactsRunner()
        runner.maxConcurrency = 1
        #expect(runner.effectiveConcurrency == 1)
        runner.maxConcurrency = 4
        #expect(runner.effectiveConcurrency == 4)
        runner.maxConcurrency = 99
        #expect(
            runner.effectiveConcurrency == BoatFactsRunner.maxLanes,
            "a higher setting can never build lanes the pool does not have"
        )
        runner.maxConcurrency = 0
        #expect(runner.effectiveConcurrency == 1)
    }

    /// A proving run exists to prove one check can complete: one card in
    /// flight, whatever the concurrency dial says. Turning the run back into
    /// an ordinary one restores the dial.
    @Test func aProvingRunAlwaysKeepsOneCardInFlight() {
        let runner = BoatFactsRunner()
        runner.maxConcurrency = 8
        runner.isProvingRun = true
        #expect(runner.effectiveConcurrency == 1)
        runner.isProvingRun = false
        #expect(runner.effectiveConcurrency == 8)
    }

    // MARK: - Concurrent tally aggregation

    /// Seven cards, four lanes, every ending recorded. The dispatcher hands
    /// cards to concurrent workers; the tally must still count every one of
    /// them, and every ending must reach the store from whichever lane it
    /// finished on.
    @Test func theTallyCountsEveryConcurrentWorkersEnding() async {
        let runner = BoatFactsRunner()
        runner.maxConcurrency = 4
        var records: [BoatFactsRecord] = []
        runner.recordSink = { records.append($0) }
        runner.onLog = { _, _ in }

        let cards = (0..<7).map { _ in unreadableExpiryCard() }
        let tally = await runner.run(cards: cards, isPaused: { false }, isStopped: { false })

        #expect(tally.failed == 7)
        #expect(tally.paid == 0)
        #expect(tally.declined == 0)
        #expect(tally.undetermined == 0)
        #expect(records.count == 7, "every ending is fastened to the store, from every lane")
        #expect(runner.abortReason == nil, "an unreadable expiry is the card's own failure, not a front-door refusal")
    }

    /// Stop ends the dispatcher, not the tally: cards already handed out
    /// still land their record, cards never started are simply never charged.
    @Test func stoppingEarlyLeavesUnstartedCardsUncharged() async {
        let runner = BoatFactsRunner()
        runner.maxConcurrency = 4
        var records: [BoatFactsRecord] = []
        runner.recordSink = { records.append($0) }
        runner.onLog = { _, _ in }

        let cards = (0..<6).map { _ in unreadableExpiryCard() }
        // Fail-fast cards finish instantly, so stop wins only by being set
        // before the run starts — the honest shape of "stopped before
        // anything was sent".
        let tally = await runner.run(cards: cards, isPaused: { false }, isStopped: { true })

        #expect(tally.total == 0)
        #expect(records.isEmpty)
    }
}
