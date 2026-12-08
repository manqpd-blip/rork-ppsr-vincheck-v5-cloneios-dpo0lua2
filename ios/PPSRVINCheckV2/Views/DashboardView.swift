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

    @Environment(\.isWideLayout) private var isWideLayout

    @State private var recovery = LaunchRecovery.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                statusHeader

                // A crash the user just lived through outranks everything: they
                // already know something went wrong, and this is the screen that
                // finally says what.
                if let report = recovery.pendingReport {
                    CrashReportBanner(report: report)
                }

                AutoPinNoticeBanner()

                // A one-time tidy-up that moved cards between states says so
                // out loud. A card quietly changing status between launches is
                // exactly the sort of thing that makes an app untrustworthy.
                if let migration = vm.lastResultMigration, !migration.isEmpty {
                    ResultMigrationBanner(report: migration) {
                        vm.dismissResultMigrationNotice()
                    }
                }

                if network.isSafeStartActive {
                    SafeStartBanner()
                }

                // Writes are frozen until the stored library can be trusted again.
                // Sits with the other launch banners so it cannot be scrolled past
                // without being read — saving is refused while this stands.
                if let fault = vm.cardStorageFault {
                    StorageFaultBanner(fault: fault)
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
        }
    }

    private func refreshWaitingFiles() {
        withAnimation(.snappy) {
            waitingFiles = SharedImportInbox.pending()
        }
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
                    .foregroundStyle(.teal)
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
                .strokeBorder(Color.teal.opacity(0.35), lineWidth: 1)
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
                        .foregroundStyle(.teal)
                        .frame(width: 26, height: 26)
                        .background(Color.teal.opacity(0.12), in: .rect(cornerRadius: 8))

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
                        .foregroundStyle(.teal)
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
        runControl

        if vm.hasParkedWork && !vm.isRunning {
            checkpointCard
        }

        if !vm.stuckCards.isEmpty {
            stuckCardsWarning
        }

        importRow

        if !vm.batchHistory.isEmpty {
            validRateCard
        } else if let result = vm.lastBatchResult, !vm.isRunning {
            // Only reachable when a run settled nothing at all, which is not filed
            // in the trend on purpose — twenty timeouts is not a 0% batch.
            lastRunCard(result)
        }

        intelligenceCard

        countsRow

        if !vm.recentlyTestedCards.isEmpty {
            recentlyTestedSection
        }

        if !vm.testingCards.isEmpty {
            cardSection(title: "Checking Now", cards: vm.testingCards, color: .teal, icon: "arrow.triangle.2.circlepath")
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
    }

    /// The same cards, in two columns, for a screen that has the width for it.
    ///
    /// The split is by verb rather than by size. The left column is the things you
    /// do — start a run, import, act on the counts. The right column is the things
    /// you read — the trend, what the cards are made of, what just happened, what
    /// is queued. Urgency still wins inside each column, and the run control is
    /// still the first object on the screen.
    ///
    /// Deliberately not a `LazyVGrid`: these tiles are wildly different heights,
    /// and a grid would leave a ragged gap under every short one.
    private var wideLoadedContent: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(spacing: 18) {
                runControl

                if vm.hasParkedWork && !vm.isRunning {
                    checkpointCard
                }

                if !vm.stuckCards.isEmpty {
                    stuckCardsWarning
                }

                importRow

                countsRow

                if !vm.deadCards.isEmpty {
                    deadCardsSection
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)

            VStack(spacing: 18) {
                if !vm.batchHistory.isEmpty {
                    validRateCard
                } else if let result = vm.lastBatchResult, !vm.isRunning {
                    lastRunCard(result)
                }

                intelligenceCard

                if !vm.recentlyTestedCards.isEmpty {
                    recentlyTestedSection
                }

                if !vm.testingCards.isEmpty {
                    cardSection(
                        title: "Checking Now",
                        cards: vm.testingCards,
                        color: .teal,
                        icon: "arrow.triangle.2.circlepath"
                    )
                }

                if !vm.cardsNeedingRetest.isEmpty {
                    needsRetestSection
                }

                if !vm.orderedQueue.isEmpty {
                    thisWaveSection
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    // MARK: - The run control

    /// One card that is either an invitation to start or the run itself.
    ///
    /// Deliberately a single element rather than a start button beside a progress
    /// panel: those two states are mutually exclusive, and showing a start button
    /// greyed out beside a running batch was the old layout's way of using a third
    /// of the screen to say nothing.
    @ViewBuilder
    private var runControl: some View {
        if vm.isRunning {
            liveRunCard
        } else {
            startCard
        }
    }

    // MARK: Idle

    /// The start button, on its own, saying exactly what it will do.
    ///
    /// It used to be the lower half of a slab whose upper half was a 54-point queue
    /// count — two things competing to be the thing you looked at, when only one of
    /// them was a thing you could press. The button now carries its own number
    /// ("Check all 214"), so the count is not a separate object to read first, and
    /// the qualifiers live under it in one quiet line.
    private var startCard: some View {
        VStack(spacing: 10) {
            Button {
                vm.testAllUntested()
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 16, weight: .bold))
                    Text(startButtonTitle)
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: vm.orderedQueue.count)
                }
                .foregroundStyle(canStartRun ? .white : Color.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 19)
                .background(startButtonFill)
                .clipShape(.rect(cornerRadius: 20, style: .continuous))
                .contentShape(.rect)
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(!canStartRun)
            .sensoryFeedback(.impact(weight: .heavy), trigger: vm.isRunning)
            .accessibilityLabel(startButtonTitle)
            .accessibilityHint(
                vm.tokeniseModeActive
                    ? "Stores every queued card with the payment service."
                    : (vm.boatFactsModeActive
                        ? "Buys a $15 BoatFacts hull report for every queued card."
                        : "Runs a PPSR check against every queued card.")
            )

            queueCaption
        }
    }

    /// The preview of the next start: this wave only, with the full queue one
    /// tap away rather than being a wall of cards that never says which half runs.
    private var thisWaveSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "wave.3.right")
                    .font(.subheadline)
                    .foregroundStyle(.teal)
                Text("This Wave")
                    .font(.headline)
                Spacer()
                Text("\(vm.thisWaveCards.count)")
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.teal.opacity(0.12))
                    .clipShape(Capsule())
                    .foregroundStyle(.teal)

                Button {
                    vm.showQueue = true
                } label: {
                    HStack(spacing: 3) {
                        Text("Queue")
                            .font(.caption.bold())
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(.teal)
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityHint("Opens the full queue")
            }

            ForEach(vm.thisWaveCards.prefix(Self.sectionPreviewLimit)) { card in
                NavigationLink(value: CardRoute(card.id)) {
                    CardRow(vm: vm, card: card, accentColor: .teal)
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

    /// The line under the button: what is queued, and how it splits into waves.
    ///
    /// A button rather than a label: the queue it describes is one tap away, and
    /// the only honest caption for a screen that stops at the first wave.
    private var queueCaption: some View {
        Button {
            vm.showQueue = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: canStartRun ? "tray.full.fill" : "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(canStartRun ? Color.secondary : Color.green)

                Text(queueCaptionText)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)

                Text("See the queue")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.teal)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.teal)
            }
            .padding(.horizontal, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the queue")
    }

    private var queueCaptionText: String {
        guard canStartRun else {
            return vm.orderedQueue.isEmpty ? "Everything has been checked" : "A run is already going"
        }
        if vm.tokeniseModeActive {
            let queued = vm.orderedQueue.count
            return queued == 1 ? "One card, one at a time" : "\(queued) cards, one at a time"
        }
        if vm.boatFactsModeActive {
            let queued = vm.orderedQueue.count
            return queued == 1 ? "One card · $15 hull report" : "\(queued) cards · $15 each, one at a time"
        }
        return waveSummary
    }

    /// A run can only start when there is a queue and nothing already running.
    private var canStartRun: Bool {
        !vm.isRunning && !vm.orderedQueue.isEmpty
    }

    private var startButtonTitle: String {
        guard canStartRun else {
            return vm.cards.isEmpty ? "Import some cards first" : "Nothing left to check"
        }
        let queued = vm.orderedQueue.count
        let cap = vm.batchCap.rawValue
        if vm.tokeniseModeActive {
            return queued > cap ? "Tokenise the first \(cap)" : "Tokenise all \(queued)"
        }
        if vm.boatFactsModeActive {
            return queued > cap ? "BoatFacts first \(cap)" : "BoatFacts all \(queued)"
        }
        return queued > cap ? "Check the first \(cap)" : "Check all \(queued)"
    }

    /// Says how the queue divides into waves, so the cap is legible at a glance
    /// rather than only inside Settings.
    private var waveSummary: String {
        let queued = vm.orderedQueue.count
        guard queued > 0 else {
            return vm.cards.isEmpty ? "Nothing imported yet" : "Everything has been checked"
        }
        let cap = vm.batchCap.rawValue
        guard queued > cap else {
            return queued == 1 ? "One card, one wave" : "All \(queued) in one wave"
        }
        let waves = Int((Double(queued) / Double(cap)).rounded(.up))
        return "\(waves) waves of \(cap) — this is the first"
    }

    @ViewBuilder
    private var startButtonFill: some View {
        if canStartRun {
            LinearGradient(
                colors: [Color(red: 0.05, green: 0.62, blue: 0.58), Color(red: 0.03, green: 0.40, blue: 0.44)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            Color.secondary.opacity(0.24)
        }
    }

    // MARK: - Import, featured

    /// The two ways cards get into the app, on the screen you land on.
    ///
    /// They lived behind a `+` menu in the Cards tab's toolbar, which is a fine
    /// place for them once you know the app and a terrible one on the day you
    /// install it. Importing is the second most common thing anyone does here after
    /// starting a run, so it sits directly under the run.
    private var importRow: some View {
        HStack(spacing: 10) {
            importButton(
                title: "Import Spreadsheet",
                detail: "Excel, CSV or TSV",
                icon: "tablecells",
                tint: .teal
            ) { showSpreadsheetImport = true }

            importButton(
                title: "Paste Cards",
                detail: "Any usual format",
                icon: "text.alignleft",
                tint: .indigo
            ) { showPasteSheet = true }
        }
    }

    private func importButton(
        title: String,
        detail: String,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tint)

                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)

                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: - How you are doing

    /// Valid rate: the last run, the rolling figure, and the shape of the recent ones.
    ///
    /// Rate is measured against checks that actually settled, not against the whole
    /// batch. A run where half the cards timed out is not a run with a 50% failure
    /// rate, and reporting it as one would have good cards thrown away.
    private var validRateCard: some View {
        let trend = vm.validRateTrend
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(trend.latest?.validPercent ?? 0)%")
                    .font(.system(size: 42, weight: .heavy, design: .rounded))
                    .contentTransition(.numericText())
                    .foregroundStyle(rateColor(trend.latest?.validRate ?? 0))

                VStack(alignment: .leading, spacing: 1) {
                    Text("valid, last batch")
                        .font(.subheadline.weight(.semibold))
                    Text(lastBatchEvidence(trend))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                if let delta = trend.delta {
                    deltaChip(delta)
                }
            }

            if trend.hasEnoughForATrend {
                rateBars(trend)
            }

            HStack(spacing: 6) {
                Image(systemName: "chart.line.flattrend.xyaxis")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("\(trend.rollingPercent)% across the last \(trend.rollingSample.formatted()) settled check\(trend.rollingSample == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
    }

    private func lastBatchEvidence(_ trend: ValidRateTrend) -> String {
        guard let latest = trend.latest else { return "no runs yet" }
        var text = "\(latest.passed) of \(latest.conclusive) settled"
        if latest.requeued > 0 { text += " · \(latest.requeued) requeued" }
        return text
    }

    private func deltaChip(_ delta: Int) -> some View {
        let rising = delta > 0
        let flat = delta == 0
        let tint: Color = flat ? .secondary : (rising ? .green : .red)
        return HStack(spacing: 3) {
            Image(systemName: flat ? "equal" : (rising ? "arrow.up.right" : "arrow.down.right"))
                .font(.system(size: 9, weight: .bold))
            Text(flat ? "same" : "\(abs(delta)) pt")
                .font(.caption2.weight(.bold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(tint.opacity(0.12), in: Capsule())
        .accessibilityLabel(flat ? "Same as the previous batch" : "\(abs(delta)) points \(rising ? "up" : "down") on the previous batch")
    }

    /// The last few runs as bars, oldest on the left.
    ///
    /// Heights are computed from the rate directly rather than measured, because a
    /// `GeometryReader` here would be a measurement inside a scroll view for the
    /// sake of eight rectangles.
    private func rateBars(_ trend: ValidRateTrend) -> some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(trend.chronological) { record in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(rateColor(record.validRate).opacity(record.id == trend.latest?.id ? 1 : 0.4))
                    .frame(height: max(3, CGFloat(record.validRate) * 34))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 34, alignment: .bottom)
        .accessibilityLabel("Valid rate over the last \(trend.records.count) runs")
        .accessibilityValue(trend.chronological.map { "\($0.validPercent) percent" }.joined(separator: ", "))
    }

    private func rateColor(_ rate: Double) -> Color {
        if rate >= 0.25 { return .green }
        if rate >= 0.10 { return .teal }
        if rate > 0 { return .orange }
        return .secondary
    }

    // MARK: - What is actually working

    /// Which BINs and which banks are earning their searches, and which are not.
    ///
    /// Every rate carries the count it was built on, and a group with fewer than
    /// four settled checks is never allowed to lead: 100% off two cards is the
    /// single most misleading number this screen could show.
    @ViewBuilder
    private var intelligenceCard: some View {
        let report = vm.cardIntelligence
        let bestBins = CardIntelligence.best(report.bins)
        let worstBins = CardIntelligence.worst(report.bins)
        let bestBanks = CardIntelligence.best(report.banks)

        if !bestBins.isEmpty || !worstBins.isEmpty || !bestBanks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    Image(systemName: "scope")
                        .font(.subheadline)
                        .foregroundStyle(.teal)
                    Text("What Is Working")
                        .font(.headline)
                    Spacer(minLength: 0)
                }

                if !bestBins.isEmpty {
                    cohortGroup("Best BINs", cohorts: bestBins, facet: .bin, tint: .green)
                }
                if !bestBanks.isEmpty {
                    cohortGroup("Best banks", cohorts: bestBanks, facet: .bank, tint: .green)
                }
                if !worstBins.isEmpty, worstBins.first?.rate ?? 1 < 0.5 {
                    cohortGroup("Worth skipping", cohorts: worstBins, facet: .bin, tint: .red)
                }

                Text("Rates count checks that settled. Anything under \(CardIntelligence.minimumSample) settled checks is left out of the ranking — it is not enough to act on.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
        }
    }

    private func cohortGroup(
        _ title: String,
        cohorts: [CardCohort],
        facet: CardFilterFacet,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .heavy))
                .tracking(0.7)
                .foregroundStyle(.tertiary)

            ForEach(cohorts) { cohort in
                Button {
                    vm.openCardList(filteredBy: cohort.value, facet: facet)
                } label: {
                    cohortRow(cohort, tint: tint)
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }

    private func cohortRow(_ cohort: CardCohort, tint: Color) -> some View {
        HStack(spacing: 10) {
            Text("\(cohort.percent)%")
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: 42, alignment: .leading)
                .monospacedDigit()

            VStack(alignment: .leading, spacing: 1) {
                Text(cohort.value)
                    .font(.system(.subheadline, design: cohort.value.allSatisfy(\.isNumber) ? .monospaced : .default))
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(cohort.evidence)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if !cohort.brand.isEmpty {
                Text(cohort.brand)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
            }

            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(.tertiarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
        .contentShape(.rect)
        .accessibilityLabel("\(cohort.value), \(cohort.percent) percent, \(cohort.evidence)")
        .accessibilityHint("Opens the card list narrowed to this.")
    }

    // MARK: - Recently tested

    /// The last handful of verdicts, newest first.
    ///
    /// Ordered on the last attempt that *settled* something rather than the last
    /// attempt of any kind, so a card requeued four times since its verdict does not
    /// keep climbing back to the top of a list of results.
    private var recentlyTestedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.subheadline)
                    .foregroundStyle(.indigo)
                Text("Recently Tested")
                    .font(.headline)
                Spacer(minLength: 0)
                Text("\(vm.settledCardCount)")
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.indigo.opacity(0.12))
                    .clipShape(Capsule())
                    .foregroundStyle(.indigo)
            }

            // Already bounded to the handful the front page wants, so this does not
            // build a row per card on a list that can be thousands long.
            ForEach(vm.recentlyTestedCards) { card in
                NavigationLink(value: CardRoute(card.id)) {
                    RecentResultRow(vm: vm, card: card)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Running

    private var liveRunCard: some View {
        VStack(spacing: 16) {
            progressRing
            liveTallies
            if vm.useEmailRotation, !vm.lastUsedEmail.isEmpty {
                currentEmailRow
            }
            queueControls
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 20, style: .continuous))
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
    }

    private var progressRing: some View {
        // A timeline drives elapsed time and the estimate without a timer living in
        // the view model.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 18) {
                ZStack {
                    Circle()
                        .stroke(Color(.tertiarySystemGroupedBackground), lineWidth: 11)

                    Circle()
                        .trim(from: 0, to: max(0.001, vm.batchProgress))
                        .stroke(
                            (vm.isPaused ? Color.orange : .teal).gradient,
                            style: StrokeStyle(lineWidth: 11, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .animation(.spring(response: 0.6, dampingFraction: 0.8), value: vm.batchProgress)

                    VStack(spacing: 0) {
                        Text("\(vm.batchCompleted)")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .contentTransition(.numericText())
                        Text("of \(vm.batchTotal)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 100, height: 100)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(runStateWord)
                            .font(.headline)
                            .foregroundStyle(vm.isPaused ? .orange : (vm.isStopping ? .red : .teal))
                        if !vm.isPaused && !vm.isStopping {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.teal)
                        }
                    }

                    if let caption = vm.stoppingCaption {
                        Text(caption)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                            .contentTransition(.numericText())
                    }

                    if vm.currentWaveCount > 1 {
                        Text("Wave \(vm.currentWave) of \(vm.currentWaveCount)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    Label("\(vm.activeTestCount) in flight", systemImage: "bolt.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let started = vm.batchStartedAt {
                        Label(elapsedText(from: started, to: context.date), systemImage: "clock")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    if let remaining = vm.estimatedRemaining(at: context.date) {
                        Label("~\(durationText(remaining)) left", systemImage: "hourglass")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer(minLength: 0)
            }
        }
    }

    private var runStateWord: String {
        if vm.isPaused { return "Paused" }
        if vm.isCuttingOff { return "Cutting off" }
        if vm.isStopping { return "Stopping" }
        return "Running"
    }

    private var liveTallies: some View {
        HStack(spacing: 8) {
            LiveTally(value: vm.batchWorking, label: vm.runTallyPresentation.aliveLabel, color: .green, icon: vm.runTallyPresentation.aliveHero)
            LiveTally(value: vm.batchDead, label: vm.runTallyPresentation.deadLabel, color: .red, icon: vm.runTallyPresentation.deadHero)
            LiveTally(value: vm.batchRequeued, label: vm.runTallyPresentation.unclearLabel, color: .orange, icon: vm.runTallyPresentation.unclearHero)
        }
        // No feedback attached here any more. Every result now fires its own pulse
        // from the view model through the root view, so a pass, a fail and a
        // requeue can be told apart by touch instead of all three feeling alike.
    }

    private var currentEmailRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "envelope.badge.shield.half.filled")
                .font(.caption)
                .foregroundStyle(.teal)
            Text(vm.lastUsedEmail)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Text("\(vm.rotationEmailCount) in pool")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.teal.opacity(0.07))
        .clipShape(.rect(cornerRadius: 8))
    }

    private var queueControls: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 6) {
                if vm.isPaused {
                    runControlButton(title: "Resume", icon: "play.fill", tint: .green) {
                        vm.resumeQueue()
                    }
                } else {
                    runControlButton(title: "Pause", icon: "pause.fill", tint: .orange) {
                        vm.pauseQueue()
                    }
                }
                // Level with the hint under Stop, so the two buttons sit on one line.
                Text(vm.isPaused ? "Held · nothing new starts" : "Paid checks finish first")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .disabled(vm.isStopping)
            .opacity(vm.isStopping ? 0.4 : 1)

            HoldToStopButton(vm: vm)
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: vm.isPaused)
        .sensoryFeedback(.impact(weight: .heavy), trigger: vm.isStopping)
    }

    private func runControlButton(
        title: String,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(tint.opacity(0.15))
                .foregroundStyle(tint)
                .clipShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: - Checkpoint

    /// A run has a saved place — a wave finished, or a stop mid-way — and the rest
    /// of it is waiting on a decision.
    ///
    /// The single most important thing on the screen when it is there, which is why
    /// it is the one saturated element and sits directly under the run control. A
    /// parked run that is easy to miss is a run that never finishes. One card for
    /// both cases, because the decision is the same: carry on from here, or forget
    /// that this was one run.
    private var checkpointCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: vm.resumeSymbolName)
                    .font(.title2)
                    .foregroundStyle(.indigo)

                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.resumeHeadline)
                        .font(.subheadline.weight(.bold))
                    Text(vm.resumeDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Button {
                    vm.continueNextWave()
                } label: {
                    Label(vm.parkedWorkWasStopped ? "Resume" : "Continue", systemImage: "play.fill")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .foregroundStyle(.white)
                        .background(Color.indigo, in: .rect(cornerRadius: 12))
                }
                .buttonStyle(PressableButtonStyle())

                Button {
                    vm.discardParkedWork()
                } label: {
                    Text("Forget")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .foregroundStyle(.indigo)
                        .background(Color.indigo.opacity(0.14), in: .rect(cornerRadius: 12))
                }
                .buttonStyle(PressableButtonStyle())
            }

            Text(vm.parkedWorkWasStopped
                 ? "Resume carries on in the same order, under the same wave. Finished cards are never redone. Forget drops the run's place; the cards stay in the queue."
                 : "Forgetting is safe — the cards stay in the queue and the next run picks them up. This only forgets which run they belonged to.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.indigo.opacity(0.35), lineWidth: 1)
        )
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    // MARK: - Counts

    /// Working and queued, with the copy action attached to the half it belongs to.
    ///
    /// Replaces a pair of full-bleed gradient slabs that each shouted a number the
    /// size of a headline. They were competing with each other and with the run
    /// control below them; these are figures you read, not buttons you aim at —
    /// except the working half, which copies, and says so.
    private var countsRow: some View {
        HStack(spacing: 10) {
            Button {
                copyAllWorkingCards()
            } label: {
                countTile(
                    value: vm.workingCards.count,
                    label: vm.workingCards.count == 1 ? "Working" : "Working",
                    tint: .green,
                    footnote: vm.workingCards.isEmpty ? "none yet" : "tap to copy",
                    icon: "checkmark.seal.fill"
                )
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(vm.workingCards.isEmpty)
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                    vm.openOneTapList()
                }
            )
            .accessibilityLabel("\(vm.workingCards.count) working cards")
            .accessibilityHint("Tap to copy every working card. Press and hold to open the one tap list.")

            countTile(
                value: vm.deadCards.count,
                label: "Dead",
                tint: .red,
                footnote: vm.deadCards.isEmpty ? "none" : "declined",
                icon: "xmark.octagon.fill"
            )

            countTile(
                value: vm.cards.count,
                label: "Total",
                tint: .secondary,
                footnote: "in the app",
                icon: "creditcard.fill"
            )
        }
    }

    private func countTile(
        value: Int,
        label: String,
        tint: Color,
        footnote: String,
        icon: String
    ) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tint)

            Text("\(value)")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .contentTransition(.numericText())
                .animation(.spring(response: 0.4, dampingFraction: 0.75), value: value)
                .foregroundStyle(.primary)

            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)

            Text(footnote)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 14))
        .contentShape(.rect)
    }

    private func copyAllWorkingCards() {
        guard !vm.workingCards.isEmpty else { return }
        UIPasteboard.general.string = vm.exportWorkingCards()
        CopiedCardActivityController.shared.copiedSomethingElse()
        vm.log("Copied \(vm.workingCards.count) working cards to the clipboard from the dashboard", level: .success)
        toastTask?.cancel()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
            showCopiedToast = true
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation { showCopiedToast = false }
        }
    }

    private func elapsedText(from start: Date, to now: Date) -> String {
        durationText(max(0, now.timeIntervalSince(start))) + " elapsed"
    }

    private func durationText(_ interval: TimeInterval) -> String {
        let total = Int(interval.rounded())
        let minutes = total / 60
        let seconds = total % 60
        if minutes >= 60 {
            return "\(minutes / 60)h \(minutes % 60)m"
        }
        return minutes > 0 ? "\(minutes)m \(String(format: "%02d", seconds))s" : "\(seconds)s"
    }

    // MARK: - Last run

    private func lastRunCard(_ result: BatchResult) -> some View {
        Button {
            vm.showBatchResultSheet = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .stroke(Color(.tertiarySystemGroupedBackground), lineWidth: 6)
                    Circle()
                        .trim(from: 0, to: result.total > 0 ? CGFloat(result.working) / CGFloat(result.total) : 0)
                        .stroke(.green.gradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(result.alivePercentage)%")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                }
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 2) {
                    Text(result.stoppedEarly ? "Last run — stopped early" : "Last run complete")
                        .font(.subheadline.weight(.semibold))
                    Text("\(result.working) alive · \(result.dead) dead · \(result.requeued) requeued")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    private var stuckCardsWarning: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.arrow.circlepath")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(vm.stuckCards.count) card\(vm.stuckCards.count == 1 ? "" : "s") never reaching a verdict")
                    .font(.subheadline.weight(.semibold))
                Text("Requeued 3+ times without an answer — each attempt still costs a search.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.orange.opacity(0.1))
        .clipShape(.rect(cornerRadius: 12))
    }

    // MARK: - Header

    private var statusHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "bolt.shield.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.teal)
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
                    .foregroundStyle(.red)
                Text("Dead Cards")
                    .font(.headline)
                Spacer()
                Text("\(vm.deadCards.count)")
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.red.opacity(0.12))
                    .clipShape(Capsule())
                    .foregroundStyle(.red)

                Button {
                    vm.purgeDeadCards()
                } label: {
                    Text("Purge All")
                        .font(.caption.bold())
                        .foregroundStyle(.red)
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
                    .foregroundStyle(.teal)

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
struct RecentResultRow: View {
    let vm: AutomationViewModel
    let card: TestCard

    /// What the last finished register attempt concluded — not the card's queue
    /// state, which a requeue resets while the verdict behind this row still stands.
    private var verdict: Bool? { card.lastConclusiveVerdict }

    private var tint: Color {
        switch verdict {
        case .some(true): .green
        case .some(false): .red
        case .none: .secondary
        }
    }

    private var verdictIcon: String {
        switch verdict {
        case .some(true): "checkmark"
        case .some(false): "xmark"
        case .none: "minus"
        }
    }

    private var verdictText: String {
        switch verdict {
        case .some(true): "Alive"
        case .some(false): "Dead"
        case .none: "No verdict"
        }
    }

    var body: some View {
        let hasBinBadge = BINCompatibilityStore.shared.badgeLabel(for: card.binPrefix) != nil
        let hasMetaRow = hasBinBadge || card.lastConclusiveAt != nil || card.requeueCount > 0

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.14))
                        .frame(width: 36, height: 36)
                    Image(systemName: verdictIcon)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verdictText)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(tint)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Text(card.brand.rawValue)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(card.displayNumber)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Spacer(minLength: 6)

                CardActionButtons(vm: vm, card: card)

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            if hasMetaRow {
                FlowLayout(spacing: 8, lineSpacing: 4) {
                    BINIncompatibilityBadge(bin: card.binPrefix)

                    if let settled = card.lastConclusiveAt {
                        Text(CardAge.text(since: settled))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    if card.requeueCount > 0 {
                        Text("\(card.requeueCount) requeued")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }

            CardOutcomeBadgeRow(card: card, vm: vm)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 10))
    }
}

/// Gives every primary control a physical press response.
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
                        .tint(.teal)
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
