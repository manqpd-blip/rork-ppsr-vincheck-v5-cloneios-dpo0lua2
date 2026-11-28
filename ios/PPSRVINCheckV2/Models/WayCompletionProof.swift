import Foundation

/// Whether a payment has ever actually been completed on this device.
///
/// The one question every other check in Troubleshoot $Pay deliberately avoids.
/// The sequence stops before the money boundary — correctly, since a diagnostic
/// must not spend money — but stopping there and reporting "all checks passed"
/// claimed something no check had tested. Everything up to the review step can
/// answer perfectly while the confirmation call is refused, which is exactly
/// what an enforced-but-"optional" robot check looks like from inside the app.
///
/// Proof is a *definite answer from the bank*, either way. A decline proves the
/// path end to end just as well as a receipt: the request reached the bank, the
/// bank made a decision, and the app read it. Only "unclear" and "nothing sent"
/// prove nothing.
nonisolated struct WayCompletionProof: Sendable, Equatable {
    /// When the bank last gave a definite answer, or nil if it never has.
    let provenAt: Date?
    /// Which answer that was.
    let outcome: WayPaymentOutcome?
    /// The reference of the payment that proved it.
    let reference: String?
    /// The amount that payment asked for, as written on the form.
    let amount: String?
    /// Which way that payment was carried.
    let route: WayPaymentRoute?
    /// True when the proving payment was made by the "Prove it for real"
    /// button rather than by an ordinary run.
    let wasDeliberate: Bool
    /// How many payments ever got a definite answer.
    let definiteCount: Int
    /// How many went unclear — the confirmation was called and nothing came
    /// back. Counted because a pile of these beside no definite answer at all
    /// is the signature of a blocked confirmation call.
    let unclearCount: Int
    /// How many payments have ever been attempted.
    let attemptCount: Int

    /// True when a payment has demonstrably completed.
    var isProven: Bool { provenAt != nil }

    /// The plain line that leads the report and the screen.
    var line: String {
        guard let provenAt, let outcome else {
            if attemptCount == 0 {
                return "No payment has ever been completed on this device, so nothing here proves one can be."
            }
            if unclearCount > 0 {
                return "\(attemptCount) payment\(attemptCount == 1 ? " has" : "s have") been attempted and the bank has never given a definite answer — \(unclearCount) went unclear. Nothing proves a payment can complete."
            }
            return "\(attemptCount) payment\(attemptCount == 1 ? " has" : "s have") been attempted and none reached a definite answer, so nothing proves a payment can complete."
        }
        let when = provenAt.formatted(DateFormatting.exportDateTime)
        let what = outcome == .paid ? "was paid" : "was declined by the bank"
        let how = wasDeliberate ? " (a deliberate proving payment)" : ""
        return "Proven \(when): a payment \(what)\(how), which means the whole path completed."
    }

    /// How stale the proof is, in whole days, when there is any.
    var daysSinceProof: Int? {
        guard let provenAt else { return nil }
        return Calendar.current.dateComponents([.day], from: provenAt, to: Date()).day
    }

    /// Reads the proof out of the payment history, newest first.
    ///
    /// Deliberately reads the records rather than a stored flag: the records
    /// are the only thing that actually witnessed a bank answer, and a cached
    /// "yes it works" could outlive the truth by any amount of time.
    static func read(from records: [WayPaymentRecord]) -> WayCompletionProof {
        let definite = records.filter { $0.outcome == .paid || $0.outcome == .declined }
        let newest = definite.max { $0.finishedAt < $1.finishedAt }
        return WayCompletionProof(
            provenAt: newest?.finishedAt,
            outcome: newest?.outcome,
            reference: newest?.reference,
            amount: newest?.amount,
            route: newest?.route,
            wasDeliberate: newest?.isProvingPayment ?? false,
            definiteCount: definite.count,
            unclearCount: records.filter { $0.outcome == .undetermined }.count,
            attemptCount: records.count
        )
    }

    /// The proof as it stands right now, from the store on disk.
    @MainActor
    static func current() -> WayCompletionProof {
        read(from: WayPaymentRecordStore.shared.load())
    }

    /// The export lines for the report's own section.
    var reportLines: [String] {
        var lines = ["  \(line)"]
        if let reference {
            lines.append("  proving payment reference: \(reference)")
        }
        if let amount {
            lines.append("  amount: $\(amount)")
        }
        if let route {
            lines.append("  route: \(route.label)")
        }
        lines.append("  payments with a definite answer: \(definiteCount) of \(attemptCount)")
        if unclearCount > 0 {
            lines.append("  payments that went unclear: \(unclearCount)")
        }
        if let days = daysSinceProof, days > 30 {
            lines.append("  the proof is \(days) days old, so it says what worked then rather than what works now")
        }
        return lines
    }
}
