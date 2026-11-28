import SwiftUI
import UniformTypeIdentifiers

/// The spreadsheet import flow: source, sheet, columns, review.
struct SpreadsheetImportView: View {
    let vm: AutomationViewModel
    @Binding var isPresented: Bool

    /// A file shared in from another app, opened without asking for it again.
    var sharedFile: SharedImportFile? = nil

    @State private var model = SpreadsheetImportViewModel()
    @State private var showFileImporter: Bool = false
    @State private var hasOpenedSharedFile: Bool = false

    /// File kinds the picker will offer.
    private var allowedTypes: [UTType] {
        var types: [UTType] = []
        if let xlsx = UTType("org.openxmlformats.spreadsheetml.sheet") { types.append(xlsx) }
        types.append(contentsOf: [.commaSeparatedText, .tabSeparatedText, .plainText, .spreadsheet])
        if let xls = UTType("com.microsoft.excel.xls") { types.append(xls) }
        return types
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()
                content
                if model.isProcessing {
                    processingOverlay
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: allowedTypes
            ) { result in
                handleFileSelection(result)
            }
            .onAppear {
                model.prepare(
                    existingNumbers: Set(vm.cards.map(\.number)),
                    // The permanent ledger, not just the dead cards still in the
                    // list: a card swept out months ago must not come back in.
                    failedNumbers: vm.previouslyFailedNumbers,
                    exclusions: vm.importExclusions
                )
            }
            // A shared file has already been chosen, so the source step would be a
            // dead screen asking the user to pick the thing they just picked. The
            // flag guards against a second load if this view is re-created while the
            // wizard is part-way through.
            .task {
                guard let sharedFile, !hasOpenedSharedFile else { return }
                hasOpenedSharedFile = true
                await model.loadFile(at: sharedFile.url)
            }
        }
    }

    private var title: String {
        switch model.step {
        case .source: "Import"
        case .sheet: "Choose Sheet"
        case .size: "How Much?"
        case .columns: "Check Columns"
        case .review: "Review"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .source:
            ImportSourceStep(
                model: model,
                onChooseFile: { showFileImporter = true }
            )
        case .sheet:
            ImportSheetStep(model: model)
        case .size:
            ImportSizeStep(model: model) {
                Task { await model.confirmSize() }
            }
        case .columns:
            ImportColumnStep(model: model)
        case .review:
            ImportReviewStep(model: model, vm: vm, onConfirm: commit)
        }
    }

    private var processingOverlay: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                    .tint(.teal)
                Text(model.progressNote)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: model.progressNote)
                // A long file has to be abandonable. Stopping leaves nothing behind:
                // no cards are written until Confirm on the review screen.
                if model.canCancel {
                    Button(role: .destructive) {
                        model.cancelRead()
                    } label: {
                        Text("Stop")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(28)
            .background(.regularMaterial)
            .clipShape(.rect(cornerRadius: 18))
        }
        .transition(.opacity)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            if model.step == .source {
                Button("Cancel") { isPresented = false }
            } else {
                Button {
                    withAnimation(.snappy) { model.back() }
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            if model.step == .columns {
                Button("Review") {
                    Task { await model.advanceToReview() }
                }
                .fontWeight(.semibold)
                .disabled(!model.canContinueFromColumns)
            }
        }
    }

    private func handleFileSelection(_ result: Result<URL, Error>) {
        switch result {
        case let .success(url):
            Task { await model.loadFile(at: url) }
        case let .failure(error):
            model.errorMessage = "That file could not be opened. \(error.localizedDescription)"
        }
    }

    /// Writes the staged cards. Nothing before this point touches storage.
    private func commit() {
        let staged = model.cardsToImport
        guard !staged.isEmpty else { return }
        vm.importStagedCards(
            staged,
            sourceName: model.sourceName,
            parsedCardCount: model.preview?.parsedCardCount,
            excludedNonCardCount: model.preview?.excludedNonCardCount ?? 0
        )
        // The shared copy has served its purpose. Deleted on confirm rather than on
        // dismissal, so abandoning the wizard leaves the file waiting while a
        // finished import does not offer it again.
        if let sharedFile {
            SharedImportInbox.remove(sharedFile)
        }
        isPresented = false
    }
}

// MARK: - Source step

private struct ImportSourceStep: View {
    let model: SpreadsheetImportViewModel
    let onChooseFile: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                filePickerCard
                if let message = model.errorMessage {
                    ImportMessageBanner(message: message)
                }
                pasteCard
            }
            .padding()
        }
    }

    private var filePickerCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "tablecells")
                .font(.system(size: 38))
                .foregroundStyle(.teal)

            Text("Choose a spreadsheet")
                .font(.headline)

            Text("Excel, CSV or TSV. Card details and the billing address are read from every row.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button(action: onChooseFile) {
                Label("Browse Files", systemImage: "folder")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16))
    }

    private var pasteCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Or paste rows")
                .font(.subheadline.weight(.semibold))
            Text("Tab or comma separated, labelled blocks, or number|month|year|code lines. Non-card rows are excluded automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextEditor(text: Binding(
                get: { model.pastedText },
                set: { model.pastedText = $0 }
            ))
            .font(.system(.caption, design: .monospaced))
            .scrollContentBackground(.hidden)
            .padding(10)
            .background(Color(.tertiarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 10))
            .frame(minHeight: 140)

            Button {
                Task { await model.loadPastedText() }
            } label: {
                Text("Read Pasted Text")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
            .tint(.teal)
            .disabled(model.pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16))
    }
}

// MARK: - Sheet step

private struct ImportSheetStep: View {
    let model: SpreadsheetImportViewModel

    var body: some View {
        List {
            Section {
                ForEach(model.sheets) { sheet in
                    Button {
                        Task { await model.selectSheet(sheet.id) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(sheet.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text("\(sheet.populatedRowCount) rows with data")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .listRowBackground(Color(.secondarySystemGroupedBackground))
                }
            } header: {
                Text("This workbook has \(model.sheets.count) sheets")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }
}

// MARK: - Shared pieces

struct ImportMessageBanner: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12))
        .clipShape(.rect(cornerRadius: 12))
    }
}
