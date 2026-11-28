import SwiftUI
import UIKit

/// Every $Pay payment ever made with one card, on the card's own page.
///
/// The thing $Pay never had. A payment used to be recorded into a separate
/// history and then be invisible from the card it was made with, which meant
/// the one question anybody actually asks — "what has this card been charged?"
/// — could not be answered from the card. It can now, with the proof attached.
struct CardPaymentsSection: View {
    let card: TestCard
    let records: [WayPaymentRecord]
    /// Says what was copied, using the page's existing toast.
    let onCopy: (String) -> Void

    @State private var openProof: WayProofSelection?

    /// Money that actually moved with this card.
    private var spent: Double {
        records.filter(\.didSpend).reduce(0) { $0 + $1.amountValue }
    }

    var body: some View {
        if !records.isEmpty {
            Section {
                totalsRow

                ForEach(records) { record in
                    row(record)
                }

                Button {
                    UIPasteboard.general.string = WayReportBuilder.report(
                        forCard: card.displayNumber,
                        brand: card.brand.rawValue,
                        records: records
                    )
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onCopy("Copied this card's payment report")
                } label: {
                    Label("Copy payment report", systemImage: "doc.on.doc")
                        .font(.subheadline)
                }
            } header: {
                Text("PayWay Payments")
            } footer: {
                Text(WayPaymentRecord.resultDisclaimer)
            }
            .fullScreenCover(item: $openProof) { selection in
                WayProofViewer(record: selection.record)
            }
        }
    }

    private var totalsRow: some View {
        HStack(spacing: 14) {
            Image(systemName: "dollarsign.circle.fill")
                .font(.title3)
                .foregroundStyle(spent > 0 ? Color.teal : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(WayRunSummary.money(spent))
                    .font(.system(.title3, design: .monospaced, weight: .bold))
                    .foregroundStyle(spent > 0 ? Color.teal : Color.secondary)
                Text(spent > 0 ? "actually moved with this card" : "nothing has moved with this card")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text("\(records.count) attempt\(records.count == 1 ? "" : "s")")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    private func row(_ record: WayPaymentRecord) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                WayOutcomeBadge(outcome: record.outcome)
                Spacer(minLength: 4)
                Text(record.amountLabel)
                    .font(.system(.subheadline, design: .monospaced, weight: .bold))
                    .foregroundStyle(WayOutcomeStyle.color(for: record.outcome))
            }

            FlowLayout(spacing: 6, lineSpacing: 4) {
                if let route = record.route {
                    WayRouteBadge(route: route)
                }
                Text("Ref \(record.reference)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("\u{2022}")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text(record.finishedAt.formatted(DateFormatting.mediumDateTime))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            if let diagnosis = record.diagnosis, diagnosis.kind != .paid {
                Text(diagnosis.line)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let detail = record.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if !record.evidenceNames.isEmpty {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    openProof = WayProofSelection(record: record)
                } label: {
                    Label(
                        record.hasEvidenceSequence
                            ? "See all \(record.evidenceNames.count) proof pictures"
                            : "See the proof",
                        systemImage: "photo.on.rectangle.angled"
                    )
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.teal)
            }
        }
        .padding(.vertical, 3)
    }
}

/// A payment picked to have its proof opened. A wrapper so the cover can be
/// driven by `item:` rather than by a pair of bindings that can disagree.
struct WayProofSelection: Identifiable {
    let record: WayPaymentRecord
    var id: String { record.id }
}

/// Every picture one payment left behind, swipeable, pinchable, shareable.
///
/// A page payment keeps the review page just before Confirm — the last moment
/// nothing had been sent — and the result, followed by the receipt the app
/// drew; so this is a short sequence rather than a single image. Each picture
/// carries the caption it was saved with.
struct WayProofViewer: View {
    let record: WayPaymentRecord

    @Environment(\.dismiss) private var dismiss
    @State private var images: [UIImage] = []
    /// The file name behind each loaded picture, in the same order.
    @State private var loadedNames: [String] = []
    @State private var index: Int = 0
    @State private var scale: CGFloat = 1
    @State private var committedScale: CGFloat = 1

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if images.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.largeTitle)
                    Text("The saved pictures are no longer on this device.")
                        .font(.callout)
                }
                .foregroundStyle(.white.opacity(0.7))
            } else {
                TabView(selection: $index) {
                    ForEach(Array(images.enumerated()), id: \.offset) { offset, image in
                        // Used directly rather than behind a sizing anchor:
                        // this is a full-screen interactive viewer and the
                        // gestures have to land on the image itself.
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .scaleEffect(offset == index ? scale : 1)
                            .tag(offset)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: images.count > 1 ? .always : .never))
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            scale = min(6, max(1, committedScale * value.magnification))
                        }
                        .onEnded { _ in committedScale = scale }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.snappy) {
                        scale = scale > 1 ? 1 : 2.5
                        committedScale = scale
                    }
                }
                .onChange(of: index) { _, _ in
                    // A zoom belongs to the frame it was made on. Carrying it
                    // across leaves the next picture opening half off-screen.
                    scale = 1
                    committedScale = 1
                }
            }
        }
        .overlay(alignment: .top) { header }
        .overlay(alignment: .bottom) { footer }
        .task {
            // Loaded name by name so a caption stays with its own picture even
            // when one file has since been dropped by the store.
            var loaded: [UIImage] = []
            var names: [String] = []
            for name in record.evidenceNames {
                guard let image = WayEvidenceStore.shared.image(named: name) else { continue }
                loaded.append(image)
                names.append(name)
            }
            images = loaded
            loadedNames = names
        }
    }

    /// What the picture on screen shows, when it was saved with a caption.
    private var currentCaption: String? {
        guard loadedNames.indices.contains(index) else { return nil }
        return record.caption(forEvidenceNamed: loadedNames[index])
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(record.outcome.label) \u{2022} \(record.amountLabel)")
                    .font(.headline)
                    .foregroundStyle(WayOutcomeStyle.color(for: record.outcome))
                Text("Ref \(record.reference)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.65))
            }
            Spacer(minLength: 12)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .padding(12)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .tint(.white)
        }
        .padding(20)
        .background(
            LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
    }

    @ViewBuilder
    private var footer: some View {
        if !images.isEmpty {
            VStack(spacing: 10) {
                if let caption = currentCaption {
                    Text(caption)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if images.count > 1 {
                    Text("Picture \(index + 1) of \(images.count) \u{2022} swipe to see the rest")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.65))
                }
                ShareLink(
                    item: Image(uiImage: images[min(index, images.count - 1)]),
                    preview: SharePreview(
                        "PayWay \(record.outcome.label) \u{2014} \(record.reference)",
                        image: Image(uiImage: images[min(index, images.count - 1)])
                    )
                ) {
                    Label("Share this picture", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .tint(.white)
            }
            .padding(.bottom, 28)
            .padding(.horizontal, 20)
        }
    }
}
