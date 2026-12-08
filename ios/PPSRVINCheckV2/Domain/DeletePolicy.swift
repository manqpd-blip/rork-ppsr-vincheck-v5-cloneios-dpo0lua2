import Foundation

/// Soft-delete is the only exit from the library. Hard-delete of duplicates was
/// a production bug: a verdict can be wrong, and a card that is gone cannot be
/// re-run. Every removal path must land in Removed and prune queue ordering.
nonisolated enum DeletePolicy {
    /// Reason recorded when auto/manual dedupe drops a weaker copy.
    static let duplicateRemovalReason: CardRemovalReason = .userDeleted
}
