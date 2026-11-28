import Foundation

/// Turns $Pay payments into the plain-text report a person can paste anywhere.
///
/// Written in the same shape as the Troubleshoot $Pay report, deliberately:
/// conditions at the top, then findings, then the raw material underneath. A
/// person who has read one already knows how to read the other, and the two
/// are most often sent together — a run that went wrong and the diagnostic
/// that was run to explain it.
///
/// Three entry points because there are three questions: what did this run do,
/// what has this card ever been charged, and what exactly happened in this one
/// attempt.
nonisolated enum WayReportBuilder {

    /// The header every report carries, so a pasted report can never be
    /// mistaken for a PPSR result.
    private static let disclaimer = WayPaymentRecord.resultDisclaimer

    // MARK: - A finished run

    static func report(for summary: WayRunSummary) -> String {
        var lines: [String] = ["PAYWAY RUN REPORT"]
        lines.append(summary.stoppedEarly ? "The run stopped early." : "The run finished.")
        lines.append(summary.finishedAt.formatted(DateFormatting.exportDateTime))
        lines.append("")

        if summary.leadsWithAtRisk {
            lines.append("READ THIS FIRST")
            lines.append("  Nothing in this run was confirmed paid, and \(summary.atRiskLabel) cannot be accounted for.")
            lines.append("  That money may have moved. Do not resend on a guess.")
            lines.append("")
        }

        lines.append("MONEY")
        lines.append("  confirmed spent: \(summary.spentLabel)")
        // Money that may have moved is always given its own line, even at
        // zero, whenever anything went unclear. A run whose one payment went
        // unclear used to report "$0.00 spent" and stop there — true, and
        // completely misleading about $50.
        if summary.atRisk > 0 {
            lines.append("  unconfirmed: \(summary.atRiskLabel) — may or may not have gone through")
            lines.append("  most that may have left the account: \(summary.committedLabel)")
        }
        if !summary.amountEach.isEmpty {
            lines.append("  amount asked for each card: $\(summary.amountEach)")
        }
        lines.append("")

        // Counted from the records below, never from a separate tally, so a
        // total here cannot disagree with the list it summarises.
        lines.append("OUTCOMES")
        lines.append("  paid: \(summary.paid)")
        lines.append("  declined: \(summary.declined)")
        lines.append("  unclear: \(summary.undetermined)")
        lines.append("  nothing sent: \(summary.failed)")
        lines.append("  payments recorded: \(summary.total)")
        if let disagreement = summary.tallyDisagreementLine {
            lines.append("  WARNING: \(disagreement)")
        }
        lines.append("")

        if let reason = summary.abortReason {
            lines.append("WHY THE RUN STOPPED ITSELF")
            lines.append("  \(reason)")
            lines.append("  No card was judged on this.")
            lines.append("")
        }

        let causes = summary.causes
        if !causes.isEmpty {
            lines.append("WHAT WENT WRONG")
            for cause in causes {
                lines.append("  \(cause.count)× \(cause.kind.label)")
                if let suspect = cause.kind.suspect {
                    lines.append("       suspect: \(suspect.label)")
                }
                lines.append("       do this: \(cause.kind.nextAction)")
            }
            lines.append("")
        }

        // The heading only exists when there is something under it. It used to
        // be printed whenever anything was unclear, which is not the same
        // question as whether any reference was actually recorded — so a run
        // could print "QUOTE THESE TO THE BILLER" above nothing at all.
        let references = summary.unresolvedReferences.filter { !$0.isEmpty }
        if !references.isEmpty {
            lines.append("QUOTE THESE TO THE BILLER BEFORE RESENDING")
            for reference in references {
                lines.append("  \(reference)")
            }
            lines.append("")
        } else if summary.hasUnresolved {
            lines.append("UNCLEAR PAYMENTS WITH NO REFERENCE")
            lines.append("  \(summary.undetermined) payment\(summary.undetermined == 1 ? "" : "s") could not be accounted for and no reference was recorded for \(summary.undetermined == 1 ? "it" : "them").")
            lines.append("  Ask the biller about payments of \(summary.atRiskLabel) around \(summary.finishedAt.formatted(DateFormatting.exportDateTime)).")
            lines.append("")
        }

        if let conditions = summary.conditions {
            lines.append("CONDITIONS")
            lines.append(contentsOf: conditions.lines.map { "  \($0)" })
            lines.append("")
        }

        // Never an empty heading. A run that recorded nothing says so, which
        // is a finding in itself — "cards tried: 1" above an empty list was
        // the report contradicting itself in two lines.
        if summary.lines.isEmpty {
            lines.append("EVERY CARD, IN ORDER")
            lines.append(
                summary.abortReason == nil
                    ? "  Nothing was recorded. No card got as far as producing a payment record."
                    : "  Nothing was recorded — the run stopped itself before any card was tried."
            )
            lines.append("")
        } else {
            lines.append("EVERY CARD, IN ORDER")
            for line in summary.lines {
                var row = "  \(mark(for: line.outcome)) · \(line.brand) \(line.number) · $\(line.amount)"
                if !line.reference.isEmpty { row += " · ref \(line.reference)" }
                if let route = line.route { row += " · \(route.label)" }
                lines.append(row)
                if !line.detail.isEmpty {
                    lines.append("       \(line.detail)")
                }
                if line.kind != .paid {
                    lines.append("       cause: \(line.kind.label)")
                }
            }
            lines.append("")
        }
        lines.append(disclaimer)
        return lines.joined(separator: "\n")
    }

    // MARK: - One payment

    static func report(for record: WayPaymentRecord) -> String {
        var lines: [String] = ["PAYWAY PAYMENT"]
        lines.append("\(record.outcome.label) · \(record.amountLabel) · \(record.brand) \(record.number)")
        lines.append(record.finishedAt.formatted(DateFormatting.exportDateTime))
        lines.append("")

        lines.append("THE PAYMENT")
        lines.append("  card: \(record.brand) \(record.number)")
        lines.append("  amount: \(record.amountLabel)")
        lines.append("  reference: \(record.reference)")
        if let name = record.cardholderName, !name.isEmpty {
            lines.append("  name used: \(name)")
        }
        if let route = record.route {
            lines.append("  route: \(route.label) — \(route.explanation)")
        }
        if let reason = record.fallbackReason, !reason.isEmpty {
            lines.append("  direct route stood down: \(reason)")
        }
        if let duration = record.durationLabel {
            lines.append("  took: \(duration)")
        }
        lines.append("  pictures kept: \(record.evidenceNames.count)")
        lines.append("")

        if let detail = record.detail, !detail.isEmpty {
            lines.append("WHAT HAPPENED")
            lines.append("  \(detail)")
            lines.append("")
        }

        if let diagnosis = record.diagnosis {
            lines.append("DIAGNOSIS")
            lines.append("  \(diagnosis.line)")
            if let suspect = diagnosis.kind.suspect {
                lines.append("  suspect: \(suspect.label)")
            }
            lines.append("  do this: \(diagnosis.kind.nextAction)")
            lines.append("  safe to try again: \(diagnosis.kind.isSafeToRetry ? "yes — nothing left the phone" : "no")")
            if diagnosis.crossedMoneyBoundary {
                lines.append("  past the money boundary: yes — the confirmation was called")
            }
            lines.append("")
        }

        if !record.steps.isEmpty {
            lines.append("EVERY STEP, IN ORDER")
            for step in record.steps {
                lines.append("  \(step.isPass ? "PASS" : "FAIL") · \(step.title) · \(step.milliseconds)ms")
                if let detail = step.detail, !detail.isEmpty {
                    lines.append("       \(detail)")
                }
            }
            lines.append("")
        }

        if !record.trace.isEmpty {
            lines.append("TRACE")
            lines.append(contentsOf: record.trace.map(\.reportLine))
            lines.append("")
        }

        // What each picture shows and what the page said when it was taken.
        // Written here rather than shown on the payment screens: it is for
        // reading back later, when somebody wants to know what the page was
        // doing without squinting at a screenshot.
        if !record.evidenceNotes.isEmpty {
            lines.append("PICTURES")
            for (index, note) in record.evidenceNotes.enumerated() {
                lines.append("  \(index + 1). \(note.caption)")
                if let read = note.pageRead {
                    lines.append(contentsOf: read.reportLines.map { "       \($0)" })
                }
            }
            lines.append("")
        }

        if record.outcome == .undetermined {
            lines.append("WARNING")
            lines.append("  This payment may have gone through. Quote reference \(record.reference)")
            lines.append("  to the biller before paying this card again.")
            lines.append("")
        }

        lines.append(disclaimer)
        return lines.joined(separator: "\n")
    }

    // MARK: - One card's payments

    static func report(forCard card: String, brand: String, records: [WayPaymentRecord]) -> String {
        let spent = records.filter(\.didSpend).reduce(0.0) { $0 + $1.amountValue }
        var lines: [String] = ["PAYWAY PAYMENTS FOR ONE CARD"]
        lines.append("\(brand) \(card)")
        lines.append("")
        lines.append("TOTALS")
        lines.append("  payments recorded: \(records.count)")
        lines.append("  money moved: \(WayRunSummary.money(spent))")
        lines.append("")
        lines.append("EVERY PAYMENT, NEWEST FIRST")
        for record in records {
            var row = "  \(mark(for: record.outcome)) · \(record.amountLabel) · ref \(record.reference)"
            row += " · \(record.finishedAt.formatted(DateFormatting.exportDateTime))"
            lines.append(row)
            if let detail = record.detail, !detail.isEmpty {
                lines.append("       \(detail)")
            }
        }
        lines.append("")
        lines.append(disclaimer)
        return lines.joined(separator: "\n")
    }

    /// The four-letter mark, so columns line up exactly as they do in the
    /// troubleshooting report.
    private static func mark(for outcome: WayPaymentOutcome) -> String {
        switch outcome {
        case .paid: "PAID"
        case .declined: "DECL"
        case .undetermined: "????"
        case .failed: "NONE"
        }
    }
}
