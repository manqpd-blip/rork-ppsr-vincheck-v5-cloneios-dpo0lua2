import SwiftUI

/// The full origin record for one result photo.
///
/// Everything here was recorded at the moment the shutter fired, so it answers a
/// question the picture alone cannot: was this taken from a real result page, or
/// does it merely look like one.
struct CaptureProvenanceSheet: View {
    let screenshot: DebugScreenshot

    @Environment(\.dismiss) private var dismiss

    /// Resolved off the first paint: verifying the signature re-encodes the
    /// bitmap, which is far too slow to do while the sheet is laying out.
    @State private var signatureMatches: Bool?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    verdictRow
                } footer: {
                    Text(explanation)
                }

                if let provenance = screenshot.provenance {
                    Section("Page") {
                        row("Address", provenance.pageURL, monospaced: true)
                        row("Title", provenance.pageTitle)
                        row("Result wording", provenance.sawOutcomeWording ? "Present" : "Not found")
                    }

                    Section("Capture") {
                        row("Taken", provenance.capturedAt.formatted(date: .abbreviated, time: .standard))
                        row("Framing", provenance.framing.label)
                        row("Region", regionText(provenance.region))
                        row("Page zoom", provenance.pageZoomLabel)
                        row("Browser identity", provenance.browserIdentityLabel)
                        row("Tracking protection", provenance.trackingProtectionLabel)
                    }

                    Section {
                        row("Signature", provenance.shortSignature, monospaced: true)
                        LabeledContent("Pixels") {
                            switch signatureMatches {
                            case .none:
                                Text("Checking…").foregroundStyle(.secondary)
                            case .some(true):
                                Label("Unaltered", systemImage: "checkmark.seal.fill")
                                    .foregroundStyle(Color(red: 0.18, green: 0.72, blue: 0.63))
                            case .some(false):
                                Label("Do not match", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(Color(red: 0.95, green: 0.66, blue: 0.22))
                            }
                        }
                    } header: {
                        Text("Tamper check")
                    } footer: {
                        Text(signatureMatches == false
                             ? "The pixels no longer match the signature taken at capture, so this photo has changed since it was taken."
                             : "The signature is taken from the pixels at capture. If the photo is altered afterwards it stops matching.")
                    }
                }
            }
            .navigationTitle("Where this came from")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                guard signatureMatches == nil else { return }
                signatureMatches = screenshot.signatureMatches
            }
        }
    }

    private var verdictRow: some View {
        HStack(spacing: 12) {
            Image(systemName: headlineIcon)
                .font(.title2)
                .foregroundStyle(headlineTint)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.headline)
                if let detail = headlineDetail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func row(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        LabeledContent(label) {
            Text(value)
                .font(monospaced ? .system(size: 12, design: .monospaced) : .subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    private func regionText(_ rect: CGRect) -> String {
        guard rect != .zero else { return "Whole visible page" }
        let x = Int(rect.origin.x.rounded())
        let y = Int(rect.origin.y.rounded())
        let w = Int(rect.size.width.rounded())
        let h = Int(rect.size.height.rounded())
        return "\(w)×\(h) at \(x), \(y)"
    }

    private var headlineIcon: String {
        switch screenshot.proofState {
        case .confirmed: "checkmark.shield.fill"
        case .unconfirmed: "exclamationmark.shield.fill"
        case .unavailable: "shield.slash"
        }
    }

    private var headlineTint: Color {
        switch screenshot.proofState {
        case .confirmed: Color(red: 0.18, green: 0.72, blue: 0.63)
        case .unconfirmed: Color(red: 0.95, green: 0.66, blue: 0.22)
        case .unavailable: Color.secondary
        }
    }

    private var headline: String {
        switch screenshot.proofState {
        case .confirmed:
            screenshot.kind == .payment ? "Traced to a PayWay page" : "Traced to a real result page"
        case .unconfirmed: "Could not be traced"
        case .unavailable: "No origin record"
        }
    }

    private var headlineDetail: String? {
        switch screenshot.proofState {
        case .confirmed: nil
        case .unconfirmed: screenshot.provenance?.unconfirmedReason
        case .unavailable: "Taken before origin records existed"
        }
    }

    private var explanation: String {
        switch screenshot.proofState {
        case .confirmed:
            if screenshot.kind == .payment {
                "This photo came from the PayWay address below, and was framed on the payment result. It does not count as a vehicle-check verdict."
            } else {
                "This photo came from the PPSR address below, and was framed on result wording found in that page."
            }
        case .unconfirmed:
            screenshot.kind == .payment
                ? "This photo could not be traced to a PayWay page, so it is not payment proof."
                : "This photo is recorded as no verdict until you look at it, and a fail on it will not remove a card on its own."
        case .unavailable:
            "This photo predates origin records, so there is nothing to check it against."
        }
    }
}
