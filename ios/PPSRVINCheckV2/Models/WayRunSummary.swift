import Foundation

/// What one finished $Pay run actually did.
///
/// The sibling of `TokenisationSummary`, and deliberately shaped around a
/// different question. A tokenise run is asked "how many cards came back
/// stored"; a payment run is asked "how much money left the account", which is
/// the number nobody may be vague about. So the amount spent leads, and it is
/// computed from the payments that actually succeeded rather than from the
/// amount that was asked for multiplied by the cards tried.
nonisolated struct WayRunSummary: Sendable, Equatable {
    /// One line per card the run touched, in the order it touched them.
    nonisolated struct Line: Sendable, Equatable, Identifiable {
        let id: String
        let number: String
        let brand: String
        let outcome: WayPaymentOutcome
        let amount: String
        let reference: String
        let route: WayPaymentRoute?
        let kind: WayFailureKind
        let detail: String

        init(record: WayPaymentRecord) {
            self.id = record.id
            self.number = record.number
            self.brand = record.brand
            self.outcome = record.outcome
            self.amount = record.amount
            self.reference = record.reference
            self.route = record.route
            self.kind = record.failureKind
            self.detail = record.detail ?? ""
        }
    }

    let amountEach: String
    let finishedAt: Date
    let stoppedEarly: Bool
    /// Why the run refused to start or stopped itself, when it did.
    let abortReason: String?
    let lines: [Line]
    /// The conditions the run happened under, so a report is evidence rather
    /// than an anecdote. Same type the troubleshooter uses.
    let conditions: PayWayRunConditions?

    /// What the runner counted as it went, kept only to be checked against the
    /// records.
    ///
    /// Never displayed on its own. The figures below are counted from the
    /// records, which are the things that actually exist; this is here so a
    /// disagreement between the two can be *reported* rather than silently
    /// printed as two numbers and left for somebody to notice.
    let reportedTally: PayWayRunner.Tally?

    // MARK: - The counts, from the records
    //
    // Counted from `lines` rather than stored. The report used to take its
    // totals from the runner's tally and its card list from the records, so
    // "cards tried: 1" could sit directly above an empty list — and did. Two
    // sources for one fact is one source too many.

    var paid: Int { lines.filter { $0.outcome == .paid }.count }
    var declined: Int { lines.filter { $0.outcome == .declined }.count }
    var failed: Int { lines.filter { $0.outcome == .failed }.count }
    var undetermined: Int { lines.filter { $0.outcome == .undetermined }.count }

    var total: Int { lines.count }

    /// True when the runner's own count does not match the records.
    ///
    /// Should never happen. If it does, the report says so in as many words:
    /// an unexplained discrepancy in a record of somebody's money is a finding
    /// in its own right, not something to paper over.
    var tallyDisagrees: Bool {
        guard let reportedTally else { return false }
        return reportedTally.paid != paid
            || reportedTally.declined != declined
            || reportedTally.failed != failed
            || reportedTally.undetermined != undetermined
    }

    /// The disagreement in one line, when there is one.
    var tallyDisagreementLine: String? {
        guard let reportedTally, tallyDisagrees else { return nil }
        return "The run counted \(reportedTally.paid) paid, \(reportedTally.declined) declined, "
            + "\(reportedTally.failed) nothing-sent and \(reportedTally.undetermined) unclear, but "
            + "\(total) record\(total == 1 ? "" : "s") \(total == 1 ? "was" : "were") kept. "
            + "The records are what this report counts. Treat the difference as unexplained."
    }

    /// Money that actually moved, in dollars.
    ///
    /// Only paid rows count. An unclear payment is deliberately excluded and
    /// reported separately: it *may* have gone through, and quietly folding a
    /// maybe into a total is how a spend figure stops being trustworthy.
    var spent: Double {
        lines.filter(\.outcome.isPaid).reduce(0) { $0 + (Double($1.amount) ?? 0) }
    }

    /// Money that may have moved and cannot be confirmed.
    var atRisk: Double {
        lines.filter { $0.outcome == .undetermined }.reduce(0) { $0 + (Double($1.amount) ?? 0) }
    }

    var spentLabel: String { Self.money(spent) }
    var atRiskLabel: String { Self.money(atRisk) }

    /// Everything that left, or may have left, the account.
    var committed: Double { spent + atRisk }
    var committedLabel: String { Self.money(committed) }

    /// The headline figure and what to call it.
    ///
    /// A run whose only payment went unclear has a confirmed spend of zero and
    /// fifty dollars nobody can account for. Leading with "$0.00 actually
    /// spent" there is technically true and completely misleading, so when
    /// nothing is confirmed and something is at risk, the at-risk figure leads
    /// and says what it is.
    var leadsWithAtRisk: Bool { spent == 0 && atRisk > 0 }
    var headlineAmountLabel: String { leadsWithAtRisk ? atRiskLabel : spentLabel }
    var headlineCaption: String { leadsWithAtRisk ? "unaccounted for" : "actually spent" }

    /// True when at least one payment cannot be accounted for.
    var hasUnresolved: Bool { undetermined > 0 }

    /// The references a person has to quote to the biller.
    var unresolvedReferences: [String] {
        lines.filter { $0.outcome == .undetermined }.map(\.reference)
    }

    /// The endings grouped by cause, commonest first.
    ///
    /// The whole point of classifying each payment: five failures with one
    /// cause is a single repair, and five failures with five causes is a
    /// different morning entirely. That distinction is invisible in a list.
    var causes: [(kind: WayFailureKind, count: Int)] {
        var counts: [WayFailureKind: Int] = [:]
        for line in lines where line.kind != .paid {
            counts[line.kind, default: 0] += 1
        }
        return counts
            .sorted { lhs, rhs in
                lhs.value == rhs.value ? lhs.key.rawValue < rhs.key.rawValue : lhs.value > rhs.value
            }
            .map { (kind: $0.key, count: $0.value) }
    }

    /// The one cause worth acting on, when the run has a dominant one.
    var leadingCause: WayFailureKind? { causes.first?.kind }

    static func money(_ value: Double) -> String {
        String(format: "$%.2f", value)
    }

    /// Built from plain counts rather than from the runner's tally, so this
    /// stays a value type nothing has to be on the main actor to construct.
    init(
        amountEach: String,
        finishedAt: Date = Date(),
        stoppedEarly: Bool,
        abortReason: String?,
        records: [WayPaymentRecord],
        reportedTally: PayWayRunner.Tally? = nil,
        conditions: PayWayRunConditions? = nil
    ) {
        self.reportedTally = reportedTally
        self.amountEach = amountEach
        self.finishedAt = finishedAt
        self.stoppedEarly = stoppedEarly
        self.abortReason = abortReason
        // Oldest first: a run reads as the order it happened in, and the
        // records list is newest-first because that is what a history wants.
        self.lines = records.reversed().map(Line.init(record:))
        self.conditions = conditions
    }
}

extension WayPaymentOutcome {
    /// True when money moved.
    var isPaid: Bool { self == .paid }
}
