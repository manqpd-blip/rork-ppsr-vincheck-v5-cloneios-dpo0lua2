import SwiftUI

struct ScreenshotAlbum: Identifiable {
    let id: String
    let cardDisplayNumber: String
    let cardId: String
    let screenshots: [DebugScreenshot]

    var title: String {
        cardDisplayNumber.isEmpty ? "Unknown Card" : cardDisplayNumber
    }

    var latestTimestamp: Date {
        screenshots.first?.timestamp ?? .distantPast
    }

    var passCount: Int {
        screenshots.filter { $0.effectiveResult == .markedPass }.count
    }

    var failCount: Int {
        screenshots.filter { $0.effectiveResult == .markedFail }.count
    }


    /// The verdict from the most recent result capture.
    ///
    /// `screenshots` is sorted newest-first, so this used to read `.last` — the
    /// *oldest* shot in the album. A card retested successfully still showed as
    /// failed. It also only matched step names containing "final" or "response",
    /// neither of which the engine ever emits, so in practice it always fell
    /// through to `.none`.
    var overallResult: UserResultOverride {
        if let latestResult = screenshots.first(where: { $0.kind == .vehicleCheck && $0.stepName.contains("result") }) {
            return latestResult.effectiveResult
        }
        return screenshots.first(where: { $0.kind == .vehicleCheck })?.effectiveResult ?? .none
    }
}

struct DebugScreenshotsView: View {
    @Bindable var vm: AutomationViewModel
    @State private var selectedScreenshot: DebugScreenshot?
    @State private var selectedAlbum: ScreenshotAlbum?
    @State private var viewMode: ViewMode = .albums

    @Environment(\.isWideLayout) private var isWideLayout

    private enum ViewMode: String, CaseIterable {
        case albums = "Albums"
        case all = "All"
    }

    private var albums: [ScreenshotAlbum] {
        let grouped = Dictionary(grouping: vm.debugScreenshots) { $0.albumKey }
        return grouped.map { key, shots in
            ScreenshotAlbum(
                id: key,
                cardDisplayNumber: shots.first?.cardDisplayNumber ?? "",
                cardId: shots.first?.cardId ?? "",
                screenshots: shots.sorted { $0.timestamp > $1.timestamp }
            )
        }
        .sorted { $0.latestTimestamp > $1.latestTimestamp }
    }

    var body: some View {
        Group {
            if vm.debugScreenshots.isEmpty {
                ContentUnavailableView(
                    "No Screenshots",
                    systemImage: "photo.stack",
                    description: Text("Enable Debug Mode and run a test.\nScreenshots are captured at each automation step.\nUse Debug Mode to review and correct results.")
                )
            } else {
                mainContent
            }
        }
        .navigationTitle("Debug Mode")
        .sheet(item: $selectedScreenshot) { screenshot in
            ScreenshotCorrectionSheet(screenshot: screenshot, vm: vm)
        }
        .sheet(item: $selectedAlbum) { album in
            AlbumDetailSheet(album: album, vm: vm)
        }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            Picker("View", selection: $viewMode) {
                ForEach(ViewMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            // A wide screen reviews photos side by side rather than one sheet at a
            // time — the job is comparing, and comparing needs the next photo in
            // sight. Albums narrow the contact sheet to one card; All shows the lot.
            if isWideLayout, viewMode == .all {
                ScreenshotContactSheet(screenshots: vm.debugScreenshots, vm: vm)
            } else {
                switch viewMode {
                case .albums:
                    albumListView
                case .all:
                    allScreenshotsView
                }
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    private var albumListView: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(albums) { album in
                    Button {
                        selectedAlbum = album
                    } label: {
                        AlbumCard(album: album)
                    }
                    .buttonStyle(.plain)
                    .pointerHighlight(.lift)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
        }
    }

    private var allScreenshotsView: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(vm.debugScreenshots) { screenshot in
                    Button {
                        selectedScreenshot = screenshot
                    } label: {
                        ScreenshotCard(screenshot: screenshot)
                    }
                    .buttonStyle(.plain)
                    .pointerHighlight(.lift)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
        }
    }
}

struct AlbumCard: View {
    let album: ScreenshotAlbum

    private var resultColor: Color {
        switch album.overallResult {
        case .markedPass: .green
        case .markedFail: .red
        case .none: .secondary
        }
    }

    private var resultIcon: String {
        switch album.overallResult {
        case .markedPass: "checkmark.circle.fill"
        case .markedFail: "xmark.circle.fill"
        case .none: "questionmark.circle"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let firstShot = album.screenshots.first {
                Color(.secondarySystemBackground)
                    .frame(height: 140)
                    .overlay {
                        Image(uiImage: firstShot.image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .allowsHitTesting(false)
                    }
                    .clipShape(.rect(cornerRadii: .init(topLeading: 12, topTrailing: 12)))
                    .overlay(alignment: .topTrailing) {
                        HStack(spacing: 4) {
                            Image(systemName: resultIcon)
                            Text(album.overallResult == .markedPass ? "PASS" : album.overallResult == .markedFail ? "FAIL" : "PENDING")
                                .font(.system(.caption2, design: .monospaced, weight: .heavy))
                        }
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(resultColor)
                        .clipShape(Capsule())
                        .padding(8)
                    }
                    .overlay(alignment: .bottomLeading) {
                        Text("\(album.screenshots.count) screenshots")
                            .font(.system(.caption2, design: .monospaced, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.6))
                            .clipShape(Capsule())
                            .padding(8)
                    }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(album.title)
                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                    .lineLimit(1)

                HStack(spacing: 12) {
                    Label("\(album.screenshots.count) tests", systemImage: "doc.text")
                    Spacer()
                    if album.passCount > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text("\(album.passCount)")
                        }
                    }
                    if album.failCount > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.red)
                            Text("\(album.failCount)")
                        }
                    }
                }
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            }
            .padding(12)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 12))
    }
}

struct AlbumDetailSheet: View {
    let album: ScreenshotAlbum
    let vm: AutomationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedScreenshot: DebugScreenshot?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    albumHeader

                    LazyVStack(spacing: 12) {
                        ForEach(album.screenshots) { screenshot in
                            Button {
                                selectedScreenshot = screenshot
                            } label: {
                                ScreenshotCard(screenshot: screenshot)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $selectedScreenshot) { screenshot in
                ScreenshotCorrectionSheet(screenshot: screenshot, vm: vm)
            }
        }
        .presentationDetents([.large])
    }

    private var albumHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "photo.stack.fill")
                    .foregroundStyle(.blue)
                Text("Test Session")
                    .font(.headline)
                Spacer()
                resultBadge
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "creditcard.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(album.title)
                        .font(.system(.caption, design: .monospaced, weight: .semibold))
                }
            }

            Text(album.screenshots.count == 1 ? "1 verdict captured" : "\(album.screenshots.count) verdicts captured")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 12))
    }

    private var resultBadge: some View {
        let result = album.overallResult
        let color: Color = result == .markedPass ? .green : result == .markedFail ? .red : .secondary
        let text = result == .markedPass ? "PASS" : result == .markedFail ? "FAIL" : "PENDING"
        let icon = result == .markedPass ? "checkmark.circle.fill" : result == .markedFail ? "xmark.circle.fill" : "questionmark.circle"

        return HStack(spacing: 4) {
            Image(systemName: icon)
            Text(text)
                .font(.system(.caption, design: .monospaced, weight: .heavy))
        }
        .font(.caption)
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color)
        .clipShape(Capsule())
    }
}

struct ScreenshotCard: View {
    let screenshot: DebugScreenshot

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color(.secondarySystemBackground)
                .frame(height: 180)
                .overlay {
                    // The small copy, not the capture: a grid of these was
                    // decoding a full bitmap per cell and holding every one.
                    Image(uiImage: screenshot.thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .allowsHitTesting(false)
                }
                .clipShape(.rect(cornerRadii: .init(topLeading: 12, topTrailing: 12)))
                .overlay(alignment: .topTrailing) {
                    resultBadge
                        .padding(8)
                }
                .overlay(alignment: .topLeading) {
                    proofMark
                        .padding(8)
                }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    stepBadge
                    Spacer()
                    Text(screenshot.formattedTime)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }

                if !screenshot.note.isEmpty {
                    Text(screenshot.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if !screenshot.userNote.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "pencil.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        Text(screenshot.userNote)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                }

                HStack(spacing: 12) {
                    Label(screenshot.cardDisplayNumber, systemImage: "creditcard")
                    Label(String(screenshot.vin.prefix(8)) + "…", systemImage: "car")
                }
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.tertiary)
            }
            .padding(12)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 12))
    }

    @ViewBuilder
    private var resultBadge: some View {
        let effective = screenshot.effectiveResult
        if effective != .none || screenshot.hasUserOverride {
            let isPass = effective == .markedPass
            let isOverride = screenshot.hasUserOverride
            HStack(spacing: 4) {
                Image(systemName: isPass ? "checkmark.circle.fill" : "xmark.circle.fill")
                Text(isPass ? "PASS" : "FAIL")
                    .font(.system(.caption2, design: .monospaced, weight: .heavy))
                if isOverride {
                    Image(systemName: "person.fill")
                        .font(.system(size: 8))
                }
            }
            .font(.caption2)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isPass ? Color.green : Color.red)
            .clipShape(Capsule())
        } else if screenshot.autoDetectedResult == .unknown && screenshot.stepName.contains("result") {
            HStack(spacing: 4) {
                Image(systemName: "questionmark.circle")
                Text("REVIEW")
                    .font(.system(.caption2, design: .monospaced, weight: .heavy))
            }
            .font(.caption2)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.orange)
            .clipShape(Capsule())
        }
    }

    /// A shield on the thumbnail, so an unproven photo is obvious in a grid
    /// without opening it.
    ///
    /// Only shown on result photos: the intermediate captures are not evidence of
    /// a verdict, so marking them would be noise rather than information.
    @ViewBuilder
    private var proofMark: some View {
        if screenshot.stepName.contains("result") {
            switch screenshot.proofState {
            case .confirmed:
                proofGlyph(
                    "checkmark.shield.fill",
                    tint: Color(red: 0.18, green: 0.72, blue: 0.63),
                    label: "Origin verified"
                )
            case .unconfirmed:
                proofGlyph(
                    "exclamationmark.shield.fill",
                    tint: Color(red: 0.95, green: 0.66, blue: 0.22),
                    label: "Origin could not be verified"
                )
            case .unavailable:
                EmptyView()
            }
        }
    }

    private func proofGlyph(_ symbol: String, tint: Color, label: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .padding(5)
            .background(tint, in: .circle)
            .accessibilityLabel(label)
    }

    private var stepBadge: some View {
        Text(screenshot.stepName.replacingOccurrences(of: "_", with: " ").uppercased())
            .font(.system(.caption2, design: .monospaced, weight: .bold))
            .foregroundStyle(stepColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(stepColor.opacity(0.12))
            .clipShape(Capsule())
    }

    private var stepColor: Color {
        if screenshot.hasUserOverride {
            return screenshot.userOverride == .markedPass ? .green : .red
        }
        switch screenshot.autoDetectedResult {
        case .pass: return .green
        case .fail: return .red
        case .unknown: break
        }
        if screenshot.stepName.contains("failed") { return .red }
        if screenshot.stepName.contains("final") { return .green }
        if screenshot.stepName.contains("submit") { return .orange }
        if screenshot.stepName.contains("filled") { return .teal }
        return .blue
    }
}

struct ScreenshotCorrectionSheet: View {
    @Bindable var screenshot: DebugScreenshot
    let vm: AutomationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var editingNote: String = ""
    @State private var showConfirmCorrection: Bool = false
    @State private var showRetestConfirmation: Bool = false
    @State private var pendingOverride: UserResultOverride = .none

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // One picture per check now, so there is nothing to switch
                    // between: this is the verdict crop at 1.00x.
                    Image(uiImage: screenshot.displayImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 8))
                        .shadow(color: .black.opacity(0.2), radius: 8, y: 4)

                    autoDetectionInfo

                    correctionSection

                    noteSection

                    detailsSection
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Review Screenshot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                editingNote = screenshot.userNote
            }
            .alert("Correct Result", isPresented: $showConfirmCorrection) {
                Button("Confirm") {
                    applyCorrection(pendingOverride)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                let label = pendingOverride == .markedPass ? "PASS" : "FAIL"
                Text("Mark this as \(label)? This overrides the auto-detection and updates the card status for \(screenshot.cardDisplayNumber).")
            }
            .alert("Retest Card", isPresented: $showRetestConfirmation) {
                Button("Add to Queue") {
                    vm.requeueCardFromScreenshot(screenshot)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Add \(screenshot.cardDisplayNumber) back to the untested queue for retesting?")
            }
        }
        .presentationDetents([.large])
    }

    private var autoDetectionInfo: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "cpu")
                    .foregroundStyle(.blue)
                Text("Auto Detection")
                    .font(.headline)
            }

            HStack(spacing: 12) {
                let result = screenshot.autoDetectedResult
                Image(systemName: result == .pass ? "checkmark.circle.fill" : result == .fail ? "xmark.circle.fill" : "questionmark.circle")
                    .font(.title3)
                    .foregroundStyle(result == .pass ? .green : result == .fail ? .red : .orange)

                VStack(alignment: .leading, spacing: 2) {
                    Text(result == .pass ? "Auto: PASS" : result == .fail ? "Auto: FAIL" : "Auto: UNCERTAIN")
                        .font(.subheadline.weight(.semibold))
                    Text(result == .pass ? "Found 'vehicle searched' on page" : result == .fail ? "Found 'institution' on page" : "Neither 'vehicle searched' nor 'institution' found")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(12)
            .background(Color(.tertiarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 10))
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 12))
    }

    private var correctionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "hand.point.up.left.fill")
                    .foregroundStyle(.orange)
                Text("Correct Result")
                    .font(.headline)
                Spacer()
                Text("Helps improve detection")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if screenshot.hasUserOverride {
                HStack(spacing: 8) {
                    Image(systemName: screenshot.userOverride == .markedPass ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(screenshot.userOverride == .markedPass ? .green : .red)
                    Text("You marked this as: \(screenshot.overrideLabel)")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Button("Reset") {
                        vm.resetScreenshotOverride(screenshot)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(.rect(cornerRadius: 10))
            }

            HStack(spacing: 8) {
                Button {
                    pendingOverride = .markedPass
                    showConfirmCorrection = true
                } label: {
                    Label("Pass", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(screenshot.userOverride == .markedPass ? Color.green : Color.green.opacity(0.15))
                        .foregroundStyle(screenshot.userOverride == .markedPass ? .white : .green)
                        .clipShape(.rect(cornerRadius: 10))
                }

                Button {
                    pendingOverride = .markedFail
                    showConfirmCorrection = true
                } label: {
                    Label("Fail", systemImage: "xmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(screenshot.userOverride == .markedFail ? Color.red : Color.red.opacity(0.15))
                        .foregroundStyle(screenshot.userOverride == .markedFail ? .white : .red)
                        .clipShape(.rect(cornerRadius: 10))
                }

                Button {
                    showRetestConfirmation = true
                } label: {
                    Label("Retest", systemImage: "arrow.clockwise.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.orange.opacity(0.15))
                        .foregroundStyle(.orange)
                        .clipShape(.rect(cornerRadius: 10))
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 12))
    }

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "pencil.line")
                    .foregroundStyle(.orange)
                Text("Your Note")
                    .font(.headline)
            }

            TextField("Add a note about this screenshot...", text: $editingNote, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(.subheadline, design: .monospaced))
                .lineLimit(3...6)
                .padding(12)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(.rect(cornerRadius: 10))

            if editingNote != screenshot.userNote {
                Button {
                    screenshot.userNote = editingNote
                } label: {
                    Text("Save Note")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.accentColor)
                        .foregroundStyle(.white)
                        .clipShape(.rect(cornerRadius: 10))
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 12))
    }

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.blue)
                Text("Details")
                    .font(.headline)
            }

            detailRow("Step", value: screenshot.stepName.replacingOccurrences(of: "_", with: " "))
            detailRow("Time", value: screenshot.formattedTime)
            detailRow("Card", value: screenshot.cardDisplayNumber)
            detailRow("VIN", value: screenshot.vin)
            detailRow("Email", value: screenshot.email)

            if !screenshot.note.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Auto Note")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Text(screenshot.note)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.primary)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 12))
    }

    private func detailRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
                .frame(width: 50, alignment: .leading)
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.primary)
        }
    }

    private func applyCorrection(_ override: UserResultOverride) {
        vm.correctResult(for: screenshot, override: override)
    }
}
