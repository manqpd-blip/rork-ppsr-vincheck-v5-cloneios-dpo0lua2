import Combine
import SwiftUI
import WebKit

/// The live payment page, handed to a person mid-attempt.
///
/// The page inside this sheet is the *same* WebView the payment is being made
/// in — not a screenshot and not a fresh load. That is the whole point: a robot
/// check can only be answered inside the session that asked for it, so
/// rebuilding the page for display would throw away the session, the scope
/// token and everything already typed into the form.
struct WayPersonHandoffSheet: View {
    let request: WayPersonHandoff.Request
    let handoff: WayPersonHandoff
    let onContinue: () -> Void
    let onCancel: () -> Void

    @State private var secondsLeft: Int = 0
    @State private var bannerPulse: Bool = false
    /// The pending re-measure, so a burst of layout passes ends in one.
    @State private var relocateTask: Task<Void, Never>?

    private static let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                banner
                Divider()
                ZStack {
                    LivePaymentPage(webView: request.webView)
                    if let highlight = handoff.highlight {
                        HandoffFocusRing(highlight: highlight, kind: highlight.kind)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The page was measured before it had this frame. Putting it in
                // here reflows it, so the ring is measured again once it has.
                .onGeometryChange(for: CGSize.self) { proxy in
                    proxy.size
                } action: { _ in
                    scheduleRelocate()
                }
                Divider()
                footer
            }
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if secondsLeft > 0 && handoff.phase == .yourTurn {
                        Text(timeLeftLabel)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(secondsLeft < 30 ? .red : .secondary)
                    }
                }
            }
        }
        .interactiveDismissDisabled()
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .onAppear {
            updateClock()
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                bannerPulse = true
            }
        }
        .onReceive(Self.tick) { _ in updateClock() }
        .onDisappear {
            relocateTask?.cancel()
            relocateTask = nil
        }
    }

    /// Measures the ring again once the page has settled into the new size.
    ///
    /// Debounced, because a sheet presenting animates through several sizes
    /// on its way up, and the page needs a beat to reflow after the last one.
    private func scheduleRelocate() {
        relocateTask?.cancel()
        relocateTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await handoff.relocate?()
        }
    }

    private var navigationTitle: String {
        switch handoff.phase {
        case .yourTurn:
            if request.reason == .securityCheck && handoff.isCheckAnswered {
                return "Check answered — press Confirm"
            }
            if request.reason == .securityCheck && !handoff.locatedCheck {
                return "Your turn — look for the check"
            }
            return request.reason.title
        case .watchingResult:
            return "Watching for the result"
        case .showingProof:
            return "Got it — heading back"
        }
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: bannerIcon)
                    .font(.title3)
                    .foregroundStyle(bannerAccent)
                    .symbolEffect(.pulse, isActive: handoff.phase == .yourTurn)
                Text(bannerHeadline)
                    .font(.headline)
                    .foregroundStyle(bannerAccent)
                Spacer(minLength: 0)
            }

            Text(bannerBody)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .firstTextBaseline, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Paying with")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(request.cardLabel)
                        .font(.system(.title3, design: .monospaced, weight: .bold))
                        .foregroundStyle(.primary)
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Amount")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(request.amountLabel)
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .foregroundStyle(bannerAccent)
                        .lineLimit(1)
                }
            }

            Text("Ref \(request.reference)")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bannerBackground)
    }

    @ViewBuilder
    private var footer: some View {
        switch handoff.phase {
        case .yourTurn:
            VStack(spacing: 10) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onContinue()
                } label: {
                    Text(continueTitle)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                }
                .buttonStyle(.borderedProminent)
                .tint(request.reason.isRisky ? .red : (handoff.isCheckAnswered ? .teal : .orange))

                Button {
                    onCancel()
                } label: {
                    Text("Cancel — Send Nothing")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(.bar)

        case .watchingResult:
            Text("Waiting for PayWay to answer…")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(.bar)

        case .showingProof:
            Text("Proof saved. Back to Working Cards.")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(.bar)
        }
    }

    /// The go-ahead button's word. Once the page shows the check answered,
    /// "I've tapped the check" would be asking for something already done.
    /// The confirm-specific wording belongs to PayWay; another gateway gets
    /// its own button named.
    private var continueTitle: String {
        if request.reason == .securityCheck && handoff.isCheckAnswered {
            return request.gateway == "PayWay" ? "Press Confirm for me" : "Continue \(request.gateway) for me"
        }
        return request.reason.continueTitle
    }

    private var bannerHeadline: String {
        switch handoff.phase {
        case .yourTurn:
            if request.reason.isRisky { return "Nothing has been sent by this page" }
            if request.reason == .securityCheck && handoff.isCheckAnswered {
                return "Check answered — nothing sent yet"
            }
            return "Your turn — a human is needed"
        case .watchingResult:
            return "Watching for the result"
        case .showingProof:
            return "Got it"
        }
    }

    private var bannerBody: String {
        switch handoff.phase {
        case .yourTurn:
            if request.reason == .securityCheck && handoff.isCheckAnswered {
                return request.gateway == "PayWay"
                    ? "The robot check is answered and the ring has moved to Confirm. Nothing has been sent. Press Confirm on the page, or use the button below and the app will press it for you."
                    : "The robot check is answered. Nothing has been sent. Use \(request.gateway)'s own button on the page, or the button below and the app will press it for you."
            }
            if request.reason == .securityCheck && !handoff.locatedCheck {
                return "The robot check could not be located on this page. Look for the check yourself, then continue."
            }
            return request.reason.explanation(for: request.gateway)
        case .watchingResult:
            return "The page is still the live payment. As soon as a receipt or a decline lands, it will be framed and photographed."
        case .showingProof:
            return "The result is photographed. Returning to Working Cards in a moment."
        }
    }

    private var bannerIcon: String {
        switch handoff.phase {
        case .yourTurn:
            if request.reason.isRisky { return "exclamationmark.triangle.fill" }
            return handoff.isCheckAnswered ? "checkmark.circle.fill" : "hand.raised.fill"
        case .watchingResult: return "eye.fill"
        case .showingProof: return "checkmark.seal.fill"
        }
    }

    private var bannerAccent: Color {
        switch handoff.phase {
        case .yourTurn:
            if request.reason.isRisky { return .red }
            return handoff.isCheckAnswered ? .teal : Color(red: 0.95, green: 0.45, blue: 0.12)
        case .watchingResult: return .teal
        case .showingProof: return .orange
        }
    }

    private var bannerBackground: some View {
        bannerAccent.opacity(handoff.phase == .yourTurn && bannerPulse ? 0.18 : 0.10)
    }

    private var timeLeftLabel: String {
        "\(secondsLeft / 60):\(String(format: "%02d", secondsLeft % 60)) left"
    }

    private func updateClock() {
        secondsLeft = max(0, Int(request.deadline.timeIntervalSinceNow.rounded()))
    }
}

/// A pulsing ring over the measured target, in the live page's own coordinates.
private struct HandoffFocusRing: View {
    let highlight: WayHandoffHighlight
    let kind: WayHandoffHighlight.Kind

    var body: some View {
        GeometryReader { geo in
            let rect = paddedRect(in: geo.size)
            RoundedRectangle(cornerRadius: kind == .check ? 8 : 6, style: .continuous)
                .strokeBorder(ringColor, lineWidth: 3)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .shadow(color: ringColor.opacity(0.7), radius: 8)
                .phaseAnimator([false, true]) { content, pulse in
                    content.scaleEffect(pulse ? 1.04 : 1.0)
                        .opacity(pulse ? 1 : 0.72)
                } animation: { _ in
                    .easeInOut(duration: 0.85)
                }
        }
    }

    private var ringColor: Color {
        switch kind {
        case .check: Color(red: 0.95, green: 0.45, blue: 0.12)
        case .confirm: .teal
        case .result: .green
        }
    }

    private func paddedRect(in size: CGSize) -> CGRect {
        let raw = highlight.normalizedRect
        let pad: CGFloat = 8
        let x = raw.origin.x * size.width - pad
        let y = raw.origin.y * size.height - pad
        let w = raw.size.width * size.width + pad * 2
        let h = raw.size.height * size.height + pad * 2
        return CGRect(x: x, y: y, width: max(44, w), height: max(44, h))
    }
}

/// The live WebView, put on screen exactly as it is.
///
/// Deliberately does not touch the WebView's configuration, delegate or URL.
/// It is mid-payment and owned by the session driving it; this only borrows it
/// for display, and hands it back untouched when the sheet closes.
private struct LivePaymentPage: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .systemBackground
        webView.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            webView.topAnchor.constraint(equalTo: host.topAnchor),
            webView.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        return host
    }

    func updateUIView(_ host: UIView, context: Context) {}

    static func dismantleUIView(_ host: UIView, coordinator: ()) {
        // Detached, never torn down. The session still owns this WebView and
        // may be about to press Confirm inside it: stopping it here would
        // abandon a payment the person just authorised.
        for subview in host.subviews {
            subview.removeFromSuperview()
            subview.translatesAutoresizingMaskIntoConstraints = true
        }
    }
}
