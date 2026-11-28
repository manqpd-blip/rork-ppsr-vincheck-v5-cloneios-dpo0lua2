import SwiftUI

/// One card's result photo, full size.
///
/// Zoom and pan are real gestures on a real `Image` rather than the Color-plus-
/// overlay pattern used for thumbnails: this is the one place the picture *is* the
/// interface, so it has to be able to receive the gestures directly.
struct CardEvidenceViewer: View {
    let screenshot: DebugScreenshot
    let card: TestCard

    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var committedScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var committedOffset: CGSize = .zero
    @State private var isShowingContext: Bool = false
    @State private var isShowingProvenance: Bool = false

    /// Whichever shot is on screen: the verdict close-up, or the wider page it
    /// was taken from.
    private var shownImage: UIImage {
        if isShowingContext, let context = screenshot.contextImage {
            return context
        }
        return screenshot.displayImage
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                Image(uiImage: shownImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                scale = min(max(committedScale * value.magnification, 1), 6)
                            }
                            .onEnded { _ in
                                committedScale = scale
                                if scale <= 1.01 { resetPosition() }
                            }
                    )
                    .simultaneousGesture(
                        DragGesture()
                            .onChanged { value in
                                guard scale > 1 else { return }
                                offset = CGSize(
                                    width: committedOffset.width + value.translation.width,
                                    height: committedOffset.height + value.translation.height
                                )
                            }
                            .onEnded { _ in committedOffset = offset }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy) {
                            if scale > 1 {
                                resetPosition()
                            } else {
                                scale = 3
                                committedScale = 3
                            }
                        }
                    }
            }
            .overlay(alignment: .topTrailing) {
                CaptureProofBadge(state: screenshot.proofState) {
                    isShowingProvenance = true
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }
            .overlay(alignment: .bottom) {
                if screenshot.hasContextShot {
                    shotPicker
                }
            }
            .navigationTitle(verdictWord)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .sheet(isPresented: $isShowingProvenance) {
                CaptureProvenanceSheet(screenshot: screenshot)
                    .presentationDetents([.medium, .large])
            }
            .onChange(of: isShowingContext) { _, _ in
                // The two shots are different sizes, so a zoom carried across
                // would land somewhere meaningless.
                withAnimation(.snappy) { resetPosition() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(
                        item: Image(uiImage: shownImage),
                        preview: SharePreview(shareTitle, image: Image(uiImage: shownImage))
                    ) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    VStack(spacing: 2) {
                        Text(screenshot.timestamp.formatted(date: .abbreviated, time: .standard))
                            .font(.caption2)
                        Text("VIN \(screenshot.vin)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// Flicks between the verdict close-up and the wider page around it.
    ///
    /// Floats above the bottom bar rather than sitting in it: the bar already
    /// carries the capture time, and a photo viewer can afford one floating
    /// control over its own darkness.
    private var shotPicker: some View {
        Picker("Shot", selection: $isShowingContext) {
            Text("Close-up").tag(false)
            Text("Wider").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 260)
        .padding(6)
        .background(.ultraThinMaterial, in: .capsule)
        .padding(.bottom, 76)
        .sensoryFeedback(.selection, trigger: isShowingContext)
        .accessibilityLabel("Choose close-up or wider view")
    }

    private func resetPosition() {
        scale = 1
        committedScale = 1
        offset = .zero
        committedOffset = .zero
    }

    private var verdictWord: String {
        switch screenshot.effectiveResult {
        case .markedPass: "Passed"
        case .markedFail: "Failed"
        case .none: "No verdict"
        }
    }

    private var shareTitle: String {
        "\(card.brand.rawValue) \(card.displayNumber) — \(verdictWord)"
    }
}
