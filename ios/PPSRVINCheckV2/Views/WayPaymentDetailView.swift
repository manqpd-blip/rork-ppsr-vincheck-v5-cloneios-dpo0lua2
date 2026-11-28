import SwiftUI
import UIKit

/// One payment, in full: how it ended, which way it went, every step it took,
/// and the picture it left behind.
///
/// The list answers "what happened"; this answers "why", which is the question
/// that actually gets asked when a payment did not do what was expected.
struct WayPaymentDetailView: View {
    let record: WayPaymentRecord

    @State private var proofs: [UIImage] = []
    @State private var isShowingFullEvidence = false
    @State private var didCopyReference = false
    @State private var didCopyReport = false
    @State private var isShowingTrace = false

    private var tint: Color { WayOutcomeStyle.color(for: record.outcome) }

    var body: some View {
        List {
            headerSection
            if let diagnosis = record.diagnosis {
                diagnosisSection(diagnosis)
            }
            detailsSection
            if !record.steps.isEmpty {
                stepsSection
            }
            if !record.trace.isEmpty {
                traceSection
            }
            evidenceSection
            if record.outcome == .undetermined {
                warningSection
            }
            reportSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle(record.outcome.label)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: record.id) {
            proofs = record.evidenceNames.compactMap { WayEvidenceStore.shared.image(named: $0) }
        }
        .fullScreenCover(isPresented: $isShowingFullEvidence) {
            WayProofViewer(record: record)
        }
    }

    // MARK: - Diagnosis

    /// What went wrong, named, with the one thing to do about it.
    ///
    /// Above the detail on purpose. The biller's own wording is evidence, not
    /// an instruction — and a person reading this screen wants to know who can
    /// fix it before they want to know exactly how it was phrased.
    private func diagnosisSection(_ diagnosis: WayDiagnosis) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "stethoscope")
                        .font(.subheadline)
                        .foregroundStyle(tint)
                    Text(diagnosis.headline)
                        .font(.subheadline.weight(.bold))
                    Spacer(minLength: 0)
                }

                if let suspect = diagnosis.kind.suspect {
                    LabeledContent("Suspect") {
                        Text(suspect.label)
                            .font(.subheadline.weight(.medium))
                    }
                }

                Text(diagnosis.kind.nextAction)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Image(systemName: diagnosis.kind.isSafeToRetry ? "arrow.clockwise.circle.fill" : "hand.raised.fill")
                        .font(.caption2)
                    Text(diagnosis.kind.isSafeToRetry
                         ? "Safe to try again — nothing left the phone"
                         : diagnosis.crossedMoneyBoundary
                            ? "Past the money boundary — the confirmation was called"
                            : "Not safe to resend on a guess")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(diagnosis.kind.isSafeToRetry ? Color.green : Color.orange)
            }
            .padding(.vertical, 2)
        } header: {
            Text("Diagnosis")
        } footer: {
            Text(WayPaymentRecord.resultDisclaimer)
        }
    }

    // MARK: - Trace

    /// Everything the attempt said, timed from its own start.
    ///
    /// Collapsed by default: it is twenty or thirty lines and most visits to
    /// this screen are answered by the steps above. When they are not, this is
    /// the only place the answer exists.
    private var traceSection: some View {
        Section {
            DisclosureGroup(isExpanded: $isShowingTrace) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(record.trace) { line in
                        HStack(alignment: .top, spacing: 8) {
                            Text("+\(line.atMs)ms")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: 62, alignment: .trailing)
                            Text(line.text)
                                .font(.system(size: 11))
                                .foregroundStyle(colour(for: line.level))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.vertical, 4)
            } label: {
                Label("Trace — \(record.trace.count) lines", systemImage: "text.alignleft")
                    .font(.subheadline)
            }
        } header: {
            Text("Everything it said")
        } footer: {
            Text("Timed from the moment this attempt started, so two attempts can be compared directly.")
        }
    }

    private func colour(for level: WayTraceLine.Level) -> Color {
        switch level {
        case .note: .secondary
        case .phase: .primary
        case .warning: .orange
        case .failure: .red
        }
    }

    // MARK: - Report

    private var reportSection: some View {
        Section {
            Button {
                UIPasteboard.general.string = WayReportBuilder.report(for: record)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy) { didCopyReport = true }
            } label: {
                Label(
                    didCopyReport ? "Report copied" : "Copy the full report",
                    systemImage: didCopyReport ? "checkmark" : "doc.on.doc"
                )
                .foregroundStyle(didCopyReport ? Color.green : Color.teal)
            }
        } footer: {
            Text("Conditions, every step with its timing, the whole trace, and what the biller said — ready to paste.")
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: WayOutcomeStyle.icon(for: record.outcome))
                        .font(.title2)
                        .foregroundStyle(tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.outcome.label)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(tint)
                        Text(record.finishedAt.formatted(DateFormatting.mediumDateTime))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text(record.amountLabel)
                        .font(.system(.title3, design: .monospaced, weight: .bold))
                        .foregroundStyle(tint)
                }

                if let detail = record.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    if let route = record.route {
                        WayRouteBadge(route: route)
                    }
                    if let duration = record.durationLabel {
                        Text(duration)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.vertical, 4)
        } footer: {
            if let route = record.route {
                Text(route.explanation)
            }
        }
    }

    // MARK: - Details

    private var detailsSection: some View {
        Section("The payment") {
            LabeledContent("Card") {
                Text("\(record.brand) \(record.number)")
                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .textSelection(.enabled)
            }

            HStack(spacing: 10) {
                LabeledContent("Reference") {
                    Text(record.reference)
                        .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .textSelection(.enabled)
                }
                Button {
                    UIPasteboard.general.string = record.reference
                    didCopyReference = true
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } label: {
                    Image(systemName: didCopyReference ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(didCopyReference ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy reference")
            }

            if let name = record.cardholderName, !name.isEmpty {
                LabeledContent("Name used") {
                    Text(name)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if let reason = record.fallbackReason, !reason.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Why the direct route stood down", systemImage: "arrow.uturn.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.brown)
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - Steps

    private var stepsSection: some View {
        Section {
            ForEach(record.steps) { step in
                HStack(alignment: .top, spacing: 11) {
                    Image(systemName: step.isPass ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(step.isPass ? .green : .red)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(step.title)
                            .font(.subheadline.weight(.medium))
                        if let detail = step.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 6)
                    if step.milliseconds > 0 {
                        Text("\(step.milliseconds)ms")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Every step, in order")
        } footer: {
            Text("A step marked failed before the confirmation means nothing had been sent at that point.")
        }
    }

    // MARK: - Evidence

    @ViewBuilder
    private var evidenceSection: some View {
        if !proofs.isEmpty {
            Section {
                // A strip rather than one picture: a page payment keeps the
                // review page just before Confirm — the last moment nothing
                // had been sent — and the result, then the drawn receipt.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(proofs.enumerated()), id: \.offset) { _, image in
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                isShowingFullEvidence = true
                            } label: {
                                Color(.secondarySystemBackground)
                                    .frame(width: 140, height: 220)
                                    .overlay {
                                        Image(uiImage: image)
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                            .allowsHitTesting(false)
                                    }
                                    .clipShape(.rect(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .contentMargins(.horizontal, 16)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    isShowingFullEvidence = true
                } label: {
                    Label(
                        proofs.count > 1 ? "Open all \(proofs.count) full size" : "Open full size",
                        systemImage: "arrow.up.left.and.arrow.down.right"
                    )
                }

                if let first = proofs.first {
                    ShareLink(
                        item: Image(uiImage: first),
                        preview: SharePreview(
                            "PayWay \(record.outcome.label) — \(record.reference)",
                            image: Image(uiImage: first)
                        )
                    ) {
                        Label("Share Proof", systemImage: "square.and.arrow.up")
                    }
                }
            } header: {
                Text(proofs.count > 1 ? "Proof — \(proofs.count) pictures" : "Proof")
            } footer: {
                Text(record.route == .page
                     ? "The review page just before Confirm, the result PayWay showed, and a receipt the app drew from what happened. What each picture shows is written into the report below."
                     : "There was no page on this route, so the app drew what happened instead.")
            }
        } else if !record.evidenceNames.isEmpty {
            Section("Proof") {
                Label("The saved pictures are no longer on this device.", systemImage: "photo.badge.exclamationmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else {
            Section("Proof") {
                Label("This payment was recorded before the app kept pictures.", systemImage: "photo.badge.exclamationmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var warningSection: some View {
        Section {
            Label {
                Text("This payment may have gone through. Quote reference \(record.reference) to the biller before paying this card again.")
                    .font(.callout)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
            }
        }
    }
}


