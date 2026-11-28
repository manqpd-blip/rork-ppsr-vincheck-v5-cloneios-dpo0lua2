import Foundation
import Observation

/// Either of the two property-report registers a card can be checked against.
///
/// Both sell an Australian report and settle a card on a real charge, yet
/// certain card BINs are blocked by one register while working cleanly on the
/// other — or blocked by both.
nonisolated enum RegisterTest: String, CaseIterable, Codable, Sendable, Hashable {
    case ppsr = "PPSR"
    case boatFacts = "BoatFacts"

    var displayName: String { rawValue }

    /// The other register. The alternative-register verify routing always
    /// puts a contradicted card to the register that did not fail it — never
    /// back to the one whose answer the bank already contradicted.
    var alternative: RegisterTest { self == .ppsr ? .boatFacts : .ppsr }
}

/// Remembers, permanently across imports and deletions, which 6-digit BINs are
/// marked not compatible with PPSR, BoatFacts, or both tests.
///
/// Observable so marking or clearing a BIN from any conflict badge or menu
/// immediately updates every card row on screen without mutating card history.
@Observable
final class BINCompatibilityStore {
    static let shared = BINCompatibilityStore()

    private static let ppsrKey = "ppsrBanBINs"
    private static let boatFactsKey = "boatFactsBanBINs"

    private(set) var ppsrIncompatibleBINs: Set<String>
    private(set) var boatFactsIncompatibleBINs: Set<String>

    init() {
        ppsrIncompatibleBINs = Set(UserDefaults.standard.stringArray(forKey: Self.ppsrKey) ?? [])
        boatFactsIncompatibleBINs = Set(UserDefaults.standard.stringArray(forKey: Self.boatFactsKey) ?? [])
    }

    func isIncompatible(bin: String, with test: RegisterTest) -> Bool {
        guard !bin.isEmpty else { return false }
        switch test {
        case .ppsr:
            return ppsrIncompatibleBINs.contains(bin)
        case .boatFacts:
            return boatFactsIncompatibleBINs.contains(bin)
        }
    }

    func incompatibleTests(for bin: String) -> Set<RegisterTest> {
        guard !bin.isEmpty else { return [] }
        var result: Set<RegisterTest> = []
        if ppsrIncompatibleBINs.contains(bin) {
            result.insert(.ppsr)
        }
        if boatFactsIncompatibleBINs.contains(bin) {
            result.insert(.boatFacts)
        }
        return result
    }

    func hasAnyIncompatibility(bin: String) -> Bool {
        !incompatibleTests(for: bin).isEmpty
    }

    func hasIncompatibleBINs(in cards: [TestCard], for test: RegisterTest) -> Bool {
        cards.contains { isIncompatible(bin: $0.binPrefix, with: test) }
    }

    func incompatibleBINs(in cards: [TestCard], for test: RegisterTest) -> [String] {
        let bins: Set<String> = switch test {
        case .ppsr: ppsrIncompatibleBINs
        case .boatFacts: boatFactsIncompatibleBINs
        }
        return Array(Set(cards.map(\.binPrefix)).intersection(bins)).sorted()
    }

    /// Every 6-digit BIN currently marked incompatible with at least one register, sorted.
    var allIncompatibleBINs: [String] {
        Array(ppsrIncompatibleBINs.union(boatFactsIncompatibleBINs)).sorted()
    }

    /// Adds incompatibility with a single register without clearing the other.
    func markIncompatible(bin: String, with test: RegisterTest) {
        guard !bin.isEmpty else { return }
        switch test {
        case .ppsr:
            guard ppsrIncompatibleBINs.insert(bin).inserted else { return }
            persistPPSR()
        case .boatFacts:
            guard boatFactsIncompatibleBINs.insert(bin).inserted else { return }
            persistBoatFacts()
        }
    }

    /// Sets the exact set of incompatible tests for a BIN (`[.ppsr]`,
    /// `[.boatFacts]`, `[.ppsr, .boatFacts]`, or `[]` to clear).
    func setIncompatibility(for bin: String, tests: Set<RegisterTest>) {
        guard !bin.isEmpty else { return }
        if tests.contains(.ppsr) {
            ppsrIncompatibleBINs.insert(bin)
        } else {
            ppsrIncompatibleBINs.remove(bin)
        }
        if tests.contains(.boatFacts) {
            boatFactsIncompatibleBINs.insert(bin)
        } else {
            boatFactsIncompatibleBINs.remove(bin)
        }
        persistPPSR()
        persistBoatFacts()
    }

    func clearIncompatibility(for bin: String) {
        setIncompatibility(for: bin, tests: [])
    }

    /// Compact row label describing what this BIN is marked incompatible with.
    func badgeLabel(for bin: String) -> String? {
        let tests = incompatibleTests(for: bin)
        if tests.contains(.ppsr) && tests.contains(.boatFacts) {
            return "BIN · No PPSR / BoatFacts"
        } else if tests.contains(.ppsr) {
            return "BIN · No PPSR"
        } else if tests.contains(.boatFacts) {
            return "BIN · No BoatFacts"
        }
        return nil
    }

    static func summaryPhrase(for tests: Set<RegisterTest>) -> String {
        if tests.contains(.ppsr) && tests.contains(.boatFacts) {
            return "not compatible with either test (PPSR or BoatFacts)"
        } else if tests.contains(.ppsr) {
            return "not compatible with PPSR"
        } else if tests.contains(.boatFacts) {
            return "not compatible with BoatFacts"
        }
        return "compatible with both PPSR and BoatFacts"
    }

    func removeAll() {
        ppsrIncompatibleBINs.removeAll()
        boatFactsIncompatibleBINs.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.ppsrKey)
        UserDefaults.standard.removeObject(forKey: Self.boatFactsKey)
    }

    #if DEBUG && targetEnvironment(simulator)
    func seedInMemoryForScreenshot(ppsr: Set<String>, boatFacts: Set<String>) {
        ppsrIncompatibleBINs = ppsr
        boatFactsIncompatibleBINs = boatFacts
    }
    #endif

    private func persistPPSR() {
        if ppsrIncompatibleBINs.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.ppsrKey)
        } else {
            UserDefaults.standard.set(Array(ppsrIncompatibleBINs).sorted(), forKey: Self.ppsrKey)
        }
    }

    private func persistBoatFacts() {
        if boatFactsIncompatibleBINs.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.boatFactsKey)
        } else {
            UserDefaults.standard.set(Array(boatFactsIncompatibleBINs).sorted(), forKey: Self.boatFactsKey)
        }
    }
}

/// Backwards-compatible facade for PPSR BIN memory, backed by
/// `BINCompatibilityStore.shared` so existing Verify settlement paths and tests
/// observe the exact same persisted store.
enum PPSRBanStore {
    /// True when this range is marked not compatible with PPSR.
    static func isSettled(bin: String) -> Bool {
        BINCompatibilityStore.shared.isIncompatible(bin: bin, with: .ppsr)
    }

    /// True when any of these cards carries a BIN marked not compatible with PPSR.
    static func hasSettledBINs(in cards: [TestCard]) -> Bool {
        BINCompatibilityStore.shared.hasIncompatibleBINs(in: cards, for: .ppsr)
    }

    /// The PPSR-incompatible ranges among these cards, sorted.
    static func settledBINs(in cards: [TestCard]) -> [String] {
        BINCompatibilityStore.shared.incompatibleBINs(in: cards, for: .ppsr)
    }

    /// Marks a range not compatible with PPSR.
    static func mark(bin: String) {
        BINCompatibilityStore.shared.markIncompatible(bin: bin, with: .ppsr)
    }

    /// For diagnostics and tests — clears all stored BIN incompatibilities.
    static func removeAll() {
        BINCompatibilityStore.shared.removeAll()
    }
}

/// The once-per-batch ask when starting a PPSR or BoatFacts run over cards
/// whose BINs are marked not compatible with that register.
struct PPSRBanPrompt {
    let cards: [TestCard]
    let description: String
    let target: RegisterTest

    init(cards: [TestCard], description: String, target: RegisterTest = .ppsr) {
        self.cards = cards
        self.description = description
        self.target = target
    }

    /// The incompatible ranges among the batch, sorted.
    var settledBINs: [String] {
        BINCompatibilityStore.shared.incompatibleBINs(in: cards, for: target)
    }

    /// The cards in the batch whose BINs are marked incompatible with `target`.
    var matchingCards: [TestCard] {
        cards.filter { BINCompatibilityStore.shared.isIncompatible(bin: $0.binPrefix, with: target) }
    }

    /// The cards in the batch whose BINs are compatible with `target`.
    var compatibleCards: [TestCard] {
        cards.filter { !BINCompatibilityStore.shared.isIncompatible(bin: $0.binPrefix, with: target) }
    }
}
