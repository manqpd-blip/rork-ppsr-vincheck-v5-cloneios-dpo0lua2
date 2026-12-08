import Foundation
import SwiftUI

/// Drives the multi-step import flow.
///
/// Parsing runs off the main actor so a long sheet never freezes the UI, while
/// the published state that SwiftUI observes stays main-actor bound.
@Observable
final class SpreadsheetImportViewModel {
    nonisolated enum Step: Int, Sendable, Comparable {
        case source
        case sheet
        case size
        case columns
        case review

        static func < (lhs: Step, rhs: Step) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var step: Step = .source
    var isProcessing: Bool = false
    var progressNote: String = ""
    var errorMessage: String?
    var pastedText: String = ""
    var skipDuplicates: Bool = false

    /// The Settings rules applied to every row: JCB, Discover and expiry.
    private var importExclusions: ImportExclusions = .default

    /// How much of an oversized file to read. Only consulted when the gate showed.
    var sizeChoice: ImportSizeChoice = .all
    /// Ticked by default: leave out cards already saved and ones already dead.
    var excludesKnownCards: Bool = true

    /// Which end of the file holds the newest cards.
    ///
    /// Starts from the answer given last time rather than from a hard-coded
    /// assumption, which is what every build before this one had: it always took
    /// the bottom of the file, so a newest-first export handed back the oldest
    /// rows every single time.
    private(set) var fileEnd: ImportFileEnd = ImportFileEndStore.load()

    /// True when the file's own dates chose the end, rather than the last answer.
    private(set) var endCameFromDates: Bool = false

    /// Whether cards that have already failed a check are allowed in.
    ///
    /// Off, so they are left out. This is the one import rule that reaches back
    /// past the card list into the permanent ledger: a card can be deleted,
    /// swept with the dead ones and emptied out of Removed, and the fact that a
    /// paid search was already spent on it still holds. Turning this on is how
    /// you deliberately buy a second opinion on a card that failed before.
    private(set) var includesPreviouslyFailed: Bool = false
    /// The cheap first pass, when one was worth doing.
    private(set) var sizeScan: ImportSizeScan?

    private(set) var sheets: [SpreadsheetSheet] = []
    private(set) var selectedSheetIndex: Int = 0
    private(set) var preview: ImportPreview?
    private(set) var sourceName: String = ""

    /// The in-flight read, so it can be abandoned.
    ///
    /// Held rather than fired and forgotten: a five-thousand-row file takes long
    /// enough that changing a column's meaning mid-read would otherwise leave two
    /// reads racing to publish their answer.
    private var previewTask: Task<Void, Never>?
    /// Bumped on every preview start so a stale completion cannot overwrite a newer one.
    private var previewGeneration = 0

    /// True while a read is running that is worth offering to stop.
    var canCancel: Bool { previewTask != nil }

    /// Manual column reassignments, keyed by column index.
    private var overrides: [Int: ColumnRole] = [:]
    /// Card numbers already saved, so duplicates can be pointed out.
    private var existingNumbers: Set<String> = []
    /// Numbers already checked and found dead, so they are not bought twice.
    private var failedNumbers: Set<String> = []

    /// The numbers the read should actually hold back, which is none of them
    /// once the switch says to bring them in.
    private var excludedFailedNumbers: Set<String> {
        includesPreviouslyFailed ? [] : failedNumbers
    }

    /// How many cards this import is holding back for having failed before.
    ///
    /// Two sources because there are two ways a row is dropped. On a small file
    /// the read itself skips them and the preview carries the count; on a gated
    /// file the size scan drops them before the read ever starts, so the preview
    /// never sees them and the scan is the only place they were counted.
    var previouslyFailedCount: Int {
        guard !includesPreviouslyFailed else { return 0 }
        let fromPreview = preview?.previouslyFailedCount ?? 0
        let fromScan = didAskAboutSize ? (sizeScan?.alreadyFailed ?? 0) : 0
        return max(fromPreview, fromScan)
    }

    /// The rows the size gate settled on, or nil for the whole file.
    private var keptRows: Set<Int>? {
        guard let sizeScan, sizeScan.needsGate else { return nil }
        return sizeScan.rows(for: sizeChoice, excludingKnown: excludesKnownCards)
    }

    /// How many cards the current gate settings would bring in.
    var gatedCardCount: Int {
        guard let sizeScan else { return 0 }
        let available = excludesKnownCards ? sizeScan.newCards : sizeScan.cardRows
        return sizeChoice.keeps(from: available)
    }

    /// True when the file was big enough that the app asked before reading it.
    var didAskAboutSize: Bool { sizeScan?.needsGate ?? false }

    /// Cards that will actually be written, honouring the duplicate switch.
    var cardsToImport: [StagedCard] {
        guard let preview else { return [] }
        guard skipDuplicates else { return preview.cards }
        return preview.cards.filter { !$0.isDuplicate }
    }

    var canContinueFromColumns: Bool {
        guard let preview else { return false }
        return preview.columns.contains { $0.role == .cardNumber || $0.role == .combined }
    }

    func prepare(existingNumbers: Set<String>, failedNumbers: Set<String>, exclusions: ImportExclusions = .default) {
        self.existingNumbers = existingNumbers
        self.failedNumbers = failedNumbers
        self.importExclusions = exclusions
    }

    /// Lets previously-failed cards in, or holds them back again, and re-reads.
    ///
    /// A re-read rather than a filter on what is already staged: those rows were
    /// never read in the first place, which is the point — the expensive
    /// normalisation is not spent on cards that are not being imported.
    func setIncludesPreviouslyFailed(_ includes: Bool) async {
        guard includes != includesPreviouslyFailed else { return }
        includesPreviouslyFailed = includes
        // A gated file's window was worked out under the old rule, and the rows
        // this switch is about were dropped before the read. Re-counting first is
        // what makes them available for the read that follows — without it the
        // switch would turn on and change nothing.
        if sizeScan != nil {
            let chosen = sizeChoice
            await runSizeScan()
            if let scan = sizeScan, scan.choices(excludingKnown: excludesKnownCards).contains(chosen) {
                sizeChoice = chosen
            }
        }
        await buildPreview()
    }

    // MARK: - Loading

    /// Reads a picked file, choosing the parser from its actual contents.
    func loadFile(at url: URL) async {
        isProcessing = true
        progressNote = "Reading \(url.lastPathComponent)"
        errorMessage = nil
        defer { isProcessing = false }

        // A document picked outside the app's container is only readable inside a
        // security-scoped access window.
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            errorMessage = "That file could not be opened. \(error.localizedDescription)"
            return
        }

        sourceName = url.lastPathComponent
        await parse(data: data)
    }

    /// Parses whatever the user pasted.
    func loadPastedText() async {
        let text = pastedText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        isProcessing = true
        progressNote = "Reading pasted text"
        errorMessage = nil
        defer { isProcessing = false }

        sourceName = "Pasted text"
        let rows = await Task.detached { DelimitedTextReader.rowsFromText(text) }.value
        sheets = [SpreadsheetSheet(id: 0, name: "Pasted text", rows: rows)]
        selectedSheetIndex = 0

        // Pasted text goes through the same gate: nothing about a five-thousand-line
        // paste is easier to swallow than a five-thousand-row file.
        await runSizeScan()
        if sizeScan?.needsGate == true {
            step = .size
            return
        }

        await buildPreview()
        step = preview?.columns.isEmpty == false ? .columns : .source
        if preview?.cards.isEmpty == true, errorMessage == nil {
            errorMessage = "No card numbers were found in that text."
        }
    }

    /// Chooses a parser from the file's magic bytes rather than its extension.
    private func parse(data: Data) async {
        let isZipContainer = data.count >= 4 && Array(data.prefix(2)) == [0x50, 0x4B]

        if isZipContainer {
            do {
                let parsed = try await Task.detached { try XLSXReader.read(data: data) }.value
                sheets = parsed.filter { $0.populatedRowCount > 0 }
                guard !sheets.isEmpty else {
                    errorMessage = SpreadsheetReadError.noSheets.localizedDescription
                    return
                }
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        } else {
            // Legacy .xls is not a ZIP, so it lands here and must be caught by
            // signature rather than parsed as text.
            let ole2: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0]
            if data.count >= 4, Array(data.prefix(4)) == ole2 {
                errorMessage = SpreadsheetReadError.legacyExcelFormat.localizedDescription
                return
            }
            guard let text = await Task.detached(operation: { DelimitedTextReader.decodeText(from: data) }).value else {
                errorMessage = SpreadsheetReadError.unreadableText.localizedDescription
                return
            }
            let rows = await Task.detached { DelimitedTextReader.rowsFromText(text) }.value
            sheets = [SpreadsheetSheet(id: 0, name: sourceName, rows: rows)]
        }

        selectedSheetIndex = 0
        overrides = [:]

        // The sheet step only earns its place when there is a real choice to make.
        if sheets.count > 1 {
            step = .sheet
        } else {
            await openSelectedSheet()
        }
    }

    // MARK: - Steps

    func selectSheet(_ index: Int) async {
        guard sheets.indices.contains(index) else { return }
        selectedSheetIndex = index
        overrides = [:]
        await openSelectedSheet()
    }

    /// Counts the chosen sheet, then either asks about its size or reads it.
    private func openSelectedSheet() async {
        await runSizeScan()
        if sizeScan?.needsGate == true {
            step = .size
            return
        }
        await buildPreview()
        step = .columns
    }

    // MARK: - The size gate

    /// The cheap first pass, used to decide whether to ask at all.
    ///
    /// Runs a second time when the file's own dates disagree with the end
    /// currently selected. That is not waste: which copy of a repeated number
    /// survives depends on the end, so adopting the file's answer without
    /// re-counting would leave the screen showing totals for the other direction.
    private func runSizeScan() async {
        await scanOnce()
        guard let suggested = sizeScan?.datedEnd, suggested != fileEnd else { return }
        fileEnd = suggested
        endCameFromDates = true
        ImportFileEndStore.save(suggested)
        await scanOnce()
    }

    /// One counting pass, against the end currently chosen.
    private func scanOnce() async {
        guard sheets.indices.contains(selectedSheetIndex) else { return }
        let sheet = sheets[selectedSheetIndex]
        let existing = existingNumbers
        let failed = failedNumbers

        isProcessing = true
        progressNote = "Counting cards in \(sheet.name)"
        defer { isProcessing = false; progressNote = "" }

        let exclusions = importExclusions
        let excludesFailed = !includesPreviouslyFailed
        let end = fileEnd
        let scan = await Task.detached {
            SpreadsheetImportPipeline.scanSize(
                rows: sheet.rows,
                existingNumbers: existing,
                failedNumbers: failed,
                excludesFailed: excludesFailed,
                exclusions: exclusions,
                keepingEnd: end
            )
        }.value

        sizeScan = scan
        sizeChoice = .all
    }

    /// Takes the other end of the file, and re-counts against it.
    ///
    /// Remembered immediately rather than on confirm: the answer is a fact about
    /// how this person's exports are written, and it stays true even if they back
    /// out of this import and come back with a different file.
    func setFileEnd(_ end: ImportFileEnd) async {
        guard end != fileEnd else { return }
        fileEnd = end
        endCameFromDates = false
        ImportFileEndStore.save(end)

        let chosen = sizeChoice
        await scanOnce()
        if let scan = sizeScan, scan.choices(excludingKnown: excludesKnownCards).contains(chosen) {
            sizeChoice = chosen
        }
    }

    /// What the current settings would actually take, for the gate to draw.
    var chosenWindow: ImportWindow? {
        sizeScan?.window(for: sizeChoice, excludingKnown: excludesKnownCards)
    }

    /// Takes the gate's answer and does the real read with it.
    func confirmSize() async {
        await buildPreview()
        step = .columns
    }

    /// Applies a manual role change and reruns the pipeline.
    func setRole(_ role: ColumnRole, forColumn index: Int) async {
        overrides[index] = role
        await buildPreview()
    }

    func resetOverrides() async {
        overrides = [:]
        await buildPreview()
    }

    func advanceToReview() async {
        if preview == nil { await buildPreview() }
        step = .review
    }

    func back() {
        switch step {
        case .source:
            break
        case .sheet:
            step = .source
        case .size:
            step = sheets.count > 1 ? .sheet : .source
        case .columns:
            if didAskAboutSize { step = .size } else { step = sheets.count > 1 ? .sheet : .source }
        case .review:
            step = .columns
        }
    }

    /// Reruns the pipeline for the selected sheet.
    ///
    /// Reads off the main actor and reports its position as it goes, so a long file
    /// says how far it has got rather than showing a spinner with nothing behind it.
    private func buildPreview() async {
        guard sheets.indices.contains(selectedSheetIndex) else { return }
        let sheet = sheets[selectedSheetIndex]
        let name = sourceName
        let existing = existingNumbers
        let failed = excludedFailedNumbers
        let currentOverrides = overrides
        let kept = keptRows
        let exclusions = importExclusions
        let total = kept?.count ?? sheet.populatedRowCount

        // A second read started while the first is still going — which is exactly what
        // reassigning a column does — must replace it, not race it.
        previewTask?.cancel()
        previewGeneration += 1
        let generation = previewGeneration

        isProcessing = true
        progressNote = Self.checkingNote(read: 0, total: total)

        let task = Task { [weak self] in
            let work = Task.detached {
                SpreadsheetImportPipeline.buildPreview(
                    rows: sheet.rows,
                    sourceName: name,
                    sheetName: sheet.name,
                    existingNumbers: existing,
                    failedNumbers: failed,
                    overrides: currentOverrides,
                    keptRows: kept,
                    exclusions: exclusions,
                    onProgress: { read, rows in
                        Task { @MainActor in
                            guard let self, self.previewGeneration == generation else { return }
                            self.reportProgress(read: read, total: rows)
                        }
                    }
                )
            }
            // A detached task does not inherit cancellation, so stopping the read has
            // to be forwarded by hand — otherwise Stop would only hide the result
            // while the work carried on churning through five thousand rows.
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }

            await MainActor.run {
                guard let self else { return }
                // A newer preview owns the UI; ignore this completion entirely.
                guard generation == self.previewGeneration else { return }
                if Task.isCancelled || result.wasCancelled {
                    self.isProcessing = false
                    self.progressNote = ""
                    return
                }
                self.finishPreview(result)
            }
        }
        previewTask = task
        await task.value
    }

    private func reportProgress(read: Int, total: Int) {
        guard isProcessing else { return }
        progressNote = Self.checkingNote(read: read, total: total)
    }

    private func finishPreview(_ result: ImportPreview) {
        preview = result
        isProcessing = false
        previewTask = nil
        progressNote = ""
    }

    /// Stops a read part way through, leaving nothing half-imported behind.
    func cancelRead() {
        previewTask?.cancel()
        previewTask = nil
        isProcessing = false
        progressNote = ""
    }

    private static func checkingNote(read: Int, total: Int) -> String {
        guard total > 0 else { return "Checking rows" }
        guard read > 0 else { return "Checking \(total) rows" }
        return "Checked \(read) of \(total) rows"
    }

    /// Clears everything so the sheet can be reused.
    func reset() {
        previewTask?.cancel()
        previewTask = nil
        step = .source
        sheets = []
        preview = nil
        overrides = [:]
        selectedSheetIndex = 0
        pastedText = ""
        errorMessage = nil
        skipDuplicates = false
        sourceName = ""
        sizeScan = nil
        sizeChoice = .all
        excludesKnownCards = true
        includesPreviouslyFailed = false
        fileEnd = ImportFileEndStore.load()
        endCameFromDates = false
    }
}
