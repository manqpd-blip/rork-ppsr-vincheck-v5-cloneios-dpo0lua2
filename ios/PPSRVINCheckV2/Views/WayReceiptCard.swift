import SwiftUI
import UIKit

/// Everything a receipt needs to say, gathered before the record exists.
///
/// Kept separate from `WayPaymentRecord` because the picture has to be drawn
/// *before* the record is written — the record stores the file name the
/// drawing produced, so it cannot be the thing the drawing reads from.
nonisolated struct WayReceiptContent: Sendable {
    let number: String
    let brand: String
    let amount: String
    let reference: String
    let cardholderName: String?
    let outcome: WayPaymentOutcome
    let detail: String?
    let route: WayPaymentRoute
    let steps: [WayPaymentStep]
    /// What went wrong, named. Drawn on the receipt so the picture alone is
    /// enough to hand to somebody — a screenshot that shows an ending without
    /// naming its cause sends the reader straight back into the app.
    let diagnosis: WayDiagnosis?
    let finishedAt: Date
}

/// The evidence a direct payment leaves behind.
///
/// A direct payment never draws a page, so there is nothing to photograph —
/// and a blank image would be worse than none. This draws what actually
/// happened instead: the card, the amount, the reference to quote, the
/// verdict, and every step with its timing. It is the same evidence a
/// screenshot would carry, minus the pixels nobody chose.
struct WayReceiptCard: View {
    let content: WayReceiptContent

    private var tint: Color {
        switch content.outcome {
        case .paid: .teal
        case .declined: .red
        case .failed: .orange
        case .undetermined: .yellow
        }
    }

    private var icon: String {
        switch content.outcome {
        case .paid: "checkmark.seal.fill"
        case .declined: "xmark.octagon.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .undetermined: "questionmark.circle.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Color.white.opacity(0.12))
            details
        }
        .frame(width: 420)
        .background(Color(red: 0.06, green: 0.08, blue: 0.10))
        .clipShape(.rect(cornerRadius: 20))
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 30))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(content.outcome.label)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(tint)
                Text(content.route.explanation)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer(minLength: 0)
            Text("$\(content.amount)")
                .font(.system(size: 26, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
        }
        .padding(20)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            field("Card", "\(content.brand) \(content.number)", isMono: true)
            field("Reference", content.reference, isMono: true)
            if let name = content.cardholderName, !name.isEmpty {
                field("Name used", name, isMono: false)
            }
            field("Finished", content.finishedAt.formatted(date: .abbreviated, time: .standard), isMono: false)

            if let detail = content.detail, !detail.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What happened")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                    Text(detail)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let diagnosis = content.diagnosis, diagnosis.kind != .paid {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Diagnosis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                    Text(diagnosis.line)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(diagnosis.kind.nextAction)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !content.steps.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Steps")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                    ForEach(content.steps) { step in
                        stepRow(step)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("Drawn by the app from the payment it made. No page was rendered on this route.")
                Text(WayPaymentRecord.resultDisclaimer)
            }
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.35))
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
    }

    private func field(_ label: String, _ value: String, isMono: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.45))
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 14, weight: .semibold, design: isMono ? .monospaced : .default))
                .foregroundStyle(.white)
                .multilineTextAlignment(.trailing)
        }
    }

    private func stepRow(_ step: WayPaymentStep) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: step.isPass ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(step.isPass ? Color.green : Color.red)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                if let detail = step.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            Text("\(step.milliseconds)ms")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.white.opacity(0.4))
        }
    }
}

extension WayReceiptCard {
    /// Draws the receipt to an image, for saving as a payment's evidence.
    ///
    /// `ImageRenderer` is main-actor work, which is where every caller of this
    /// already is: the runner writes the record from the main actor too.
    @MainActor
    static func render(_ content: WayReceiptContent) -> UIImage? {
        let renderer = ImageRenderer(content: WayReceiptCard(content: content))
        renderer.scale = 3
        renderer.isOpaque = true
        return renderer.uiImage
    }
}
