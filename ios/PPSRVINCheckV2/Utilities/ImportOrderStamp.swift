import Foundation

/// Timestamps for a freshly imported batch, so the file's own order survives.
///
/// Cards built in one loop share an `addedAt` to the microsecond, which leaves
/// any newest-first sort free to shuffle a five-hundred-row spreadsheet into an
/// order the file never had. Spacing them apart makes every date-ordered list
/// agree with the array the batch was inserted into.
///
/// Pure and `nonisolated` so the rule can be checked directly rather than
/// inferred from what a list happens to look like after an import.
nonisolated enum ImportOrderStamp {
    /// The gap between one row's stamp and the next.
    ///
    /// A millisecond: small enough that the whole batch still reads as "just
    /// imported" on any screen that shows a date, wide enough that no two rows
    /// can collide once `Date` is rounded through storage.
    static let spacing: TimeInterval = 0.001

    /// One stamp per row, newest first.
    ///
    /// Row one of the spreadsheet gets the newest stamp, so a descending sort
    /// puts it at the top — which is where the array insert puts it too.
    ///
    /// Backwards from `moment` rather than forwards on purpose: stamping into
    /// the future would make an import look newer than the clock, and the expiry
    /// and history screens would then have to reason about cards added after now.
    static func dates(count: Int, from moment: Date = Date()) -> [Date] {
        guard count > 0 else { return [] }
        return (0..<count).map { moment.addingTimeInterval(-Double($0) * spacing) }
    }
}
