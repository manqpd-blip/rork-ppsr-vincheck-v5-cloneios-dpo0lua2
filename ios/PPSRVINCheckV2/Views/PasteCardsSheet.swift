import SwiftUI
import UIKit

/// The paste-cards flow: takes the clipboard in on its own, reads every line as it
/// changes, and says what it could not read before anything is saved.
///
/// The old sheet opened half height with no keyboard and silently dropped whatever
/// it could not parse, so a paste of thirty lines could add twenty-six cards
/// without ever saying which four went missing. Here nothing is dropped quietly:
/// the count is always on screen, every failed line is listed with the reason, and
/// the import asks how to proceed rather than deciding for you.
struct PasteCardsSheet: View {
    let vm: AutomationViewModel
    @Binding var isPresented: Bool

    @State private var text: String = ""
    @State private var report: PasteCardReport = .empty
    @State private var absorbedNote: String = ""
    @State private var showDecision: Bool = false
    @State private var clipboardCount: Int = 0
    @State private var isReading: Bool = false

    /// Whether cards the app has already watched fail are allowed back in.
    ///
    /// Off, so they are held back. The check that produced the failure was paid
    /// for, and the answer it bought is kept for good — re-importing the card is
    /// a decision, not a default.
    @State private var includesPreviouslyFailed: Bool = false

    /// The failed numbers, taken once when the sheet opens.
    ///
    /// Snapshotted rather than read per keystroke on purpose: the history is the
    /// one store in the app with no limit on it, and copying a hundred thousand
    /// numbers between two letters being typed would be the slowest thing on the
    /// screen. It cannot go stale in any way that matters — nothing tests a card
    /// while a paste is being written.
    @State private var knownFailedNumbers: Set<String> = []

    /// The in-flight read, cancelled whenever the text changes again.
    ///
    /// Reading used to happen inline on every keystroke. That is fine for thirty
    /// lines and unusable at five thousand: each character typed re-read the whole
    /// list on the main thread before the letter appeared.
    @State private var readTask: Task<Void, Never>?
    @FocusState private var editorFocused: Bool
    @Environment(\.scenePhase) private var scenePhase

    private static let examples: [String] = [
        "4111111111111111|12|28|123",
        "4111111111111111,12,28,123,John,Extra",
        "4111111111111111 12/28 123",
        "5431111111111111;06;2027;456",
    ]

    /// The labelled shape, shortened to the lines that carry the card.
    ///
    /// Shown as a second example rather than replacing the first: both shapes are
    /// read, and someone whose data is one card per line should not be left
    /// wondering whether they now have to reformat it.
    private static let blockExample: String = """
    CCNUM: 4202745019660933
    EXP DATE: 05/27
    CVV: 025
    FULL NAME: …
    """

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                PasteCardEditor(
                    text: $text,
                    isFocused: $editorFocused,
                    title: editorTitle,
                    note: absorbedNote,
                    maxEditorHeight: editorHeight,
                    onPaste: { absorb(announce: true, force: true) }
                )
                .animation(.snappy(duration: 0.25), value: editorFocused)
                .animation(.snappy(duration: 0.25), value: absorbedNote)

                if report.hasContent {
                    reportArea
                } else {
                    guidance
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Paste Cards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .safeAreaInset(edge: .bottom) { actionBar }
            .confirmationDialog(
                decisionTitle,
                isPresented: $showDecision,
                titleVisibility: .visible
            ) {
                decisionActions
            } message: {
                Text(decisionMessage)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task { await open() }
        // A list copied while the sheet was already open still gets taken in.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, UIPasteboard.general.changeCount != clipboardCount else { return }
            absorb(announce: true)
        }
        .onChange(of: text) { _, _ in scheduleRead() }
        .onChange(of: includesPreviouslyFailed) { _, _ in scheduleRead() }
        .onDisappear { readTask?.cancel() }
        .task(id: absorbedNote) {
            guard !absorbedNote.isEmpty else { return }
            try? await Task.sleep(for: .seconds(4))
            absorbedNote = ""
        }
    }

    // MARK: - Editor

    /// Gives the report the room when there is one, and the whole sheet when not.
    private var editorHeight: CGFloat {
        guard report.hasContent else { return .infinity }
        return editorFocused ? 200 : 124
    }

    private var editorTitle: String {
        if isReading { return "Reading…" }
        guard report.hasContent else { return "Paste anything" }
        return report.entryDescription
    }

    // MARK: - Report

    private var reportArea: some View {
        ScrollView {
            PasteCardReportView(
                report: report,
                onCopyUnreadable: copyUnreadable,
                onRemoveLine: { remove(lines: [$0]) }
            )
            .padding(.bottom, 6)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var guidance: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("One card per line")
                .font(.footnote.weight(.bold))
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Self.examples, id: \.self) { example in
                    Text(example)
                }
            }
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(.tertiary)

            Divider().opacity(0.5)

            Text("Or labelled blocks")
                .font(.footnote.weight(.bold))
            Text(Self.blockExample)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.tertiary)
            Text("Name, address, bank, phone and email are picked up too and kept on the card. Paste one block or fifty — where one card ends and the next begins is worked out for you.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Separators are worked out for you either way, extra columns after the CVV are ignored, and an MM/YY expiry can sit in one column. Order headers and non-card lines are excluded automatically, with total cards parsed shown above.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }

    // MARK: - Actions

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { isPresented = false }
        }
        if !text.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    withAnimation(.snappy) {
                        text = ""
                        report = .empty
                    }
                    editorFocused = true
                } label: {
                    Text("Clear")
                }
            }
        }
        ToolbarItem(placement: .keyboard) {
            HStack {
                Text(keyboardHint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { editorFocused = false }
                    .font(.body.weight(.semibold))
            }
        }
    }

    private var actionBar: some View {
        VStack(spacing: 10) {
            if report.previouslyFailedCount > 0 || includesPreviouslyFailed {
                previouslyFailedToggle
            }
            testAfterImportToggle
            Button {
                if report.isClean {
                    commit()
                } else {
                    showDecision = true
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: report.isClean ? "tray.and.arrow.down.fill" : "questionmark.circle.fill")
                        .font(.subheadline.weight(.bold))
                    Text(primaryLabel)
                        .font(.headline)
                        .contentTransition(.numericText())
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(primaryTint.gradient, in: .rect(cornerRadius: 16))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(!canAct)
            .opacity(canAct ? 1.0 : 0.45)
            .sensoryFeedback(.impact(weight: .medium), trigger: showDecision)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(.bar)
    }

    /// Lets cards that have already failed a check back into the paste.
    ///
    /// Only appears when the paste actually holds some, so the bar stays a bar
    /// rather than a settings screen. Once it is on it stays visible, otherwise
    /// turning it back off would be impossible.
    private var previouslyFailedToggle: some View {
        Toggle(isOn: $includesPreviouslyFailed) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Include cards that failed before")
                    .font(.footnote.weight(.medium))
                Text(previouslyFailedDetail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(.orange)
        .sensoryFeedback(.selection, trigger: includesPreviouslyFailed)
    }

    private var previouslyFailedDetail: String {
        guard !includesPreviouslyFailed else {
            return "On. Cards this app has already watched fail are being added again."
        }
        let count: Int = report.previouslyFailedCount
        let subject: String = count == 1 ? "1 card" : "\(count) cards"
        return "Off. \(subject) held back — a check on \(count == 1 ? "it" : "them") already failed."
    }

    /// The same preference the spreadsheet importer carries, shown here too.
    ///
    /// It governs both import paths, so hiding it on the one where most cards
    /// actually arrive would make the paste button behave in a way nothing on
    /// this screen explains. Sits directly above the button it changes, and the
    /// button's own words change with it.
    private var testAfterImportToggle: some View {
        Toggle(isOn: Binding(
            get: { vm.startsTestingAfterImport },
            set: { vm.startsTestingAfterImport = $0 }
        )) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Start testing imports instantly")
                    .font(.footnote.weight(.medium))
                if vm.startsTestingAfterImport {
                    Text(testAfterImportDetail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(.teal)
        .sensoryFeedback(.selection, trigger: vm.startsTestingAfterImport)
    }

    private var testAfterImportDetail: String {
        if vm.isRunning {
            return "A run is already going, so these will wait their turn in the queue."
        }
        let count: Int = report.importableCount
        guard count > 0 else { return "A run starts as soon as cards are added." }
        let subject: String = count == 1 ? "this card" : "these \(count) cards"
        return "A run starts on \(subject) only — not the rest of your queue."
    }

    @ViewBuilder
    private var decisionActions: some View {
        if report.importableCount > 0 {
            Button(addAndSkipTitle) {
                commit()
            }
        }
        Button(copyFailedTitle) {
            copyUnreadable()
        }
        Button("Remove Them and Keep Editing") {
            remove(lines: Set(report.unreadable.map(\.lineNumber)))
            editorFocused = true
        }
        Button("Keep Editing", role: .cancel) {
            editorFocused = true
        }
    }

    private var canAct: Bool {
        report.importableCount > 0 || !report.isClean
    }

    private var addAndSkipTitle: String {
        let count: Int = report.importableCount
        let plural: String = count == 1 ? "" : "s"
        let base: String = "Add \(count) Card\(plural), Skip the Rest"
        // This dialog replaces the primary button whenever something failed to
        // read, so the button's "& Test" never got seen. Said again here.
        return vm.startsTestingAfterImport ? "\(base), Test Now" : base
    }

    private var copyFailedTitle: String {
        let count: Int = report.unreadableCount
        return "Copy the \(count) \(report.shape.capitalisedNoun(count: count))"
    }

    private var primaryLabel: String {
        if !report.isClean {
            let count: Int = report.unreadableCount
            let plural: String = count == 1 ? "" : "s"
            return "Review \(count) Problem\(plural)"
        }
        let ready: Int = report.importableCount
        guard ready > 0 else {
            if report.hasContent {
                return report.parsedCardCount == 0 ? "No Cards Parsed" : "Nothing New to Add"
            }
            return "Nothing Pasted Yet"
        }
        let plural: String = ready == 1 ? "" : "s"
        return vm.startsTestingAfterImport
            ? "Add \(ready) Card\(plural) & Test"
            : "Add \(ready) Card\(plural)"
    }

    private var primaryTint: Color {
        report.isClean ? .green : .orange
    }

    private var keyboardHint: String {
        if isReading { return "Reading…" }
        guard report.hasContent else { return "Reads as you type" }
        if report.isClean { return "\(report.parsedDescription) \u{2022} \(report.importableCount) ready" }
        return "\(report.parsedDescription) \u{2022} \(report.unreadableCount) unreadable"
    }

    private var decisionTitle: String {
        let count: Int = report.unreadableCount
        return "\(count) \(report.shape.noun(count: count)) could not be read"
    }

    /// A digest of the reasons, so the choice can be made without scrolling away.
    private var decisionMessage: String {
        let noun: String = report.shape.capitalisedNoun(count: 1)
        var parts: [String] = report.unreadable.prefix(6).map { line in
            let reason: String = line.issue?.message ?? "could not be read"
            return "\(noun) \(line.lineNumber): \(reason)"
        }
        let remaining: Int = report.unreadableCount - parts.count
        if remaining > 0 {
            parts.append("+ \(remaining) more listed below")
        }
        if report.importableCount > 0 {
            parts.append("\nThe other \(report.importableCount) can be added now.")
        }
        return parts.joined(separator: "\n")
    }

    // MARK: - Behaviour

    /// Takes the clipboard first, then raises the keyboard only if nothing came in.
    ///
    /// Doing it in this order stops the keyboard flashing up and immediately
    /// covering a report the user has not read yet.
    private func open() async {
        knownFailedNumbers = vm.previouslyFailedNumbers
        clipboardCount = UIPasteboard.general.changeCount
        absorb(announce: true)
        // The decision dialog has to wait for the reading it is about.
        await readTask?.value
        if text.isEmpty {
            try? await Task.sleep(for: .milliseconds(280))
            editorFocused = true
            return
        }
        if !report.isClean {
            try? await Task.sleep(for: .milliseconds(420))
            showDecision = true
        }
    }

    /// Pulls card data off the clipboard into the box.
    ///
    /// The automatic read is guarded by `looksLikeCardData` so a copied link or
    /// note is not dumped in; a real list that happens not to parse still comes in,
    /// because its lines need reporting rather than ignoring.
    ///
    /// - Parameter force: Set when the user tapped Paste. An explicit tap has to
    ///   take whatever is on the clipboard — refusing in silence would look broken,
    ///   and the reasons the lines cannot be read are the answer they came for.
    private func absorb(announce: Bool, force: Bool = false) {
        let board = UIPasteboard.general
        clipboardCount = board.changeCount
        guard board.hasStrings, let incoming = board.string else {
            if force { absorbedNote = "There is no text on the clipboard" }
            return
        }
        let trimmed = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if force { absorbedNote = "There is no text on the clipboard" }
            return
        }
        guard force || CardLineParser.looksLikeCardData(trimmed) else { return }
        guard !text.contains(trimmed) else {
            if force { absorbedNote = "That is already in the box" }
            return
        }

        let existing: String = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined: String = existing.isEmpty ? trimmed : "\(existing)\n\(trimmed)"
        withAnimation(.snappy) {
            text = combined
        }
        scheduleRead()
        guard announce else { return }
        // Counted rather than parsed: reading the clipboard twice just to say how
        // much arrived doubles the work on a very large paste.
        let arrived = CardLineParser.entryCount(trimmed)
        absorbedNote = "Took \(arrived.count) \(arrived.shape.noun(count: arrived.count)) from the clipboard"
    }

    /// Reads the box, letting a long paste settle before spending the effort.
    ///
    /// Short lists still read immediately — waiting on something instant would only
    /// make the app feel slower than it is.
    private func scheduleRead() {
        readTask?.cancel()
        let needsSettling = text.count > Self.settleThreshold
        readTask = Task {
            if needsSettling {
                isReading = true
                defer {
                    // Cancel during the settle wait must clear the flag; `read()`
                    // never runs on that path.
                    if Task.isCancelled { isReading = false }
                }
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
            }
            await read()
        }
    }

    /// How much text is long enough to be worth waiting for typing to stop.
    private static let settleThreshold = 4_000

    private func read() async {
        let input = text
        guard !input.isEmpty else {
            report = .empty
            isReading = false
            return
        }
        let existing = vm.savedCardNumbers
        let exclusions = vm.importExclusions
        // Handed over as an empty set when the switch says to let them in, so the
        // reader never has to know a preference exists.
        let failed: Set<String> = includesPreviouslyFailed ? [] : knownFailedNumbers
        isReading = true
        defer { isReading = false }
        let result = await Task.detached {
            CardLineParser.read(
                input,
                existingNumbers: existing,
                failedNumbers: failed,
                exclusions: exclusions
            )
        }.value
        guard !Task.isCancelled else { return }
        report = result
    }

    private func remove(lines numbers: Set<Int>) {
        guard !numbers.isEmpty else { return }
        // The shape comes from the report that listed the problem, so removing
        // entry three takes out the third block when the paste is blocks and the
        // third line when it is lines.
        let shape = report.shape
        withAnimation(.snappy) {
            text = CardLineParser.removing(entries: numbers, from: text, shape: shape)
        }
        scheduleRead()
    }

    private func copyUnreadable() {
        let lines: String = report.unreadableText
        guard !lines.isEmpty else { return }
        UIPasteboard.general.string = lines
        CopiedCardActivityController.shared.copiedSomethingElse()
        clipboardCount = UIPasteboard.general.changeCount
        let count: Int = report.unreadableCount
        absorbedNote = "Copied \(count) unreadable \(report.shape.noun(count: count))"
    }

    private func commit() {
        vm.importReadCards(
            report.importable,
            fromLineCount: report.lines.count,
            parsedCardCount: report.parsedCardCount,
            excludedNonCardCount: report.excludedNonCardCount
        )
        text = ""
        report = .empty
        isPresented = false
    }
}
