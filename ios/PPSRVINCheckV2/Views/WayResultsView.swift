import SwiftUI
import UIKit

/// Every $Way payment the app has recorded, newest first.
///
/// Reached from Settings. Unclear rows carry the reference to quote to the
/// biller; nothing here ever resends a payment on its own.
struct WayResultsView: View {
    let vm: AutomationViewModel

    @State private var searchTerm: String = ""
    @State private var isConfirmingClear: Bool = false
    @State private var didCopyReport: Bool = false

    /// The records the search bar keeps, newest first as stored.
    private var filteredRecords: [WayPaymentRecord] {
        let term = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return vm.wayPaymentRecords }
        return vm.wayPaymentRecords.filter { $0.matches(searchTerm: term) }
    }

    var body: some View {
        List {
            if vm.wayPaymentRecords.isEmpty {
                ContentUnavailableView {
                    Label("No PayWay Payments Yet", systemImage: "dollarsign.circle")
                } description: {
                    Text("Choose PayWay on the mode bar, pick an amount, then run cards to pay the PayWay biller.")
                }
            } else if filteredRecords.isEmpty {
                ContentUnavailableView {
                    Label("No Matches", systemImage: "magnifyingglass")
                } description: {
                    Text("Nothing recorded matches \"\(searchTerm)\" in its number, reference or name.")
                }
            } else {
                Section {
                    ForEach(filteredRecords) { record in
                        NavigationLink {
                            WayPaymentDetailView(record: record)
                        } label: {
                            row(record)
                        }
                    }
                } footer: {
                    Text(footerText)
                }

                Section {
                    Button {
                        UIPasteboard.general.string = WayReportBuilder.report(for: listSummary)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy) { didCopyReport = true }
                    } label: {
                        Label(
                            didCopyReport ? "Report copied" : "Copy report for these \(filteredRecords.count)",
                            systemImage: didCopyReport ? "checkmark" : "doc.on.doc"
                        )
                        .foregroundStyle(didCopyReport ? Color.green : Color.teal)
                    }
                } footer: {
                    Text(WayPaymentRecord.resultDisclaimer)
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(
            text: $searchTerm,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Number, reference or name"
        )
        .navigationTitle("PayWay Results")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !vm.wayPaymentRecords.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        isConfirmingClear = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("Clear payment history")
                }
            }
        }
        .confirmationDialog(
            "Clear the payment history?",
            isPresented: $isConfirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear \(vm.wayPaymentRecords.count) Payments", role: .destructive) {
                vm.clearWayPaymentRecords()
            }
            Button("Keep", role: .cancel) {}
        } message: {
            Text("Every record and its saved evidence is deleted. The payments themselves are not undone — the biller keeps its own record of anything that was paid.")
        }
    }

    private var footerText: String {
        let base = "Unclear rows were never resent — quote the reference to the biller before paying that card again."
        guard !searchTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return base
        }
        return "\(filteredRecords.count) of \(vm.wayPaymentRecords.count) records match. \(base)"
    }

    /// The rows on screen, gathered into the same shape a finished run has.
    ///
    /// Built from whatever the search has narrowed to rather than from the
    /// whole store, so the report and the list can never disagree about what
    /// is being reported on.
    private var listSummary: WayRunSummary {
        let records = filteredRecords
        return WayRunSummary(
            amountEach: records.first?.amount ?? "",
            finishedAt: records.first?.finishedAt ?? Date(),
            stoppedEarly: false,
            abortReason: nil,
            records: records
        )
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(_ record: WayPaymentRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                WayOutcomeBadge(outcome: record.outcome)
                Text(record.number)
                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Spacer(minLength: 6)
                Text(record.amountLabel)
                    .font(.system(.subheadline, design: .monospaced, weight: .bold))
                    .foregroundStyle(WayOutcomeStyle.color(for: record.outcome))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            FlowLayout(spacing: 6, lineSpacing: 4) {
                if let route = record.route {
                    WayRouteBadge(route: route)
                }
                Text("Ref \(record.reference)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let duration = record.durationLabel {
                    Text("· \(duration)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            // The named cause leads, because it is the thing that can be acted
            // on; the biller's own wording follows it as the evidence.
            if let diagnosis = record.diagnosis, diagnosis.kind != .paid {
                Text(diagnosis.line)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else if let detail = record.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            FlowLayout(spacing: 6, lineSpacing: 4) {
                Text(record.brand)
                    .lineLimit(1)
                Text("\u{2022}")
                Text(record.finishedAt.formatted(DateFormatting.mediumDateTime))
                    .lineLimit(1)
                if !record.evidenceNames.isEmpty {
                    Text("\u{2022}")
                    Label(
                        record.hasEvidenceSequence ? "\(record.evidenceNames.count) proofs" : "Proof",
                        systemImage: "photo"
                    )
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Shared pieces

/// The colours and glyphs an outcome is drawn with, in one place so the list,
/// the detail screen and the drawn receipt can never disagree about what
/// "Declined" looks like.
enum WayOutcomeStyle {
    static func color(for outcome: WayPaymentOutcome) -> Color {
        switch outcome {
        case .paid: .teal
        case .declined: .red
        case .failed: .orange
        case .undetermined: .yellow
        }
    }

    static func icon(for outcome: WayPaymentOutcome) -> String {
        switch outcome {
        case .paid: "checkmark.seal.fill"
        case .declined: "xmark.octagon.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .undetermined: "questionmark.circle.fill"
        }
    }
}

struct WayOutcomeBadge: View {
    let outcome: WayPaymentOutcome

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: WayOutcomeStyle.icon(for: outcome))
            Text(outcome.label)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .font(.caption2.bold())
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(WayOutcomeStyle.color(for: outcome).opacity(0.14), in: Capsule())
        .foregroundStyle(WayOutcomeStyle.color(for: outcome))
    }
}

/// Which way the payment went. Worth its own badge: "Direct" is the fast path
/// with no page at all, and knowing a payment fell back to the page explains
/// most of what a slow or strange attempt did.
struct WayRouteBadge: View {
    let route: WayPaymentRoute

    private var tint: Color {
        switch route {
        case .direct: .indigo
        case .page: .brown
        }
    }

    private var icon: String {
        switch route {
        case .direct: "bolt.horizontal.fill"
        case .page: "safari.fill"
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
            Text(route.label)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .font(.system(size: 10, weight: .bold))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.14), in: Capsule())
        .foregroundStyle(tint)
    }
}
