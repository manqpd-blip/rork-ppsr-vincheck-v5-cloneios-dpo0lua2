import Foundation

/// One isolated browser lane: a WebView kept alive across the cards of a run.
///
/// A lane belongs to one concurrency slot, handles one card at a time, keeps
/// only run-scoped site continuity (its own non-persistent data store), and is
/// destroyed — and its stored data actively erased — when the run ends, is
/// stopped, or the app is about to suspend.
/// Between cards the engine verifies a clean form before filling; a lane that
/// cannot be proven clean is marked broken and rebuilt instead of being handed
/// the next card.
@MainActor
final class BrowserLane {
    /// The concurrency slot this lane serves, 1-based.
    let index: Int

    let session: PPSRWebSession

    /// True when the lane can no longer be trusted and must be discarded.
    private(set) var isBroken: Bool = false


    init(index: Int) {
        self.index = index
        self.session = PPSRWebSession()
        self.session.label = "lane \(index)"
    }

    /// Builds the WebView if this lane has none, and adopts the current
    /// protection level — rebuilding when the level changed under a live lane,
    /// because content rules are baked into the configuration at build time.
    func ensureReady() async {
        await session.adoptProtection(TrackingProtectionSettings.shared.level)
        await session.ensureSetUp()
    }

    /// Clears any leftover field values before the next card.
    ///
    /// - Returns: False when the lane must be discarded rather than reused.
    ///
    /// The clear has to *confirm* it ran. This used to ignore the answer and
    /// always return true, so `markBroken` had no caller and the documented
    /// rebuild never happened: a lane that failed to clear was handed the next
    /// card on top of the last card's values.
    @discardableResult
    func prepareForReuse() async -> Bool {
        guard !isBroken else { return false }
        session.resetForNextCard()
        guard await session.clearFieldValues() else {
            markBroken()
            return false
        }
        return true
    }

    func markBroken() {
        isBroken = true
        session.tearDown()
    }

    func tearDown() {
        session.tearDown()
    }

    /// Ends this lane and waits for its browsing data to be confirmed erased.
    ///
    /// The awaiting counterpart to `tearDown`, for endings that can afford to
    /// wait and want to report what was cleared. A shredded lane is broken by
    /// definition — its store is gone, so it can never carry another card.
    @discardableResult
    func shred() async -> ShredReceipt {
        isBroken = true
        return await session.shredNow()
    }
}
