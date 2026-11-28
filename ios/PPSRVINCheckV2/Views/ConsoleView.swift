import SwiftUI
import UniformTypeIdentifiers

/// The app's activity log.
///
/// This screen was fully built and completely unreachable — nothing in the app
/// linked to it. Every diagnostic the app produces lands here: connection checks,
/// DNS results, self-healing attempts, retry decisions, import warnings and batch
/// summaries were all being written somewhere no one could open.
struct ConsoleView: View {
    let vm: AutomationViewModel

    @State private var severity: SeverityFilter = .all
    @State private var searchText: String = ""
    @State private var isFollowing: Bool = true
    @State private var showFileExporter: Bool = false
    @State private var copiedEntryID: UUID?

    nonisolated enum SeverityFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case problems = "Problems"
        case errors = "Errors"

        var id: String { rawValue }

        func matches(_ level: LogEntry.Level) -> Bool {
            switch self {
            case .all: true
            case .problems: level == .warning || level == .error
            case .errors: level == .error
            }
        }
    }

    private var filteredLogs: [LogEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return vm.globalLogs.filter { entry in
            guard severity.matches(entry.level) else { return false }
            guard !query.isEmpty else { return true }
            return entry.message.localizedStandardContains(query)
        }
    }

    private var problemCount: Int {
        vm.globalLogs.filter { $0.level == .warning || $0.level == .error }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            filterBar
            logsList
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Activity")
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search activity")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        UIPasteboard.general.string = vm.exportLogs()
                        CopiedCardActivityController.shared.copiedSomethingElse()
                    } label: {
                        Label("Copy whole log", systemImage: "doc.on.doc")
                    }

                    Button {
                        showFileExporter = true
                    } label: {
                        Label("Export as .txt", systemImage: "square.and.arrow.up")
                    }

                    Divider()

                    Toggle(isOn: $isFollowing) {
                        Label("Follow latest", systemImage: "arrow.down.to.line")
                    }

                    Divider()

                    Button(role: .destructive) {
                        vm.clearAll()
                    } label: {
                        Label("Clear log", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .fileExporter(
            isPresented: $showFileExporter,
            document: CardExportDocument(text: vm.exportLogs()),
            contentType: .plainText,
            defaultFilename: "activity-log"
        ) { _ in
            showFileExporter = false
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(vm.isRunning ? .green : .secondary)
                .frame(width: 8, height: 8)
                .overlay {
                    if vm.isRunning {
                        Circle()
                            .stroke(.green.opacity(0.4), lineWidth: 6)
                            .scaleEffect(vm.isRunning ? 1.8 : 1)
                            .opacity(vm.isRunning ? 0 : 1)
                            .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: vm.isRunning)
                    }
                }

            Text(vm.isRunning ? "Run in progress" : "Idle")
                .font(.footnote.weight(.medium))

            Spacer()

            if problemCount > 0 {
                Label("\(problemCount)", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(.caption2, design: .rounded).weight(.bold))
                    .foregroundStyle(.orange)
            }

            Text("\(vm.globalLogs.count) of \(vm.logCap)")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            Picker("Severity", selection: $severity) {
                ForEach(SeverityFilter.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var logsList: some View {
        Group {
            if vm.globalLogs.isEmpty {
                ContentUnavailableView(
                    "No Activity Yet",
                    systemImage: "terminal",
                    description: Text("Connection checks, retries, imports and run summaries appear here as the app works.")
                )
            } else if filteredLogs.isEmpty {
                ContentUnavailableView.search
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(filteredLogs) { entry in
                                logRow(entry)
                                    .id(entry.id)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .scrollDismissesKeyboard(.immediately)
                    // Newest entries are inserted at index 0, so following the
                    // latest means pinning to the top of the list.
                    .onChange(of: filteredLogs.first?.id) { _, newest in
                        guard isFollowing, let newest else { return }
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo(newest, anchor: .top)
                        }
                    }
                }
            }
        }
    }

    private func logRow(_ entry: LogEntry) -> some View {
        Button {
            UIPasteboard.general.string = "\(entry.formattedTime) [\(entry.level.rawValue)] \(entry.message)"
            CopiedCardActivityController.shared.copiedSomethingElse()
            copiedEntryID = entry.id
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Text(entry.formattedTime)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Text("[\(entry.level.rawValue)]")
                    .foregroundStyle(entry.level.color)
                    .lineLimit(1)
                    .frame(width: 48, alignment: .leading)

                Text(entry.message)
                    .foregroundStyle(entry.level == .error ? Color.red : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)

                if copiedEntryID == entry.id {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.green)
                }
            }
            .font(.system(.caption, design: .monospaced))
            .padding(.horizontal)
            .padding(.vertical, 4)
            .background(entry.level == .error ? Color.red.opacity(0.06) : Color.clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: copiedEntryID)
    }
}
