import Foundation

/// How many cards one wave of a run may cover.
///
/// A cap rather than a hard limit on the queue: a queue of 850 with a cap of 100
/// still runs all 850, but in nine waves with a checkpoint between each. The point
/// is not to do less work, it is to stop a long run being an unbroken hour with no
/// natural place to look at what came back.
nonisolated enum BatchCap: Int, CaseIterable, Identifiable, Sendable {
    case fifteen = 15
    case thirty = 30
    case fifty = 50
    case hundred = 100
    case twoHundred = 200
    case threeHundred = 300
    case fiveHundred = 500
    case thousand = 1000

    var id: Int { rawValue }

    /// What new installs start on.
    static let `default`: BatchCap = .hundred

    var label: String { "\(rawValue)" }

    /// A stored value that is no longer one of the offered sizes falls back rather
    /// than being honoured, so removing a size from the list cannot strand anyone.
    static func from(_ raw: Int) -> BatchCap {
        BatchCap(rawValue: raw) ?? .default
    }
}

/// Why a run stopped short of its checkpoint, when it did.
///
/// `nil` on a plan means the run reached the end of a wave cleanly and is
/// waiting on the next one. Anything here means it did not, and the resume card
/// says so in those words rather than pretending every stop is the same.
nonisolated enum BatchHalt: String, Sendable, Equatable {
    /// Stop was tapped: no new cards started, the paid checks finished.
    case stopped
    /// Stop was held: every check in flight was cut off mid-way.
    case cutOff
    /// The app was closed or killed with the run still going.
    case interrupted
}

/// Work left over from a run that stopped at a checkpoint, or anywhere else.
///
/// Card ids rather than cards, and persisted rather than held in memory, because
/// the whole promise of "continue later" is that it survives closing the app. Ids
/// also mean a card deleted in the meantime simply drops out of the plan instead of
/// resurrecting a card the user got rid of.
///
/// A plan written mid-wave carries the wave it was in: the first `waveRemainder`
/// ids of `remaining` belong to that wave, and resuming runs exactly those under
/// the same wave number before the later waves follow. That is what makes
/// "Stopped at 34 of 100, wave 1 of 9" resume as the rest of wave 1 rather than
/// as a wave 2 that happens to start with 66 leftover cards.
/// Which system a parked wave plan belongs to.
///
/// PPSR, Tokenise and BoatFacts all share the same wave cap / Continue
/// machinery. PayWay stays single-card on demand and is not parked here.
nonisolated enum BatchWaveKind: String, Sendable, Equatable {
    case ppsr
    case tokenise
    case boatFacts
}

nonisolated struct BatchWavePlan: Sendable, Equatable {
    /// Cards still to run, in the order the run will take them.
    var remaining: [String]
    /// How many waves have already finished.
    var wavesDone: Int
    /// How many cards the whole run started with, for "wave 3 of 9".
    var originalTotal: Int
    /// What the run was called, so resuming says the same thing starting did.
    var label: String
    /// The cap this plan was built against, so changing the setting mid-run does
    /// not silently resize a run already under way.
    var cap: Int
    /// How many of `remaining`, from the front, belong to a wave that was already
    /// under way when the run stopped. Zero at a clean checkpoint.
    var waveRemainder: Int = 0
    /// How many cards of that interrupted wave had already finished.
    var waveCompleted: Int = 0
    /// How many cards that wave had when it started.
    var waveTotal: Int = 0
    /// Why the run stopped, or `nil` at a clean checkpoint.
    var halt: BatchHalt? = nil
    /// Which runner Continue must call. Defaults to PPSR for older parked plans.
    var kind: BatchWaveKind = .ppsr

    var isEmpty: Bool { remaining.isEmpty }

    /// True when the front of the plan is the unfinished part of a wave.
    var resumesMidWave: Bool { waveRemainder > 0 && !remaining.isEmpty }

    /// Waves still to come, given the cap this plan holds.
    ///
    /// An interrupted wave counts as one whole wave however few cards it has
    /// left, and only the cards behind it are divided by the cap.
    var wavesLeft: Int {
        guard !remaining.isEmpty else { return 0 }
        let head = resumesMidWave ? min(waveRemainder, remaining.count) : 0
        let tail = remaining.count - head
        guard cap > 0 else { return 1 }
        let tailWaves = Int((Double(tail) / Double(cap)).rounded(.up))
        return (head > 0 ? 1 : 0) + tailWaves
    }

    /// Total waves the run will take end to end.
    var waveCount: Int {
        wavesDone + wavesLeft
    }

    /// The number of the wave about to run, 1-based.
    var nextWaveNumber: Int { wavesDone + 1 }

    /// The first line of the resume card: where the run stopped, in plain words.
    var headline: String {
        switch halt {
        case .stopped: return "Stopped at \(waveCompleted) of \(waveTotal)"
        case .cutOff: return "Cut off at \(waveCompleted) of \(waveTotal)"
        case .interrupted: return "Interrupted at \(waveCompleted) of \(waveTotal)"
        case nil: return wavesDone > 0 ? "Wave \(wavesDone) finished" : "Ready to run"
        }
    }

    /// The symbol that goes with `headline`.
    var symbolName: String {
        switch halt {
        case .stopped: "stop.circle"
        case .cutOff: "bolt.slash"
        case .interrupted: "exclamationmark.arrow.circlepath"
        case nil: "pause.rectangle"
        }
    }
}

/// Where an unfinished run is remembered between launches.
///
/// `UserDefaults` rather than the App Group: nothing outside the app needs to know
/// about a parked run, and the widget explicitly should not offer to resume one it
/// cannot actually start.
nonisolated enum BatchWaveStore {
    private static let key = "batch_wave_plan_v1"

    private enum Field {
        static let remaining = "remaining"
        static let wavesDone = "wavesDone"
        static let originalTotal = "originalTotal"
        static let label = "label"
        static let cap = "cap"
        static let waveRemainder = "waveRemainder"
        static let waveCompleted = "waveCompleted"
        static let waveTotal = "waveTotal"
        static let halt = "halt"
        static let kind = "kind"
    }

    static func save(_ plan: BatchWavePlan) {
        guard !plan.isEmpty else {
            clear()
            return
        }
        var payload: [String: Any] = [
            Field.remaining: plan.remaining,
            Field.wavesDone: plan.wavesDone,
            Field.originalTotal: plan.originalTotal,
            Field.label: plan.label,
            Field.cap: plan.cap,
            Field.waveRemainder: plan.waveRemainder,
            Field.waveCompleted: plan.waveCompleted,
            Field.waveTotal: plan.waveTotal,
            Field.kind: plan.kind.rawValue,
        ]
        if let halt = plan.halt {
            payload[Field.halt] = halt.rawValue
        }
        UserDefaults.standard.set(payload, forKey: key)
    }

    static func load() -> BatchWavePlan? {
        guard let dict = UserDefaults.standard.dictionary(forKey: key),
              let remaining = dict[Field.remaining] as? [String],
              !remaining.isEmpty else {
            return nil
        }
        return BatchWavePlan(
            remaining: remaining,
            wavesDone: dict[Field.wavesDone] as? Int ?? 0,
            originalTotal: dict[Field.originalTotal] as? Int ?? remaining.count,
            label: dict[Field.label] as? String ?? "cards",
            cap: dict[Field.cap] as? Int ?? BatchCap.default.rawValue,
            waveRemainder: dict[Field.waveRemainder] as? Int ?? 0,
            waveCompleted: dict[Field.waveCompleted] as? Int ?? 0,
            waveTotal: dict[Field.waveTotal] as? Int ?? 0,
            halt: (dict[Field.halt] as? String).flatMap(BatchHalt.init(rawValue:)),
            kind: (dict[Field.kind] as? String).flatMap(BatchWaveKind.init(rawValue:)) ?? .ppsr
        )
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
