import Foundation

/// PayWay Verify membership rules.
///
/// Product rule (locked by tests): answering the verify question — pass or fail —
/// clears `needsPayWayVerify`. A fail leaves `status` as the register left it;
/// a pass restores Working. The payment badge (via `applyPayment`) tells the
/// money story separately.
nonisolated enum VerifyPolicy {
    /// Both outcomes clear Verify membership once answered.
    static let failClearsMembership = true
}
