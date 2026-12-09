import SwiftUI
import UIKit

/// The home screen, built around one question: is a run happening, and if not,
/// should one be?
///
/// The redesign came out of noticing that the old layout answered that question
/// third. Above it sat a header, a diagnostics card and a two-tone slab where the
/// app's primary action — start a run — was one half of a pair of competing
/// gradients, while the setting that governs how big that run is lived five taps
/// away in Settings.
///
/// So the order is now strictly by urgency:
///
/// 1. **The run control.** One card, one focal point. Not running: the queue and a
///    single start button, with the wave size legible on it. Running: the run
///    itself, with pause and stop in thumb reach.
/// 2. **Anything wrong.** A checkpoint waiting on a decision, a broken connection,
///    cards stuck in a requeue loop.
/// 3. **What just happened.** The last run.
/// 4. **The cards themselves.**
///
/// The palette is deliberately quieter than what it replaces. There is one
/// saturated element on screen at a time — whichever one is asking for a decision.
struct DashboardView: View {
    @Bindable var vm: AutomationViewModel
    @Environment(AppContainer.self) private var container

    @Environment(\.scenePhase) private var scenePhase

    private var network: NetworkController { container.network }

    /// Presents the activity log from the micro terminal badge.
    @State private var showActivityLog: Bool = false

    /// Drives the badge's slow breath while unread problems exist.
    @State private var pulseOpacity: Double = 1

    /// Brief confirmation after the counts row copies every line.
    @State private var showCopiedToast: Bool = false
    @State private var toastTask: Task<Void, Never>?

    /// The two import routes, now reachable from the front page.
    @State private var showSpreadsheetImport: Bool = false
    @State private var showPasteSheet: Bool = false

    /// Files handed to the app from elsewhere, waiting to be read.
    @State private var waitingFiles: [SharedImportFile] = []
    @State private var fileToImport: SharedImportFile? = nil
    /// Shared Imports wiped by the last lock — shown once so the wipe is not silent.
    @State private var lockClearedImportCount: Int = 0

    @Environment(\.isWideLayout) private var isWideLayout

    @State private var recovery = LaunchRecovery.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                statusHeader

                // Launch notices share one stack so more than two collapse into
                // "N issues" instead of burying the run control.
                LaunchAttentionStack(
                    crashReport: recovery.pendingReport,
                    showAutoPin: network.autoPinnedAwayFrom != nil,
                    migration: vm.lastResultMigration,
                    onDismissMigration: { vm.dismissResultMigrationNotice() },
                    showSafeStart: network.isSafeStartActive,
                    storageFault: vm.cardStorageFault
                )

                if lockClearedImportCount > 0 {
                    lockClearedImportsBanner
                }

                // Sits above everything but the header: a file the user has already
                // gone out of their way to send here is a stronger signal of intent
                // than anything else on the screen.
                if !waitingFiles.isEmpty {
                    sharedFilesCard
                }

                // A broken connection is worth saying on day one too — the empty
                // state used to hide the one card that explains why nothing works.
                if vm.connectionStatus == .error || vm.diagnosticReport != nil {
                    connectionDiagnosticsCard
                }

                if vm.cards.isEmpty {
                    firstRunState
                } else if isWideLayout {
                    wideLoadedContent
                } else {
                    loadedContent
                }
            }
            .padding(.horizontal, isWideLayout ? 22 : 16)
            .padding(.bottom, 36)
        }
        .refreshable {
            await vm.testConnection()
        }
        .background(Color(.systemGroupedBackground))
        .overlay(alignment: .topLeading) {
            #if DEBUG && targetEnvironment(simulator)
            ScreenshotMode.targetMarker("dashboard")
            #endif
        }
        // No title. The word sat above a header that already says what the screen
        // is and what it is doing, so it was a line of chrome restating the
        // obvious. Inline mode keeps the bar compact rather than leaving the
        // empty gap a blank large title would.
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showSpreadsheetImport) {
            SpreadsheetImportView(vm: vm, isPresented: $showSpreadsheetImport)
        }
        .sheet(item: $fileToImport, onDismiss: refreshWaitingFiles) { file in
            SpreadsheetImportView(
                vm: vm,
                isPresented: Binding(
                    get: { fileToImport != nil },
                    set: { if !$0 { fileToImport = nil } }
                ),
                sharedFile: file
            )
        }
        .sheet(isPresented: $showPasteSheet) {
            PasteCardsSheet(vm: vm, isPresented: $showPasteSheet)
        }
        .overlay(alignment: .bottom) {
            if showCopiedToast {
                CopyConfirmation(message: "Copied \(vm.workingCards.count) card\(vm.workingCards.count == 1 ? "" : "s")")
                    .padding(.bottom, 20)
            }
        }
        .onDisappear {
            toastTask?.cancel()
            toastTask = nil
        }
        .sheet(isPresented: $showActivityLog) {
            NavigationStack {
                ConsoleView(vm: vm)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Done") { showActivityLog = false }
                        }
                    }
            }
        }
        // Once per launch, not once per visit. This check stands up a web view and
        // loads a page, so running it on every return to the tab left several
        // overlapping. Pull to refresh and the status pill are the deliberate ways
        // to ask for a fresh one.
        .task {
            #if DEBUG && targetEnvironment(simulator)
            if ScreenshotMode.isAppStoreScenario {
                return
            }
            #endif
            await vm.runLaunchConnectionCheckIfNeeded()
        }
        // Runs on first appearance and again on every return: a file can arrive from
        // the Share sheet while this screen is already on display, and the app is
        // suspended rather than relaunched when that happens.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            SharedImportInbox.purgeExpired()
            refreshWaitingFiles()
            let cleared = SharedImportInbox.takeLockClearedCount()
            if cleared > 0 {
                withAnimation(.snappy) { lockClearedImportCount = cleared }
            }
            vm.refreshVPNSuggestion()
        }
    }

    private func refreshWaitingFiles() {
        withAnimation(.snappy) {
            waitingFiles = SharedImportInbox.pending()
        }
    }

    private var lockClearedImportsBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "tray.full")
                .font(.title3)
                .foregroundStyle(ConsoleTheme.warning)
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    lockClearedImportCount == 1
                        ? "A shared import was cleared when the app locked"
                        : "\(lockClearedImportCount) shared imports were cleared when the app locked"
                )
                .font(.subheadline.weight(.semibold))
                Text("Shared files hold card numbers in App Group storage, so locking wipes them with the cover screen. Share the file again after unlocking.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Dismiss") {
                withAnimation(.snappy) { lockClearedImportCount = 0 }
            }
            .font(.caption.weight(.semibold))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ConsoleTheme.warning.opacity(0.10), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ConsoleTheme.warning.opacity(0.30), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Shared in from elsewhere

    /// Files sent to the app from Files, Mail or anywhere else with a Share button.
    ///
    /// Only ever reachable behind the cover screen: the whole app is swapped out
    /// while locked, so a file that arrives before unlocking waits without leaving
    /// any trace on the register.
    private var sharedFilesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ConsoleTheme.process)
                Text(waitingFiles.count == 1 ? "A file is waiting" : "\(waitingFiles.count) files are waiting")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
            }

            ForEach(waitingFiles) { file in
                waitingFileRow(file)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(ConsoleTheme.process.opacity(0.35), lineWidth: 1)
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func waitingFileRow(_ file: SharedImportFile) -> some View {
        HStack(spacing: 12) {
            Button {
                fileToImport = file
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "tablecells")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(ConsoleTheme.process)
                        .frame(width: 26, height: 26)
                        .background(ConsoleTheme.process.opacity(0.12), in: .rect(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.displayName)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(file.sizeDescription)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    Spacer(minLength: 0)

                    Text("Import")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ConsoleTheme.process)
                }
                .contentShape(.rect)
            }
            .buttonStyle(PressableButtonStyle())

            Button {
                SharedImportInbox.remove(file)
                refreshWaitingFiles()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Discard \(file.displayName)")
        }
    }

    /// Everything below the header once there are cards to talk about.
    ///
    /// Split out of `body` rather than inlined: the root of this screen now holds a
    /// branch, two sheets, an overlay and a toast, and SwiftUI's type checker gives
    /// up somewhere around there. It also states the running order in one readable
    /// list, which the old body did not.
    @ViewBuilder
    private var loadedContent: some View {
        // Command center: run control first, then operational queues, then secondary cards.
        DashboardRunControl(
            vm: vm,
            showSpreadsheetImport: $showSpreadsheetImport,
            showPasteSheet: $showPasteSheet
        )

        if !vm.testingCards.isEmpty {
            cardSection(title: "Checking Now", cards: vm.testingCards, color: ConsoleTheme.process, icon: "arrow.triangle.2.circlepath")
        }
        if !vm.cardsNeedingRetest.isEmpty {
            needsRetestSection
        }
        if !vm.orderedQueue.isEmpty {
            thisWaveSection
        }
        if !vm.deadCards.isEmpty {
            deadCardsSection
        }

        DashboardSecondaryCards(
            vm: vm,
            showCopiedToast: $showCopiedToast,
            toastTask: $toastTask
        )
    }

    /// The same cards, in two columns, for a screen that has the width for it.
    ///
    /// Left column: do (run / import / queues). Right column: read (secondary cards).
    private var wideLoadedContent: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(spacing: 18) {
                DashboardRunControl(
                    vm: vm,
                    showSpreadsheetImport: $showSpreadsheetImport,
                    showPasteSheet: $showPasteSheet
                )

                if !vm.orderedQueue.isEmpty {
                    thisWaveSection
                }

                if !vm.deadCards.isEmpty {
                    deadCardsSection
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)

            VStack(spacing: 18) {
                if !vm.testingCards.isEmpty {
                    cardSection(
                        title: "Checking Now",
                        cards: vm.testingCards,
                        color: ConsoleTheme.process,
                        icon: "arrow.triangle.2.circlepath"
                    )
                }

                if !vm.cardsNeedingRetest.isEmpty {
                    needsRetestSection
                }

                DashboardSecondaryCards(
                    vm: vm,
                    showCopiedToast: $showCopiedToast,
                    toastTask: $toastTask
                )
            }
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    /// The preview of the next start: this wave only, with the full queue one
    /// tap away rather than being a wall of cards that never says which half runs.
    private var thisWaveSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "wave.3.right")
                    .font(.subheadline)
                    .foregroundStyle(ConsoleTheme.process)
                Text("This Wave")
                    .font(.headline)
                Spacer()
                Text("\(vm.thisWaveCards.count)")
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(ConsoleTheme.process.opacity(0.12))
                    .clipShape(Capsule())
                    .foregroundStyle(ConsoleTheme.process)

                Button {
                    vm.showQueue = true
                } label: {
                    HStack(spacing: 3) {
                        Text("Queue")
                            .font(.caption.bold())
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(ConsoleTheme.process)
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityHint("Opens the full queue")
            }

            ForEach(vm.thisWaveCards.prefix(Self.sectionPreviewLimit)) { card in
                NavigationLink(value: CardRoute(card.id)) {
                    CardRow(vm: vm, card: card, accentColor: ConsoleTheme.process)
                }
                .buttonStyle(.plain)
            }

            if !vm.waitingCards.isEmpty {
                Button {
                    vm.showQueue = true
                } label: {
                    Text("+\(vm.waitingCards.count) more waiting — see the queue")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                        .contentShape(.rect)
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }

    // MARK: - Header

    private var statusHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "bolt.shield.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(ConsoleTheme.process)
                    .symbolEffect(.pulse, isActive: vm.isRunning)

                VStack(alignment: .leading, spacing: 2) {
                    Text("PPSR TestFlow")
                        .font(.headline)
                    Text("transact.ppsr.gov.au")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                connectionBadge
            }

            // The route chip sits inside the header card so it is always
            // visible: one line saying how outbound traffic is routed, and
            // one tap to the sheet that changes it.
            NetworkStatusChip {
                vm.showConnectionSheet = true
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 14))
        // Activity no longer has a tab of its own, so it keeps a way in from here.
        // Deliberately in the corner and deliberately tiny: a shortcut, not a
        // headline competing with the run control below it.
        .overlay(alignment: .topTrailing) {
            activityTerminalBadge
        }
    }

    /// A micro terminal prompt that opens the activity log.
    ///
    /// Pure black fill and one neon-green dot, at caption-2 size — small enough to
    /// be missed until looked for, with a tap target padded out to a comfortable
    /// size so "tiny" does not also mean "hard to hit".
    private var activityTerminalBadge: some View {
        Button {
            showActivityLog = true
        } label: {
            HStack(spacing: 3) {
                Circle()
                    .fill(Color(red: 0.24, green: 1, blue: 0.44))
                    .frame(width: 3.5, height: 3.5)
                    .shadow(color: Color(red: 0.24, green: 1, blue: 0.44).opacity(0.9), radius: 2.5)
                    // Still when there is nothing to read, breathing when there is.
                    .opacity(vm.logProblemCount > 0 ? pulseOpacity : 1)

                Text(activityBadgeLabel)
                    .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.24, green: 1, blue: 0.44))
                    .kerning(0.2)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(.black, in: RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color(red: 0.24, green: 1, blue: 0.44).opacity(0.28), lineWidth: 0.5)
            )
            // Padding outside the fill: the graphic stays micro while the tap area
            // does not. It also holds the badge clear of the rounded corner and of
            // the connection pill sitting below it.
            .padding(7)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                pulseOpacity = 0.25
            }
        }
        .accessibilityLabel("Activity log")
        .accessibilityValue(vm.logProblemCount > 0 ? "\(vm.logProblemCount) problems" : "No problems")
    }

    private var activityBadgeLabel: String {
        vm.logProblemCount > 0 ? "activity \(min(vm.logProblemCount, 99))" : "activity"
    }

    private var connectionBadge: some View {
        Button {
            Task { await vm.testConnection() }
        } label: {
            HStack(spacing: 4) {
                if vm.connectionStatus == .connecting || vm.isDiagnosticRunning {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Circle()
                        .fill(connectionColor)
                        .frame(width: 7, height: 7)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(vm.connectionStatus == .connecting ? "Testing..." : vm.connectionStatus.rawValue)
                        .font(.caption2.bold())
                        .foregroundStyle(connectionColor)

                    // The check no longer runs on every visit, so the pill says
                    // when it last did. Without it a status from ten minutes ago
                    // is indistinguishable from one from ten seconds ago.
                    if let checked = vm.lastConnectionCheck, vm.connectionStatus != .connecting {
                        Text(checked, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(connectionColor.opacity(0.12))
            .clipShape(Capsule())
        }
        .sensoryFeedback(.impact(weight: .light), trigger: vm.connectionStatus.rawValue)
        .accessibilityLabel("Connection \(vm.connectionStatus.rawValue)")
        .accessibilityHint("Checks the connection again")
    }

    private var connectionColor: Color {
        switch vm.connectionStatus {
        case .connected: .green
        case .connecting: .orange
        case .disconnected: .secondary
        case .error: .red
        }
    }

    // MARK: - Needs re-test

    /// Cards a second opinion pulled back out of the dead pile.
    ///
    /// Its own section rather than a badge buried in the queue: these are the
    /// cards where two services disagree about the same number, and that is worth
    /// noticing on the front page rather than discovering three screens in.
    private var needsRetestSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                Text("Needs Re-test")
                    .font(.headline)
                Spacer()
                Text("\(vm.cardsNeedingRetest.count)")
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.12))
                    .clipShape(Capsule())
                    .foregroundStyle(.orange)
            }

            Text("PPSR failed \(vm.cardsNeedingRetest.count == 1 ? "this card" : "these cards"), but the bank accepted \(vm.cardsNeedingRetest.count == 1 ? "it" : "them"). \(vm.cardsNeedingRetest.count == 1 ? "It is" : "They are") back at the end of the queue for another report.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(vm.cardsNeedingRetest.prefix(Self.sectionPreviewLimit)) { card in
                NavigationLink(value: CardRoute(card.id)) {
                    CardRow(vm: vm, card: card, accentColor: .orange)
                }
                .buttonStyle(.plain)
            }

            if vm.cardsNeedingRetest.count > Self.sectionPreviewLimit {
                Button {
                    vm.showQueue = true
                } label: {
                    HStack(spacing: 4) {
                        Text("+ \(vm.cardsNeedingRetest.count - Self.sectionPreviewLimit) more")
                            .font(.caption.weight(.medium))
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
                    .contentShape(.rect)
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }

    // MARK: - Card sections

    private func cardSection(title: String, cards: [TestCard], color: Color, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(color)
                Text(title)
                    .font(.headline)
                Spacer()
                Text("\(cards.count)")
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.12))
                    .clipShape(Capsule())
                    .foregroundStyle(color)
            }

            // Only the first slice is rendered eagerly. These sections used to
            // build a row for every card on every redraw, which is what makes the
            // Dashboard crawl once the list runs into the hundreds.
            ForEach(cards.prefix(Self.sectionPreviewLimit)) { card in
                NavigationLink(value: CardRoute(card.id)) {
                    CardRow(vm: vm, card: card, accentColor: color)
                }
                .buttonStyle(.plain)
            }

            if cards.count > Self.sectionPreviewLimit {
                // Was a plain label that named the destination and then refused to
                // go there. The BIN and bank figures below it have opened the list
                // for a while now, so this reads as the one dead end on the screen.
                Button {
                    vm.openCardList()
                } label: {
                    HStack(spacing: 4) {
                        Text("+ \(cards.count - Self.sectionPreviewLimit) more")
                            .font(.caption.weight(.medium))
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(color)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
                    .contentShape(.rect)
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }

    private static let sectionPreviewLimit = 8

    private var deadCardsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "trash.fill")
                    .font(.subheadline)
                    .foregroundStyle(ConsoleTheme.danger)
                Text("Dead Cards")
                    .font(.headline)
                Spacer()
                Button {
                    vm.openDeadCardsList()
                } label: {
                    Text("\(vm.deadCards.count)")
                        .font(.system(.caption, design: .monospaced, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(ConsoleTheme.danger.opacity(0.12))
                        .clipShape(Capsule())
                        .foregroundStyle(ConsoleTheme.danger)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open dead cards in Cards tab")

                Button {
                    vm.purgeDeadCards()
                } label: {
                    Text("Purge All")
                        .font(.caption.bold())
                        .foregroundStyle(ConsoleTheme.danger)
                }
                .sensoryFeedback(.warning, trigger: vm.deadCards.count)
            }

            ForEach(vm.deadCards.prefix(Self.sectionPreviewLimit)) { card in
                NavigationLink(value: CardRoute(card.id)) {
                    CardRow(vm: vm, card: card, accentColor: .red)
                }
                .buttonStyle(.plain)
            }

            if vm.deadCards.count > Self.sectionPreviewLimit {
                Text("+ \(vm.deadCards.count - Self.sectionPreviewLimit) more")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 6)
            }
        }
    }

    // MARK: - Diagnostics

    private var connectionDiagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: vm.connectionStatus == .error ? "exclamationmark.triangle.fill" : "stethoscope")
                    .font(.title3)
                    .foregroundStyle(vm.connectionStatus == .error ? .red : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.connectionStatus == .error ? "Connection Issue Detected" : "Connection Diagnostics")
                        .font(.subheadline.bold())
                    if let health = vm.lastHealthCheck {
                        Text(health.detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if vm.isDiagnosticRunning {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if let report = vm.diagnosticReport {
                VStack(spacing: 6) {
                    ForEach(report.steps) { step in
                        HStack(spacing: 8) {
                            Image(systemName: stepIcon(step.status))
                                .font(.caption)
                                .foregroundStyle(stepColor(step.status))
                                .frame(width: 16)
                            Text(step.name)
                                .font(.system(.caption, design: .monospaced, weight: .semibold))
                                .frame(width: 110, alignment: .leading)
                            Text(step.detail)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Spacer()
                            if let ms = step.latencyMs {
                                Text("\(ms)ms")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }

                Text(report.recommendation)
                    .font(.caption)
                    .foregroundStyle(report.overallHealthy ? .green : .orange)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background((report.overallHealthy ? Color.green : Color.orange).opacity(0.08))
                    .clipShape(.rect(cornerRadius: 8))
            }

            HStack(spacing: 10) {
                Button {
                    Task { await vm.runFullDiagnostic() }
                } label: {
                    Label(vm.isDiagnosticRunning ? "Running..." : "Run Diagnostics", systemImage: "stethoscope")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.blue.opacity(0.12))
                        .foregroundStyle(.blue)
                        .clipShape(.rect(cornerRadius: 10))
                }
                .disabled(vm.isDiagnosticRunning)

                Button {
                    Task { await vm.testConnection() }
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.green.opacity(0.12))
                        .foregroundStyle(.green)
                        .clipShape(.rect(cornerRadius: 10))
                }
                .disabled(vm.connectionStatus == .connecting)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 14))
    }

    private func stepIcon(_ status: DiagnosticStep.StepStatus) -> String {
        switch status {
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .running: "arrow.triangle.2.circlepath"
        case .pending: "circle"
        }
    }

    private func stepColor(_ status: DiagnosticStep.StepStatus) -> Color {
        switch status {
        case .passed: .green
        case .failed: .red
        case .warning: .orange
        case .running: .blue
        case .pending: .secondary
        }
    }

    // MARK: - Nothing imported yet

    /// The whole screen on day one: the two things worth doing, and nothing else.
    ///
    /// This used to be an illustration and a sentence pointing at another tab,
    /// which is a screen that tells you what to do without letting you do it.
    private var firstRunState: some View {
        VStack(spacing: 18) {
            VStack(spacing: 12) {
                Image(systemName: "creditcard.trianglebadge.exclamationmark")
                    .font(.system(size: 42))
                    .foregroundStyle(ConsoleTheme.process)

                Text("No Cards Yet")
                    .font(.title3.bold())

                Text("Bring a list in and the queue, the run button and the numbers all appear here. Columns are matched for you, and you get to check them before anything is saved.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 26)
            .padding(.horizontal, 8)

            importRow

            Text("A file with more than \(ImportSizeScan.gateThreshold) cards asks how much of it you want first.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
    }
}

/// One settled verdict, for the recent results on the front page.
///
/// Deliberately not `CardRow`: that row is built for a list you are working
/// through, so it leads with the brand and the whole number. Here the question is
/// "what happened, and when", so the verdict leads and the number is supporting
/// detail. No result photo either — those stay on the card's own page, where there
/// is room to look at one properly.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct LiveTally: View {
    let value: Int
    let label: String
    let color: Color
    let icon: String

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2)
                Text("\(value)")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .contentTransition(.numericText())
            }
            .foregroundStyle(color)

            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(color.opacity(0.1))
        .clipShape(.rect(cornerRadius: 10))
    }
}

/// The mark on a card the payment service rescued from a PPSR fail.
///
/// Its own small view rather than a string, because it has to read the same on
/// every list it appears in — a card that is untested for this reason is not the
/// same as one that has simply never been tried, and the lists are where that
/// difference has to be visible.
struct RetestBadge: View {
    var body: some View {
        Text(RetestMark.badge)
            .font(.system(size: 9, weight: .bold))
            .tracking(0.4)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.16))
            .foregroundStyle(.orange)
            .clipShape(Capsule())
            .accessibilityLabel("Needs re-test — the payment service accepted this card")
    }
}

struct CardRow: View {
    let vm: AutomationViewModel
    let card: TestCard
    let accentColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                brandIcon

                VStack(alignment: .leading, spacing: 2) {
                    Text(card.brand.rawValue)
                        .font(.subheadline.bold())
                        .foregroundStyle(card.prestigeInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    Text(card.displayNumber)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(card.prestige == .none ? Color.secondary : CardPrestigePalette.lettering.opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Spacer(minLength: 6)

                if card.status == .testing {
                    ProgressView()
                        .tint(ConsoleTheme.process)
                } else {
                    CardActionButtons(vm: vm, card: card)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            FlowLayout(spacing: 8, lineSpacing: 4) {
                Text(card.formattedExpiry)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if card.needsRetest {
                    RetestBadge()
                }

                if !card.combinedTallyText.isEmpty {
                    Text(card.combinedTallyText)
                        .font(.caption2)
                        .foregroundStyle(card.combinedSuccessCount > 0 ? .green : .red)
                        .lineLimit(1)
                }

                BINIncompatibilityBadge(bin: card.binPrefix)

                if card.requeueCount > 0 {
                    Text("\(card.requeueCount) requeued")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if let last = card.lastTestedAt {
                    Text(CardAge.text(since: last))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                CardMoneyBadge(cardID: card.id, ledger: MoneyLedger.shared)
            }

            CardOutcomeBadgeRow(card: card, vm: vm)
        }
        .padding(12)
        .background {
            CardPrestigeRowBackground(prestige: card.prestige, cardID: card.id)
        }
        .clipShape(.rect(cornerRadius: 10))
    }

    private var brandIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(card.brand.color.opacity(0.12))
                .frame(width: 36, height: 36)
            Image(systemName: card.brand.iconName)
                .font(.subheadline.bold())
                .foregroundStyle(card.brand.color)
        }
    }
}
