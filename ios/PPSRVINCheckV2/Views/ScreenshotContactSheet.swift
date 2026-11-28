import SwiftUI

/// The photo review, laid out for a screen with width: a contact sheet of every
/// capture beside one large preview.
///
/// Reviewing verdict photos one sheet at a time is fine on a phone and wasteful
/// on an iPad — the job is comparing, and comparing needs the next photo visible
/// while you look at this one. Arrow keys step, space opens the full-size viewer,
/// and the proof badge behaves exactly as it does everywhere else.
struct ScreenshotContactSheet: View {
    let screenshots: [DebugScreenshot]
    let vm: AutomationViewModel

    @State private var selectedID: String?
    @State private var showsFullSize: Bool = false
    @State private var showsCorrection: Bool = false
    @State private var showsContext: Bool = false
    @State private var showsProvenance: Bool = false

    private let columns = [GridItem(.adaptive(minimum: 132, maximum: 200), spacing: 10)]

    private var selected: DebugScreenshot? {
        guard let selectedID else { return screenshots.first }
        return screenshots.first { $0.id == selectedID } ?? screenshots.first
    }

    private var selectedIndex: Int? {
        guard let selected else { return nil }
        return screenshots.firstIndex { $0.id == selected.id }
    }

    var body: some View {
        HStack(spacing: 0) {
            contactSheet
                .frame(width: 320)

            Divider()

            preview
                .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        // Focus is what makes the key handlers live. The ring is suppressed
        // because the selected cell already shows where you are, and two
        // competing highlights read as a bug.
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { step(by: 1) }
        .onKeyPress(.upArrow) { step(by: -1) }
        .onKeyPress(.rightArrow) { step(by: 1) }
        .onKeyPress(.leftArrow) { step(by: -1) }
        .onKeyPress(.space) {
            guard selected != nil else { return .ignored }
            showsFullSize = true
            return .handled
        }
        .sheet(isPresented: $showsCorrection) {
            if let selected {
                ScreenshotCorrectionSheet(screenshot: selected, vm: vm)
            }
        }
        .sheet(isPresented: $showsProvenance) {
            if let selected {
                CaptureProvenanceSheet(screenshot: selected)
            }
        }
        .fullScreenCover(isPresented: $showsFullSize) {
            if let selected, let card = card(for: selected) {
                CardEvidenceViewer(screenshot: selected, card: card)
            }
        }
    }

    // MARK: - Contact sheet

    private var contactSheet: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(screenshots) { shot in
                        ContactSheetCell(
                            screenshot: shot,
                            isSelected: shot.id == selected?.id
                        ) {
                            selectedID = shot.id
                            showsContext = false
                        }
                        .id(shot.id)
                    }
                }
                .padding(12)
            }
            .onChange(of: selected?.id) { _, id in
                guard let id else { return }
                withAnimation(.snappy) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    // MARK: - Preview

    @ViewBuilder
    private var preview: some View {
        if let selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    previewImage(selected)
                    previewHeader(selected)
                    previewMeta(selected)
                    previewActions(selected)
                }
                .padding(18)
            }
        } else {
            ContentUnavailableView(
                "Nothing To Review",
                systemImage: "photo.stack",
                description: Text("Verdict photos appear here as reports finish.")
            )
        }
    }

    private func previewImage(_ shot: DebugScreenshot) -> some View {
        Color(.secondarySystemBackground)
            .frame(height: 420)
            .overlay {
                Image(uiImage: shownImage(shot))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .allowsHitTesting(false)
            }
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .overlay(alignment: .topLeading) {
                CaptureProofBadge(state: shot.proofState) {
                    showsProvenance = true
                }
                .padding(10)
            }
            .onTapGesture { showsFullSize = true }
            .pointerHighlight(.highlight)
            .accessibilityLabel("Result photo, full size on tap")
    }

    private func previewHeader(_ shot: DebugScreenshot) -> some View {
        HStack(spacing: 10) {
            Text(shot.stepName)
                .font(.headline)
            Spacer(minLength: 0)
            if let index = selectedIndex {
                Text("\(index + 1) of \(screenshots.count)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private func previewMeta(_ shot: DebugScreenshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(shot.cardDisplayNumber, systemImage: "creditcard")
            Label(shot.formattedTime, systemImage: "clock")
            if !shot.note.isEmpty {
                Text(shot.note)
                    .foregroundStyle(.secondary)
            }
            if !shot.userNote.isEmpty {
                Label(shot.userNote, systemImage: "pencil.circle.fill")
                    .foregroundStyle(.orange)
            }
        }
        .font(.system(.footnote, design: .monospaced))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func previewActions(_ shot: DebugScreenshot) -> some View {
        HStack(spacing: 10) {
            if shot.hasContextShot {
                Button {
                    withAnimation(.snappy) { showsContext.toggle() }
                } label: {
                    Label(
                        showsContext ? "Close-up" : "Wider Page",
                        systemImage: showsContext ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                    )
                }
                .buttonStyle(.bordered)
                .pointerHighlight()
            }

            Button {
                showsCorrection = true
            } label: {
                Label("Review", systemImage: "checkmark.seal")
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
            .pointerHighlight()

            Spacer(minLength: 0)

            Text("Space opens it full size")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Helpers

    private func shownImage(_ shot: DebugScreenshot) -> UIImage {
        if showsContext, let context = shot.contextImage {
            return context
        }
        return shot.displayImage
    }

    private func card(for shot: DebugScreenshot) -> TestCard? {
        vm.cards.first { $0.id == shot.cardId }
            ?? vm.cards.first { $0.displayNumber == shot.cardDisplayNumber }
    }

    /// Moves the selection, using the same stepping rule the card lists use.
    private func step(by delta: Int) -> KeyPress.Result {
        guard !screenshots.isEmpty else { return .ignored }
        guard let next = ListStep.next(
            from: selected?.id,
            in: screenshots.map(\.id),
            delta: delta
        ) else { return .handled }
        selectedID = next
        showsContext = false
        return .handled
    }
}

/// One thumbnail on the contact sheet.
private struct ContactSheetCell: View {
    let screenshot: DebugScreenshot
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Color(.secondarySystemBackground)
                .frame(height: 104)
                .overlay {
                    Image(uiImage: screenshot.thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .allowsHitTesting(false)
                }
                .clipShape(.rect(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isSelected ? Color.teal : Color.clear, lineWidth: 2.5)
                }
                .overlay(alignment: .bottomTrailing) {
                    verdictDot
                        .padding(6)
                }
        }
        .buttonStyle(.plain)
        .pointerHighlight(.lift)
        .accessibilityLabel("\(screenshot.stepName), \(screenshot.formattedTime)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private var verdictDot: some View {
        switch screenshot.effectiveResult {
        case .markedPass:
            dot(.green, "checkmark")
        case .markedFail:
            dot(.red, "xmark")
        case .none:
            EmptyView()
        }
    }

    private func dot(_ tint: Color, _ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 8, weight: .black))
            .foregroundStyle(.white)
            .frame(width: 16, height: 16)
            .background(tint, in: Circle())
    }
}
