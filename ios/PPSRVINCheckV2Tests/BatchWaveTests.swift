//
//  Waves, the parked-run store, and the pulses a run gives off.
//

import Testing
import SwiftUI
import Foundation
@testable import PPSRVINCheckV2

// MARK: - Splitting a run into waves

struct BatchWavePlanTests {
    private func plan(remaining: Int, done: Int = 0, cap: Int = 100) -> BatchWavePlan {
        BatchWavePlan(
            remaining: (0..<remaining).map { "card-\($0)" },
            wavesDone: done,
            originalTotal: remaining + done * cap,
            label: "untested cards",
            cap: cap
        )
    }

    /// The example from the plan: 850 cards at 100 a wave is nine waves, not eight
    /// and a half. The rounding direction is the whole point — rounding down would
    /// silently drop the last fifty cards.
    @Test func eightHundredAndFiftyCardsTakeNineWaves() {
        let start = plan(remaining: 850)
        #expect(start.wavesLeft == 9)
        #expect(start.waveCount == 9)
        #expect(start.nextWaveNumber == 1)
    }

    @Test func anExactMultipleDoesNotGainAnEmptyWave() {
        #expect(plan(remaining: 300).wavesLeft == 3)
        #expect(plan(remaining: 100).wavesLeft == 1)
    }

    @Test func waveNumbersCountUpAsWavesFinish() {
        var running = plan(remaining: 850)
        for expected in 1...9 {
            #expect(running.nextWaveNumber == expected)
            #expect(running.waveCount == 9, "the total moved during the run")
            running.remaining = Array(running.remaining.dropFirst(100))
            running.wavesDone += 1
        }
        #expect(running.isEmpty)
        #expect(running.wavesLeft == 0)
    }

    /// A run smaller than the cap is one wave, and must not present itself as a
    /// multi-wave run with a checkpoint nobody asked for.
    @Test func aRunUnderTheCapIsASingleWave() {
        let small = plan(remaining: 12)
        #expect(small.wavesLeft == 1)
        #expect(small.waveCount == 1)
    }

    @Test func anEmptyPlanIsFinished() {
        let done = BatchWavePlan(remaining: [], wavesDone: 4, originalTotal: 400, label: "x", cap: 100)
        #expect(done.isEmpty)
        #expect(done.wavesLeft == 0)
        #expect(done.waveCount == 4)
    }

    /// A cap of zero would divide by zero. It cannot arrive from the picker, but it
    /// can arrive from a corrupted stored value, and a crash on launch is a far
    /// worse outcome than one oversized wave.
    @Test func aZeroCapDoesNotDivideByZero() {
        let broken = BatchWavePlan(remaining: ["a", "b"], wavesDone: 0, originalTotal: 2, label: "x", cap: 0)
        #expect(broken.wavesLeft == 1)
    }

    /// A run stopped 34 cards into wave 1 of 9 resumes as the rest of wave 1, not
    /// as a wave 2 that happens to begin with 66 leftover cards. The 66 count as
    /// one whole wave however few they are, and only the 800 behind them divide.
    @Test func aStoppedWaveResumesUnderItsOwnNumber() {
        var stopped = plan(remaining: 866)
        stopped.waveRemainder = 66
        stopped.waveCompleted = 34
        stopped.waveTotal = 100
        stopped.halt = .stopped

        #expect(stopped.resumesMidWave)
        #expect(stopped.wavesLeft == 9)
        #expect(stopped.waveCount == 9)
        #expect(stopped.nextWaveNumber == 1)
        #expect(stopped.headline == "Stopped at 34 of 100")

        // One card left of the wave plus nine full waves behind it is ten, not
        // nine — the old formula rounded the lone card into the next wave.
        var lastCard = plan(remaining: 901)
        lastCard.waveRemainder = 1
        #expect(lastCard.wavesLeft == 10)
    }

    @Test func eachHaltHasItsOwnWords() {
        var run = plan(remaining: 10)
        run.waveCompleted = 3
        run.waveTotal = 13
        run.halt = .cutOff
        #expect(run.headline == "Cut off at 3 of 13")
        run.halt = .interrupted
        #expect(run.headline == "Interrupted at 3 of 13")
        run.halt = nil
        #expect(run.headline == "Ready to run")
    }
}

// MARK: - Remembering a parked run

struct BatchWaveStoreTests {
    /// The promise the whole feature rests on: "continue later" survives the app
    /// being closed. A store that only held the plan in memory would pass every
    /// other test here and fail the one thing the button says it does.
    @Test func aParkedRunSurvivesBeingWrittenAndReadBack() throws {
        BatchWaveStore.clear()
        defer { BatchWaveStore.clear() }

        let saved = BatchWavePlan(
            remaining: ["a", "b", "c"],
            wavesDone: 2,
            originalTotal: 203,
            label: "selected cards",
            cap: 100
        )
        BatchWaveStore.save(saved)

        let loaded = try #require(BatchWaveStore.load())
        #expect(loaded == saved)
        #expect(loaded.nextWaveNumber == 3)
    }

    /// The mid-wave fields are the whole point of a resume point, so they have to
    /// survive the round trip too — and a halt written by this build must read
    /// back as the same halt, not as a clean checkpoint.
    @Test func aMidWaveStopSurvivesTheRoundTrip() throws {
        BatchWaveStore.clear()
        defer { BatchWaveStore.clear() }

        let saved = BatchWavePlan(
            remaining: ["a", "b", "c", "d"],
            wavesDone: 1,
            originalTotal: 200,
            label: "untested cards",
            cap: 100,
            waveRemainder: 2,
            waveCompleted: 98,
            waveTotal: 100,
            halt: .cutOff
        )
        BatchWaveStore.save(saved)

        let loaded = try #require(BatchWaveStore.load())
        #expect(loaded == saved)
        #expect(loaded.halt == .cutOff)
        #expect(loaded.resumesMidWave)
    }

    /// Saving a finished plan clears the record rather than storing an empty one,
    /// so the dashboard cannot offer to continue a run with nothing left in it.
    @Test func savingAFinishedPlanClearsItInstead() {
        BatchWaveStore.clear()
        defer { BatchWaveStore.clear() }

        BatchWaveStore.save(
            BatchWavePlan(remaining: ["a"], wavesDone: 0, originalTotal: 1, label: "x", cap: 100)
        )
        #expect(BatchWaveStore.load() != nil)

        BatchWaveStore.save(
            BatchWavePlan(remaining: [], wavesDone: 1, originalTotal: 1, label: "x", cap: 100)
        )
        #expect(BatchWaveStore.load() == nil)
    }

    @Test func nothingParkedReadsBackAsNothing() {
        BatchWaveStore.clear()
        #expect(BatchWaveStore.load() == nil)
    }
}

// MARK: - The cap itself

struct BatchCapTests {
    @Test func theOfferedSizesAreTheOnesThatWerePromised() {
        #expect(BatchCap.allCases.map(\.rawValue) == [15, 30, 50, 100, 200, 300, 500, 1000])
        #expect(BatchCap.default == .hundred)
        #expect(BatchCap.default.rawValue == 100)
    }

    /// A stored value that is no longer offered must fall back rather than be
    /// honoured, so removing a size cannot strand somebody on it.
    @Test func anUnknownStoredSizeFallsBackToTheDefault() {
        #expect(BatchCap.from(250) == .default)
        #expect(BatchCap.from(0) == .default)
        #expect(BatchCap.from(-1) == .default)
        #expect(BatchCap.from(500) == .fiveHundred)
    }
}

// MARK: - What a run feels like

struct RunPulseTests {
    /// The three results have to feel different, or the whole point of following a
    /// run by touch is lost.
    @Test func aPassAFailAndARequeueAreThreeDifferentSensations() {
        let pass = RunPulse(kind: .pass, streak: 1, tick: 1).feedback
        let fail = RunPulse(kind: .fail, streak: 0, tick: 2).feedback
        let requeue = RunPulse(kind: .requeue, streak: 0, tick: 3).feedback

        #expect(pass != fail)
        #expect(fail != requeue)
        #expect(pass != requeue)
    }

    /// Passes build. One is a knock, three is heavier, five is the full pattern —
    /// so a good streak is recognisable without looking.
    @Test func passesBuildAsTheyLandInARow() {
        let single = RunPulse(kind: .pass, streak: 1, tick: 1).feedback
        let few = RunPulse(kind: .pass, streak: 3, tick: 2).feedback
        let many = RunPulse(kind: .pass, streak: 6, tick: 3).feedback

        #expect(single != few)
        #expect(few != many)
        #expect(many == .success)
    }

    /// A finished run and a wave checkpoint ask for different things, so they must
    /// not feel the same.
    @Test func aCheckpointIsNotTheSameAsAFinishedRun() {
        let checkpoint = RunPulse(kind: .waveCheckpoint, streak: 0, tick: 1).feedback
        let finished = RunPulse(kind: .runFinished, streak: 0, tick: 2).feedback
        #expect(checkpoint != finished)
    }

    /// Two identical results in a row both have to register. Without the tick they
    /// would compare equal and SwiftUI would treat the second as no change.
    @Test func twoIdenticalResultsInARowAreStillTwoEvents() {
        let first = RunPulse(kind: .fail, streak: 0, tick: 1)
        let second = RunPulse(kind: .fail, streak: 0, tick: 2)
        #expect(first != second)
    }

    @Test func everyOutcomeMapsToTheRightKind() {
        #expect(RunPulse.kind(for: .pass) == .pass)
        #expect(RunPulse.kind(for: .failInstitution) == .fail)
        #expect(RunPulse.kind(for: .resultUnreadable) == .requeue)
        #expect(RunPulse.kind(for: .timeout) == .requeue)
        #expect(RunPulse.kind(for: .connectionFailure) == .requeue)
        #expect(RunPulse.kind(for: .cancelled) == .requeue)
    }
}
