import SwiftUI

/// Command-center run control: start / live progress / checkpoint / import.
struct DashboardRunControl: View {
    @Bindable var vm: AutomationViewModel
    @Binding var showSpreadsheetImport: Bool
    @Binding var showPasteSheet: Bool

    var body: some View {
        runControl

        // Mode + PayWay amount on the Start face so Dashboard matches Working /
        // OneTap and cannot silently start the wrong register.
        if !vm.isRunning {
            RunModeBar(vm: vm, isCompact: true)
                .padding(.horizontal, 4)
        }

        if let suggestion = vm.vpnSuggestionMessage, !vm.isRunning {
            vpnSuggestionCard(suggestion)
        }

        if vm.hasParkedWork && !vm.isRunning {
            checkpointCard
        }

        if !vm.stuckCards.isEmpty {
            stuckCardsWarning
        }

        importRow
    }

    private func vpnSuggestionCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Australian VPN", systemImage: "network")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ConsoleTheme.routeFallback)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button {
                    NetworkController.shared.openMullvadApp()
                } label: {
                    Text("Open Mullvad")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(ConsoleTheme.routePreferred)
                Button("Dismiss") {
                    vm.vpnSuggestionMessage = nil
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ConsoleTheme.routeFallback.opacity(0.12), in: .rect(cornerRadius: 14, style: .continuous))
        .onAppear { vm.refreshVPNSuggestion() }
    }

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
    private var queueCaption: some View {
        Button {
            vm.showQueue = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: canStartRun ? "tray.full.fill" : "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(canStartRun ? Color.secondary : ConsoleTheme.success)

                Text(queueCaptionText)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)

                Text("See the queue")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ConsoleTheme.process)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(ConsoleTheme.process)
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
            let lanes = max(1, min(vm.maxConcurrency, BoatFactsRunner.maxLanes))
            if queued == 1 {
                return "One card · $15 hull report · own session"
            }
            return lanes == 1
                ? "\(queued) cards · $15 each · one session at a time"
                : "\(queued) cards · $15 each · up to \(lanes) sessions at once"
        }
        return waveSummary
    }

    /// A run can only start when there is a queue and nothing already running.
    private var canStartRun: Bool {
        !vm.isBusyRunning && !vm.orderedQueue.isEmpty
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
            ConsoleTheme.processGradient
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
                tint: ConsoleTheme.process
            ) { showSpreadsheetImport = true }

            importButton(
                title: "Paste Cards",
                detail: "Any usual format",
                icon: "text.alignleft",
                tint: ConsoleTheme.process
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
                            (vm.isPaused ? ConsoleTheme.warning : ConsoleTheme.process).gradient,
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
                            .foregroundStyle(vm.isPaused ? ConsoleTheme.warning : (vm.isStopping ? ConsoleTheme.danger : ConsoleTheme.process))
                        if !vm.isPaused && !vm.isStopping {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(ConsoleTheme.process)
                        }
                    }

                    if let caption = vm.stoppingCaption {
                        Text(caption)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ConsoleTheme.danger)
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
            LiveTally(value: vm.batchWorking, label: vm.runTallyPresentation.aliveLabel, color: ConsoleTheme.success, icon: vm.runTallyPresentation.aliveHero)
            LiveTally(value: vm.batchDead, label: vm.runTallyPresentation.deadLabel, color: ConsoleTheme.danger, icon: vm.runTallyPresentation.deadHero)
            LiveTally(value: vm.batchRequeued, label: vm.runTallyPresentation.unclearLabel, color: ConsoleTheme.warning, icon: vm.runTallyPresentation.unclearHero)
        }
        // No feedback attached here any more. Every result now fires its own pulse
        // from the view model through the root view, so a pass, a fail and a
        // requeue can be told apart by touch instead of all three feeling alike.
    }

    private var currentEmailRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "envelope.badge.shield.half.filled")
                .font(.caption)
                .foregroundStyle(ConsoleTheme.process)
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
        .background(ConsoleTheme.process.opacity(0.07))
        .clipShape(.rect(cornerRadius: 8))
    }

    private var queueControls: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 6) {
                if vm.isPaused {
                    runControlButton(title: "Resume", icon: "play.fill", tint: ConsoleTheme.success) {
                        vm.resumeQueue()
                    }
                } else {
                    runControlButton(title: "Pause", icon: "pause.fill", tint: ConsoleTheme.warning) {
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
                    .foregroundStyle(ConsoleTheme.process)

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
                        .background(ConsoleTheme.process, in: .rect(cornerRadius: 12))
                }
                .buttonStyle(PressableButtonStyle())

                Button {
                    vm.discardParkedWork()
                } label: {
                    Text("Forget")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .foregroundStyle(ConsoleTheme.process)
                        .background(ConsoleTheme.process.opacity(0.14), in: .rect(cornerRadius: 12))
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
                .stroke(ConsoleTheme.process.opacity(0.35), lineWidth: 1)
        )
        .transition(.opacity.combined(with: .move(edge: .top)))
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

    private var stuckCardsWarning: some View {
        HStack(spacing: 10) {
                Image(systemName: "exclamationmark.arrow.circlepath")
                .font(.title3)
                .foregroundStyle(ConsoleTheme.warning)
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
        .background(ConsoleTheme.warning.opacity(0.1))
        .clipShape(.rect(cornerRadius: 12))
    }


}
