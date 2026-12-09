import Foundation

/// Who may write `CardStatus`, and how BoatFacts interacts with Verify.
///
/// Paid registers — PPSR and BoatFacts — own the verdict. A successful
/// Tokenise store or ordinary PayWay paid charge also promotes to Working
/// (bank acceptance). PayWay Verify settle remains the dedicated path when
/// `needsPayWayVerify` is set.
nonisolated enum StatusPolicy {
    /// While a card waits on PayWay Verify, a BoatFacts decline must not write
    /// Dead or a standing `.failed` ledger row — the bank charge that settles
    /// Verify is still the deciding answer, and UI copy says the card is not
    /// written off yet.
    static func boatFactsDeclineShouldWriteDead(needsPayWayVerify: Bool) -> Bool {
        !needsPayWayVerify
    }

    /// Ledger sources that gate future imports.
    static func isAuthoritativeRegister(_ source: CardLedgerSource) -> Bool {
        source == .ppsr || source == .boatFacts
    }
}
