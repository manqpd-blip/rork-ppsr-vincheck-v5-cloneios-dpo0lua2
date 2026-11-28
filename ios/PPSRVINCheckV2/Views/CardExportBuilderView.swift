import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The tick-box export builder, shared by both custom and stacked exports.
///
/// Two buttons in the export menu open this, one per mode. They look and behave
/// alike deliberately — the same tick-boxes, the same drag-to-reorder list — but
/// each remembers its own choices, because one feeds a spreadsheet and the other is
/// read by a person.
struct CardExportBuilderView: View {
    let mode: CardExportMode
    let vm: AutomationViewModel

    @Environment(\.dismiss) private var dismiss

    @State private var settings: CardExportSettings
    @State private var isReordering: Bool = false
    @State private var editMode: EditMode = .inactive
    @State private var isBuilding: Bool = false
    @State private var showCopiedToast: Bool = false
    @State private var showTextExporter: Bool = false
    @State private var showCSVExporter: Bool = false
    @State private var textDocument: CardExportDocument?
    @State private var csvDocument: CardCSVDocument?
    /// The build in flight, so it dies with the sheet rather than formatting
    /// five thousand cards for a screen nobody is looking at any more.
    @State private var buildTask: Task<Void, Never>?

    init(mode: CardExportMode, vm: AutomationViewModel) {
        self.mode = mode
        self.vm = vm
        _settings = State(initialValue: CardExportStore.load(mode))
    }

    var body: some View {
        NavigationStack {
            List {
                if isReordering {
                    reorderIntroSection
                    essentialsSection
                    includedSection
                } else {
                    shapeSection
                    essentialsSection
                    includedSection
                    catalogueSections
                    previewSection
                }
            }
            .listStyle(.insetGrouped)
            .environment(\.editMode, $editMode)
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) { actionBar }
            .overlay(alignment: .bottom) { copiedToast }
            .onChange(of: settings) { _, newValue in
                CardExportStore.save(newValue, for: mode)
            }
            .onDisappear {
                buildTask?.cancel()
                buildTask = nil
            }
            .modifier(exporters)
        }
    }

    /// The two save sheets, lifted out of the body.
    ///
    /// One shape per file type, because the system save panel needs to be told which
    /// it is getting — offering a CSV named `.txt` is how a spreadsheet ends up
    /// opening as one long column. Grouped into a modifier so the body's chain stays
    /// short enough to type-check quickly.
    private var exporters: CardExportSavePanels {
        CardExportSavePanels(
            showText: $showTextExporter,
            showCSV: $showCSVExporter,
            textDocument: textDocument,
            csvDocument: csvDocument,
            filename: exportFilename,
            onResult: report
        )
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Close") { dismiss() }
        }
        if settings.extras.count > 1 {
            ToolbarItem(placement: .topBarTrailing) {
                Button(isReordering ? "Done" : "Reorder") {
                    toggleReordering()
                }
                .fontWeight(isReordering ? .semibold : .regular)
            }
        }
    }

    /// Reordering hides everything else on purpose.
    ///
    /// A list has to be in editing mode for rows to be draggable, and in that mode a
    /// tick-box does not reliably register a tap. Rather than ship controls that
    /// half-work, the two jobs get their own moment.
    private func toggleReordering() {
        withAnimation(.snappy) {
            isReordering.toggle()
            editMode = isReordering ? .active : .inactive
        }
    }

    // MARK: - Output shape

    @ViewBuilder
    private var shapeSection: some View {
        if mode == .custom {
            Section {
                Picker("Shape", selection: $settings.shape) {
                    ForEach(CardExportShape.allCases) { shape in
                        Text(shape.title).tag(shape)
                    }
                }
                .pickerStyle(.segmented)

                Text(settings.shape.blurb)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if settings.shape == .singleLine {
                    Picker("Separator", selection: $settings.delimiter) {
                        ForEach(CardExportDelimiter.allCases) { option in
                            Text(delimiterLabel(option)).tag(option)
                        }
                    }
                }
            } header: {
                Text("Output")
            }
        } else {
            Section {
                Toggle(isOn: $settings.includeLabels) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Label each line")
                        Text("Writes \"Bank: HSBC\" instead of just \"HSBC\".")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Output")
            } footer: {
                Text("One detail per line, with a blank line between cards.")
            }
        }
    }

    private func delimiterLabel(_ option: CardExportDelimiter) -> String {
        "\(option.title)  \(option.sample)"
    }

    // MARK: - Fields

    private var essentialsSection: some View {
        Section {
            ForEach(CardExportField.essentials) { field in
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .frame(width: 20)
                    Text(field.title)
                    Spacer()
                    Text(field.columnName)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .moveDisabled(true)
            }
        } header: {
            Text("Always included")
        } footer: {
            Text("Every export starts with these three, in this order.")
        }
    }

    @ViewBuilder
    private var includedSection: some View {
        if settings.extras.isEmpty {
            Section {
                Text("Nothing else ticked yet — the export will be number, expiry and CVV only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Also included")
            }
        } else {
            Section {
                ForEach(settings.extras) { field in
                    includedRow(field)
                }
                .onMove(perform: moveExtras)
            } header: {
                HStack {
                    Text("Also included")
                    Spacer()
                    Text(includedCountTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                }
            } footer: {
                Text(isReordering
                     ? "Drag to set the order the export writes them in."
                     : "Tap Reorder to drag these into the order you want.")
            }
        }
    }

    private func includedRow(_ field: CardExportField) -> some View {
        HStack(spacing: 10) {
            Image(systemName: field.group.icon)
                .font(.caption)
                .foregroundStyle(.green)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(field.title)
                if !field.footnote.isEmpty {
                    Text(field.footnote)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            if !isReordering {
                Button {
                    withAnimation(.snappy) { settings.toggle(field) }
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(.red.opacity(0.8))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func moveExtras(from source: IndexSet, to destination: Int) {
        settings.extras.move(fromOffsets: source, toOffset: destination)
    }

    private var catalogueSections: some View {
        ForEach(Self.catalogueGroups) { group in
            Section {
                ForEach(Self.fields(in: group)) { field in
                    catalogueRow(field)
                }
            } header: {
                Label(group.title, systemImage: group.icon)
            }
        }
    }

    private func catalogueRow(_ field: CardExportField) -> some View {
        Button {
            withAnimation(.snappy) { settings.toggle(field) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: settings.contains(field) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(settings.contains(field) ? Color.green : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(field.title)
                        .foregroundStyle(.primary)
                    if !field.footnote.isEmpty {
                        Text(field.footnote)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var reorderIntroSection: some View {
        Section {
            Label("Drag the details into the order you want them written.", systemImage: "hand.draw")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Preview

    private var previewSection: some View {
        Section {
            if previewText.isEmpty {
                Text("No working cards to preview.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(previewText)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(.vertical, 2)
                }
            }
            Button {
                withAnimation(.snappy) { settings.extras.removeAll() }
            } label: {
                Label("Reset to number, expiry and CVV", systemImage: "arrow.counterclockwise")
                    .font(.subheadline)
            }
            .disabled(settings.extras.isEmpty)
        } header: {
            Text("Preview — first card")
        } footer: {
            Text(previewFooter)
        }
    }

    /// Built from one card only, so it stays instant however long the list is.
    private var previewText: String {
        guard let first = vm.workingCards.first else { return "" }
        let rows = [CardExportSource(card: first)]
        return CardExportBuilder.build(mode: mode, settings: settings, rows: rows)
    }

    // MARK: - Actions

    private var actionBar: some View {
        VStack(spacing: 8) {
            if isBuilding {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(buildingTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                Button {
                    copyExport()
                } label: {
                    Label("Copy", systemImage: "doc.on.doc.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.green.opacity(0.16), in: .rect(cornerRadius: 13))
                        .foregroundStyle(.green)
                }
                .buttonStyle(PressableButtonStyle())

                Button {
                    saveExport()
                } label: {
                    Label("Save file", systemImage: "square.and.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.teal.opacity(0.16), in: .rect(cornerRadius: 13))
                        .foregroundStyle(.teal)
                }
                .buttonStyle(PressableButtonStyle())
            }
            Text(scopeTitle)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
        .disabled(isBuilding || vm.workingCards.isEmpty)
    }

    @ViewBuilder
    private var copiedToast: some View {
        if showCopiedToast {
            Text("Copied to clipboard")
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.green.gradient, in: Capsule())
                .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .padding(.bottom, 96)
        }
    }

    private func copyExport() {
        buildTask?.cancel()
        isBuilding = true
        buildTask = Task {
            let text = await vm.buildWorkingCardExport(mode: mode, settings: settings)
            guard !Task.isCancelled else { return }
            UIPasteboard.general.string = text
            CopiedCardActivityController.shared.copiedSomethingElse()
            isBuilding = false
            vm.log("Copied \(mode.menuTitle) of \(vm.workingCards.count) cards", level: .success)
            withAnimation(.spring(duration: 0.3)) { showCopiedToast = true }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation { showCopiedToast = false }
        }
    }

    private func saveExport() {
        buildTask?.cancel()
        isBuilding = true
        buildTask = Task {
            let text = await vm.buildWorkingCardExport(mode: mode, settings: settings)
            guard !Task.isCancelled else { return }
            isBuilding = false
            if usesCSV {
                csvDocument = CardCSVDocument(text: text)
                showCSVExporter = true
            } else {
                textDocument = CardExportDocument(text: text)
                showTextExporter = true
            }
        }
    }

    private func report(_ result: Result<URL, Error>) {
        switch result {
        case .success:
            vm.log("Exported \(vm.workingCards.count) cards as \(mode.menuTitle)", level: .success)
        case .failure(let error):
            vm.log("Export failed: \(error.localizedDescription)", level: .error)
        }
    }

    // MARK: - Titles

    private var usesCSV: Bool {
        mode == .custom && settings.shape == .spreadsheet
    }

    private var exportFilename: String {
        CardExportBuilder.filename(
            mode: mode,
            settings: settings,
            stamp: CardExportDocument.fileStamp()
        )
    }

    private var includedCountTitle: String {
        let total = settings.orderedFields.count
        return "\(total) field\(total == 1 ? "" : "s")"
    }

    private var previewFooter: String {
        let count = settings.orderedFields.count
        return "\(count) detail\(count == 1 ? "" : "s") per card."
    }

    private var scopeTitle: String {
        let count = vm.workingCards.count
        return "Covers all \(count) working card\(count == 1 ? "" : "s")."
    }

    private var buildingTitle: String {
        "Building \(vm.workingCards.count) cards…"
    }

    /// The tick-box groups, in catalogue order and without the locked three.
    private static let catalogueGroups: [CardExportGroup] =
        CardExportGroup.allCases.filter { $0 != .essentials }

    private static func fields(in group: CardExportGroup) -> [CardExportField] {
        CardExportField.optionalFields.filter { $0.group == group }
    }
}

/// The plain-text and spreadsheet save panels, applied together.
private struct CardExportSavePanels: ViewModifier {
    @Binding var showText: Bool
    @Binding var showCSV: Bool
    let textDocument: CardExportDocument?
    let csvDocument: CardCSVDocument?
    let filename: String
    let onResult: (Result<URL, Error>) -> Void

    func body(content: Content) -> some View {
        content
            .fileExporter(
                isPresented: $showText,
                document: textDocument,
                contentType: .plainText,
                defaultFilename: filename
            ) { result in
                onResult(result)
            }
            .fileExporter(
                isPresented: $showCSV,
                document: csvDocument,
                contentType: .commaSeparatedText,
                defaultFilename: filename
            ) { result in
                onResult(result)
            }
    }
}
