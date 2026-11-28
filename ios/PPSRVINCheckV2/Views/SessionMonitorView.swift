import SwiftUI

struct SessionMonitorView: View {
    let vm: AutomationViewModel
    @State private var selectedCheck: VINCheck?
    @State private var selectedBoatFactsRecord: BoatFactsRecord?
    @State private var filterStatus: FilterOption = .all

    /// Which lane the watch pane is pointed at, if any.
    @State private var watchingLane: Int?

    /// True while the wide layout is showing lanes rather than a chosen session.
    @State private var showsLaneWall: Bool = true

    @Environment(\.isWideLayout) private var isWideLayout

    nonisolated enum FilterOption: String, CaseIterable, Identifiable {
        case all = "All"
        case active = "Active"
        case completed = "Passed"
        case failed = "Failed"

        var id: String { rawValue }
    }

    private var filteredChecks: [VINCheck] {
        switch filterStatus {
        case .all: vm.checks
        case .active: vm.checks.filter { !$0.status.isTerminal }
        case .completed: vm.completedChecks
        case .failed: vm.failedChecks
        }
    }

    private var filteredBoatFactsRecords: [BoatFactsRecord] {
        switch filterStatus {
        case .all:
            vm.boatFactsRecords
        case .active:
            []
        case .completed:
            vm.boatFactsRecords.filter { $0.outcome == .paid }
        case .failed:
            vm.boatFactsRecords.filter { $0.outcome == .declined || $0.outcome == .failed }
        }
    }

    private var showsActiveSingleRunnerBanner: Bool {
        guard filterStatus == .all || filterStatus == .active else { return false }
        return vm.isBoatFactsRun || vm.isWayRun || vm.isTokenisationRun
    }

    private var hasAnyVisibleSessionContent: Bool {
        showsActiveSingleRunnerBanner || !filteredChecks.isEmpty || !filteredBoatFactsRecords.isEmpty
    }

    var body: some View {
        if isWideLayout {
            wideBody
        } else {
            compactBody
        }
    }

    private var compactBody: some View {
        VStack(spacing: 0) {
            filterBar
            sessionList
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Sessions")
        .sheet(item: $selectedCheck) { check in
            SessionDetailSheet(check: check)
        }
        .sheet(item: $selectedBoatFactsRecord) { record in
            BoatFactsSessionDetailSheet(record: record, vm: vm)
        }
    }

    private var wideBody: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                filterBar
                sessionList
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Sessions")
            .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 480)
        } detail: {
            NavigationStack {
                detailPane
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: selectedCheck?.id) { _, id in
            if id != nil {
                selectedBoatFactsRecord = nil
                showsLaneWall = false
            }
        }
        .onChange(of: selectedBoatFactsRecord?.id) { _, id in
            if id != nil {
                selectedCheck = nil
                showsLaneWall = false
            }
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        Group {
            if let lane = watchingLane {
                ScrollView {
                    VStack(spacing: 16) {
                        LaneWatchView(vm: vm, laneIndex: lane)
                        if let check = vm.activeChecks.first(where: { $0.laneIndex == lane }) {
                            SessionDetailContent(check: check)
                                .frame(minHeight: 420)
                        }
                    }
                    .padding()
                }
                .navigationTitle("Lane \(lane)")
            } else if let record = selectedBoatFactsRecord, !showsLaneWall {
                BoatFactsSessionDetailContent(record: record, vm: vm)
                    .navigationTitle("BoatFacts Session")
            } else if let check = selectedCheck, !showsLaneWall {
                SessionDetailContent(check: check)
                    .navigationTitle("Session #\(check.displayIndex)")
            } else if vm.isBoatFactsRun {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        activeBoatFactsCard
                    }
                    .padding()
                }
                .navigationTitle("BoatFacts Running")
            } else {
                LaneWallView(
                    vm: vm,
                    onSelect: { check in
                        selectedBoatFactsRecord = nil
                        selectedCheck = check
                        showsLaneWall = false
                    },
                    onWatch: { check in
                        watchingLane = check.laneIndex
                    }
                )
                .navigationTitle(vm.activeChecks.isEmpty ? "Lanes" : "\(vm.activeChecks.count) Lanes Running")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(.systemGroupedBackground))
        .toolbar { detailToolbar }
    }

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        if watchingLane != nil {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    watchingLane = nil
                } label: {
                    Label("Stop Watching", systemImage: "eye.slash")
                }
            }
        } else if (selectedCheck != nil || selectedBoatFactsRecord != nil), !showsLaneWall {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    selectedCheck = nil
                    selectedBoatFactsRecord = nil
                    showsLaneWall = true
                } label: {
                    Label("Lanes", systemImage: "square.split.2x2")
                }
            }
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(FilterOption.allCases) { option in
                    FilterChip(
                        title: option.rawValue,
                        count: countFor(option),
                        isSelected: filterStatus == option
                    ) {
                        withAnimation(.snappy) { filterStatus = option }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
        }
    }

    private func choose(_ check: VINCheck) {
        selectedBoatFactsRecord = nil
        selectedCheck = check
        showsLaneWall = false
        watchingLane = nil
    }

    private func chooseBoatFacts(_ record: BoatFactsRecord) {
        selectedCheck = nil
        selectedBoatFactsRecord = record
        showsLaneWall = false
        watchingLane = nil
    }

    /// Runs a finished PPSR session's card again via PPSR explicitly, regardless
    /// of which mode is selected on the Dashboard mode bar.
    private func restartRun(_ check: VINCheck) {
        guard check.status.isTerminal else { return }
        vm.runSingleCard(check.card, mode: .ppsr)
    }

    private func restartBoatFacts(_ record: BoatFactsRecord) {
        guard !vm.isRunning, let card = matchingCard(for: record) else { return }
        vm.runSingleCard(card, mode: .boatFacts)
    }

    private func matchingCard(for record: BoatFactsRecord) -> TestCard? {
        if let exact = vm.cards.first(where: { $0.id == record.cardID }) {
            return exact
        }
        let plain = CardDigits.plain(record.number)
        guard !plain.isEmpty else { return nil }
        return vm.cards.first { CardDigits.plain($0.number) == plain }
    }

    private func countFor(_ option: FilterOption) -> Int {
        switch option {
        case .all:
            vm.checks.count + vm.boatFactsRecords.count + (vm.isBoatFactsRun || vm.isWayRun || vm.isTokenisationRun ? 1 : 0)
        case .active:
            vm.activeChecks.count + (vm.isBoatFactsRun || vm.isWayRun || vm.isTokenisationRun ? 1 : 0)
        case .completed:
            vm.completedChecks.count + vm.boatFactsRecords.filter { $0.outcome == .paid }.count
        case .failed:
            vm.failedChecks.count + vm.boatFactsRecords.filter { $0.outcome == .declined || $0.outcome == .failed }.count
        }
    }

    private var sessionList: some View {
        Group {
            if !hasAnyVisibleSessionContent {
                ContentUnavailableView(
                    "No Sessions",
                    systemImage: "rectangle.stack",
                    description: Text("Start a PPSR or BoatFacts run from the Dashboard, Working Cards, or Troubleshoot BoatFacts to monitor sessions here.")
                )
            } else {
                List {
                    if showsActiveSingleRunnerBanner {
                        Section("Active Run") {
                            if vm.isBoatFactsRun {
                                activeBoatFactsCard
                                    .listRowBackground(Color(.secondarySystemGroupedBackground))
                            } else {
                                activeOtherRunnerCard
                                    .listRowBackground(Color(.secondarySystemGroupedBackground))
                            }
                        }
                    }

                    if !filteredBoatFactsRecords.isEmpty {
                        Section("BoatFacts Sessions (\(filteredBoatFactsRecords.count))") {
                            ForEach(filteredBoatFactsRecords) { record in
                                Button {
                                    chooseBoatFacts(record)
                                } label: {
                                    BoatFactsSessionRowView(
                                        record: record,
                                        canRestart: !vm.isRunning && matchingCard(for: record) != nil,
                                        onRestart: { restartBoatFacts(record) }
                                    )
                                }
                                .buttonStyle(.borderless)
                                .listRowBackground(
                                    isWideLayout && selectedBoatFactsRecord?.id == record.id
                                        ? Color.teal.opacity(0.14)
                                        : Color(.secondarySystemGroupedBackground)
                                )
                            }
                        }
                    }

                    if !filteredChecks.isEmpty {
                        Section(filteredBoatFactsRecords.isEmpty && !showsActiveSingleRunnerBanner ? "" : "PPSR Sessions (\(filteredChecks.count))") {
                            ForEach(filteredChecks) { check in
                                Button {
                                    choose(check)
                                } label: {
                                    SessionRowView(check: check) {
                                        restartRun(check)
                                    }
                                }
                                .buttonStyle(.borderless)
                                .listRowBackground(
                                    isWideLayout && selectedCheck?.id == check.id
                                        ? Color.teal.opacity(0.14)
                                        : Color(.secondarySystemGroupedBackground)
                                )
                                .pointerHighlight(.highlight)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
    }

    // MARK: - Active BoatFacts / Single-Card Runner Cards

    private var activeBoatFactsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sailboat.fill")
                    .foregroundStyle(.teal)
                    .symbolEffect(.pulse, isActive: !vm.isPaused)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.isPaused ? "BoatFacts Run Paused" : "BoatFacts Run Active")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(vm.boatFactsPhase.isEmpty ? "Preparing hull-report session…" : vm.boatFactsPhase)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                Text("\(vm.boatFactsTally.total)/\(max(vm.batchTotal, 1))")
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }

            ProgressView(
                value: Double(vm.boatFactsTally.total),
                total: Double(max(vm.batchTotal, 1))
            )
            .tint(.teal)

            FlowLayout(spacing: 8, lineSpacing: 4) {
                tallyBadge("Paid \(vm.boatFactsTally.paid)", tint: .green)
                tallyBadge("Declined \(vm.boatFactsTally.declined)", tint: .red)
                tallyBadge("Failed \(vm.boatFactsTally.failed)", tint: .orange)
                if vm.boatFactsTally.undetermined > 0 {
                    tallyBadge("Unclear \(vm.boatFactsTally.undetermined)", tint: .secondary)
                }
            }

            // A headless run drives the page invisibly: the watch pane is
            // suppressed and the fact is said, not left as a blank frame.
            if vm.boatFactsHeadless {
                Label("Headless run — the page is driven invisibly. Turn headful on from the mode bar or Settings to watch it.", systemImage: "eye.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                BoatFactsWatchView(vm: vm)
            }

            HStack(spacing: 10) {
                Button {
                    if vm.isPaused {
                        vm.resumeQueue()
                    } else {
                        vm.pauseQueue()
                    }
                } label: {
                    Label(vm.isPaused ? "Resume" : "Pause", systemImage: vm.isPaused ? "play.fill" : "pause.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                    vm.stopQueue()
                } label: {
                    Label("Stop", systemImage: "stop.circle.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 4)
    }

    private var activeOtherRunnerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: vm.isWayRun ? "dollarsign.circle.fill" : "checkmark.shield.fill")
                    .foregroundStyle(.teal)
                    .symbolEffect(.pulse, isActive: !vm.isPaused)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.isWayRun ? "PayWay Run Active" : "Tokenise Verification Active")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(vm.isWayRun && !vm.wayPhase.isEmpty ? vm.wayPhase : "Processing one card at a time…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                if vm.isWayRun {
                    Text("\(vm.wayTally.total)/\(max(vm.batchTotal, 1))")
                        .font(.system(.caption, design: .monospaced, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
            }

            HStack(spacing: 10) {
                Button {
                    if vm.isPaused {
                        vm.resumeQueue()
                    } else {
                        vm.pauseQueue()
                    }
                } label: {
                    Label(vm.isPaused ? "Resume" : "Pause", systemImage: vm.isPaused ? "play.fill" : "pause.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                    vm.stopQueue()
                } label: {
                    Label("Stop", systemImage: "stop.circle.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 4)
    }

    private func tallyBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(.caption2, design: .monospaced, weight: .semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

struct BoatFactsSessionRowView: View {
    let record: BoatFactsRecord
    let canRestart: Bool
    let onRestart: () -> Void

    @State private var restartPulse: Int = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: outcomeIcon)
                    .foregroundStyle(outcomeColor)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(record.brand)
                            .font(.subheadline.bold())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if record.isProvingRun {
                            Text("proving")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.teal)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.teal.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(record.number)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Spacer(minLength: 6)

                Button {
                    restartPulse += 1
                    onRestart()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(canRestart ? Color.teal : Color.secondary)
                        .frame(width: 32, height: 32)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(Circle())
                }
                .buttonStyle(.borderless)
                .disabled(!canRestart)
                .opacity(canRestart ? 1 : 0.35)
                .accessibilityLabel("Run BoatFacts again")

                Text(BoatFactsRunner.amountLabel)
                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(.rect(cornerRadius: 4))
                    .foregroundStyle(.primary)
            }

            FlowLayout(spacing: 10, lineSpacing: 4) {
                Text(outcomeLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(outcomeColor)
                    .lineLimit(1)

                Label(String(format: "%.1fs", record.milliseconds / 1000.0), systemImage: "timer")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Label(record.hin, systemImage: "sailboat")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Label("ref \(record.reference)", systemImage: "number")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if let detail = record.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .sensoryFeedback(.impact(weight: .light), trigger: restartPulse)
    }

    private var outcomeLabel: String {
        switch record.outcome {
        case .paid: "Paid ($15.00)"
        case .declined: "Declined"
        case .failed: "Failed (nothing sent)"
        case .undetermined: "Unclear"
        }
    }

    private var outcomeIcon: String {
        switch record.outcome {
        case .paid: "checkmark.seal.fill"
        case .declined: "xmark.octagon.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .undetermined: "questionmark.circle.fill"
        }
    }

    private var outcomeColor: Color {
        switch record.outcome {
        case .paid: .green
        case .declined: .red
        case .failed, .undetermined: .orange
        }
    }
}

struct BoatFactsSessionDetailSheet: View {
    let record: BoatFactsRecord
    let vm: AutomationViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            BoatFactsSessionDetailContent(record: record, vm: vm)
                .navigationTitle("BoatFacts Session")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
    }
}

struct BoatFactsSessionDetailContent: View {
    let record: BoatFactsRecord
    let vm: AutomationViewModel

    var body: some View {
        List {
            Section("BoatFacts Check Details") {
                LabeledContent("Card") {
                    Text("\(record.brand) \(record.number)")
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                LabeledContent("Outcome") {
                    Text(record.outcome.rawValue.capitalized)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(record.outcome == .paid ? .green : record.outcome == .declined ? .red : .orange)
                }
                LabeledContent("Amount", value: BoatFactsRunner.amountLabel)
                LabeledContent("Hull Identifier (HIN)") {
                    Text(record.hin)
                        .font(.system(.caption, design: .monospaced))
                }
                LabeledContent("Reference") {
                    Text(record.reference)
                        .font(.system(.caption, design: .monospaced))
                }
                LabeledContent("Duration", value: String(format: "%.2fs", record.milliseconds / 1000.0))
                LabeledContent("Started", value: record.startedAt.formatted(DateFormatting.exportDateTime))
                LabeledContent("Mode", value: record.isProvingRun ? "Proving test check (status untouched)" : "Standard BoatFacts check")
            }

            if let detail = record.detail, !detail.isEmpty {
                Section("Gateway / Page Detail") {
                    Text(detail)
                        .font(.system(.caption, design: .monospaced))
                }
            }

            if !vm.boatFactsTrace.isEmpty, vm.boatFactsRunRecords.contains(where: { $0.id == record.id }) {
                Section("Session Page Trace") {
                    ForEach(vm.boatFactsTrace) { line in
                        Text(line.reportLine)
                            .font(.system(.caption2, design: .monospaced))
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

struct FilterChip: View {
    let title: String
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                if count > 0 {
                    Text("\(count)")
                        .font(.system(.caption2, design: .monospaced, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(isSelected ? Color.white.opacity(0.25) : Color(.tertiarySystemFill))
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(isSelected ? Color.teal : Color(.tertiarySystemFill))
            .foregroundStyle(isSelected ? .white : .primary)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct SessionRowView: View {
    let check: VINCheck
    let onRestart: () -> Void

    @State private var restartPulse: Int = 0

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: check.status.icon)
                    .foregroundStyle(statusColor)
                    .symbolEffect(.pulse, isActive: !check.status.isTerminal)

                VStack(alignment: .leading, spacing: 2) {
                    Text(check.card.brand.rawValue)
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(check.card.displayNumber)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Spacer(minLength: 6)

                restartButton

                Text("#\(check.displayIndex)")
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(.rect(cornerRadius: 4))
                    .foregroundStyle(.primary)
            }

            if !check.status.isTerminal {
                ProgressView(value: check.status.progress)
                    .tint(.teal)
            }

            FlowLayout(spacing: 10, lineSpacing: 4) {
                Text(check.status.rawValue)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(statusColor)
                    .lineLimit(1)

                Label(check.formattedDuration, systemImage: "timer")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if let identity = check.browserIdentityLabel {
                    Label(identity, systemImage: "globe")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let zoom = check.pageZoomLabel {
                    Label(zoom, systemImage: "textformat.size")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            if !check.status.isTerminal, let phase = check.phaseName {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    HStack {
                        Text(phase)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        if let changedAt = check.phaseChangedAt {
                            Text(String(format: "%.1fs", context.date.timeIntervalSince(changedAt)))
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .sensoryFeedback(.impact(weight: .light), trigger: restartPulse)
    }

    private var restartButton: some View {
        Button {
            restartPulse += 1
            onRestart()
        } label: {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(.subheadline, weight: .semibold))
                .foregroundStyle(check.status.isTerminal ? Color.teal : Color.secondary)
                .frame(width: 32, height: 32)
                .background(Color(.tertiarySystemFill))
                .clipShape(Circle())
        }
        .buttonStyle(.borderless)
        .disabled(!check.status.isTerminal)
        .opacity(check.status.isTerminal ? 1 : 0.35)
        .accessibilityLabel("Restart run")
        .accessibilityHint("Runs this session's card again")
    }

    private var statusColor: Color {
        switch check.status {
        case .completed: .green
        case .failed: .red
        case .queued: .secondary
        default: .teal
        }
    }
}

struct SessionDetailSheet: View {
    let check: VINCheck
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SessionDetailContent(check: check)
                .navigationTitle("Session Detail")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
    }
}

struct SessionDetailContent: View {
    let check: VINCheck

    var body: some View {
        List {
            Section("Details") {
                LabeledContent("Card") {
                    HStack(spacing: 4) {
                        Image(systemName: check.card.brand.iconName)
                            .foregroundStyle(.secondary)
                        Text("\(check.card.brand.rawValue) \(check.card.displayNumber)")
                            .font(.system(.caption, design: .monospaced))
                    }
                }
                LabeledContent("Status") {
                    HStack(spacing: 4) {
                        Image(systemName: check.status.icon)
                        Text(check.status.rawValue)
                    }
                    .foregroundStyle(check.status == .completed ? .green : check.status == .failed ? .red : .teal)
                }
                LabeledContent("Position in run", value: "#\(check.displayIndex)")
                LabeledContent("Concurrency slot", value: "\(check.sessionIndex)")
                LabeledContent("Duration", value: check.formattedDuration)
                if let identity = check.browserIdentityLabel {
                    LabeledContent("Browser identity", value: identity)
                }
                if let shields = check.trackingProtectionLabel {
                    LabeledContent("Tracking protection", value: shields)
                }
                if let zoom = check.pageZoomLabel {
                    LabeledContent("Page zoom", value: zoom)
                }
                if let lane = check.timeline?.laneIndex, lane > 0 {
                    LabeledContent("Browser lane", value: "\(lane)")
                }
                if let certainty = check.timeline?.submitCertainty, certainty != .unknown {
                    LabeledContent("Submit certainty", value: certainty.rawValue)
                }
                LabeledContent("Email used") {
                    Text(check.email)
                        .font(.system(.caption, design: .monospaced))
                }
            }

            if let timeline = check.timeline {
                Section("Attempt Breakdown") {
                    ForEach(Array(timeline.detailLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                    }
                    Text(timeline.technicalLine)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            if let error = check.errorMessage {
                Section("Error") {
                    Text(error)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.red)
                }
            }

            Section("Execution Log") {
                if check.logs.isEmpty {
                    Text("No log entries")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(check.logs) { entry in
                        LogRowView(entry: entry)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

struct LogRowView: View {
    let entry: LogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(entry.formattedTime)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 80, alignment: .leading)

            Text(entry.level.rawValue)
                .font(.system(.caption2, design: .monospaced, weight: .bold))
                .foregroundStyle(levelColor)
                .frame(width: 36)

            Text(entry.message)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.primary)
        }
        .listRowSeparator(.hidden)
    }

    private var levelColor: Color { entry.level.color }
}
