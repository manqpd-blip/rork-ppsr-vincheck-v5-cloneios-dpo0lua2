import SwiftUI

nonisolated enum AppTab: String, Sendable {
    case dashboard, savedCards, workingCards, sessions, settings
}

/// Everything whose change should trigger a settings save.
///
/// Watching one value instead of chaining eight separate `onChange` modifiers on
/// the `TabView` keeps the root expression small enough for the type-checker.
nonisolated private struct SettingsSnapshot: Equatable, Sendable {
    let email: String
    let concurrency: Int
    let debugMode: Bool
    let appearance: String
    let emailRotation: Bool
    let screenshotCropRect: CGRect
    let timeout: TimeInterval
    let testsAfterImport: Bool
    let excludeJCB: Bool
    let excludeDiscover: Bool
    let purgeVerifiedDead: Bool
    let freshSessionPerReport: Bool
    let liveActivityEnabled: Bool
    let batchCap: BatchCap
    let stallPolicy: StallPolicy
    let screenReaderPolicy: ScreenReaderPolicy
    let tokeniseModeEnabled: Bool
    let doubleCheckFailedWithTokenise: Bool
    let doubleCheckTiming: DoubleCheckTiming
    let wayAmount: Int
    let wayLiveViewEnabled: Bool
    let boatFactsCheckEnabled: Bool
    let boatFactsHeadless: Bool
    let payBaseURL: String
    let payCustomerCode: String
}

struct ContentView: View {
    /// Injected from `RootGateView` via `.environment(AppContainer.shared)`.
    @Environment(AppContainer.self) private var container
    /// Automation graph owned by the container — refreshed on unlock after lock.
    private var vm: AutomationViewModel { container.automation }
    @State private var selectedTab: AppTab
    @State private var isDropTargeted: Bool = false
    /// Held rather than read through the singleton at the point of use, so the
    /// root actually observes a page arriving mid-payment.
    @State private var handoff = WayPersonHandoff.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        var initial: AppTab = .dashboard
        #if DEBUG && targetEnvironment(simulator)
        if let tab = ScreenshotMode.initialTab {
            initial = tab
        }
        #endif
        _selectedTab = State(initialValue: initial)
    }

    private var isScreenshotScenario: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ScreenshotMode.isAppStoreScenario {
            return true
        }
        #endif
        return false
    }

    private var settingsSnapshot: SettingsSnapshot {
        SettingsSnapshot(
            email: vm.testEmail,
            concurrency: vm.maxConcurrency,
            debugMode: vm.debugMode,
            appearance: vm.appearanceMode.rawValue,
            emailRotation: vm.useEmailRotation,
            screenshotCropRect: vm.screenshotCropRect,
            timeout: vm.testTimeout,
            testsAfterImport: vm.startsTestingAfterImport,
            excludeJCB: vm.excludeJCB,
            excludeDiscover: vm.excludeDiscover,
            purgeVerifiedDead: vm.autoPurgeVerifiedDead,
            freshSessionPerReport: vm.freshSessionPerReport,
            liveActivityEnabled: vm.liveActivityEnabled,
            batchCap: vm.batchCap,
            stallPolicy: vm.stallPolicy,
            screenReaderPolicy: vm.screenReaderPolicy,
            tokeniseModeEnabled: vm.tokeniseModeEnabled,
            doubleCheckFailedWithTokenise: vm.doubleCheckFailedWithTokenise,
            doubleCheckTiming: vm.doubleCheckTiming,
            wayAmount: vm.wayAmount.rawValue,
            wayLiveViewEnabled: vm.wayLiveViewEnabled,
            boatFactsCheckEnabled: vm.boatFactsCheckEnabled,
            boatFactsHeadless: vm.boatFactsHeadless,
            payBaseURL: vm.payBaseURL,
            payCustomerCode: vm.payCustomerCode
        )
    }

    var body: some View {
        @Bindable var vm = container.automation
        chrome
            .modifier(RootCovers(vm: vm, selectedTab: $selectedTab, handoff: handoff))
            .exitCountryWarning(vm: vm)
            .ppsrBanWarning(vm: vm)
    }

    /// Tabs, overlays, and lifecycle — kept off the sheet/alert chain so the
    /// type-checker can finish an archive. A single expression covering all of
    /// that plus every cover used to fail with "unable to type-check this
    /// expression in reasonable time".
    private var chrome: some View {
        RootTabView(vm: vm, selectedTab: $selectedTab)
            .readsWideLayout()
            .tint(ConsoleTheme.process)
            .preferredColorScheme(vm.appearanceMode.colorScheme)
            // Hardware-keyboard commands, live on every tab.
            .background(RootShortcuts(vm: vm, selectedTab: $selectedTab))
            // A spreadsheet dropped anywhere on the app opens the import wizard on
            // it. Accepted at the root rather than on the cards screen so it works
            // wherever the user happens to be — dragging a file into an app is a
            // gesture about the app, not about the page that happens to be showing.
            .dropDestination(for: DroppedImportFile.self) { drops, _ in
                guard let drop = drops.first else { return false }
                return vm.adoptDroppedImport(drop)
            } isTargeted: { targeted in
                withAnimation(.snappy) { isDropTargeted = targeted }
            }
            .overlay {
                if isDropTargeted {
                    DropTargetOverlay()
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            // The live run pill follows a run onto every tab except the dashboard
            // (which already shows the full run controls) and Sessions (which is
            // the session list, not a place a run needs to follow you around).
            .overlay(alignment: .bottomTrailing) {
                if vm.isRunning, selectedTab != .dashboard, selectedTab != .sessions {
                    LiveRunPillView(vm: vm)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 62)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: vm.isRunning)
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: selectedTab)
            // Attached at the root rather than on the dashboard so a run can be
            // followed by touch from any tab — which is the point of it, since the
            // usual reason to feel a result rather than watch it is that you are
            // looking at something else.
            .sensoryFeedback(trigger: vm.lastPulse) { _, pulse in
                pulse?.feedback
            }
            // Cold starts are the usual reason a first press feels sluggish, so the
            // recognition stack is loaded here rather than on whichever screen
            // check happens to be first. Detached and low priority: this must never
            // delay the UI appearing.
            .task(priority: .utility) {
                guard !isScreenshotScenario else { return }
                ScreenCheckActivityController.shared.clearOrphans()
                // A demo pill is meant to clear itself after a few seconds; one
                // left behind by a kill mid-demo would otherwise sit on the Lock
                // Screen reporting figures that were never real.
                NotchStyleDemoController.shared.clearOrphans()
                await CardScreenReader.prewarm()
            }
            // A control that launches the app cannot hand it a URL the way the Lock
            // Screen pill can, so it leaves its destination in the App Group instead.
            // Checked on first appearance as well as on every return to the
            // foreground: a cold launch from a control has no `.active` transition to
            // ride in on, and without this the control would open the app and
            // apparently do nothing.
            .task {
                guard !isScreenshotScenario else { return }
                openPendingDestination()
                // A cold launch has no `.active` transition to ride in on, so
                // the opening warning is asked for here as well as below.
                vm.checkExitCountryOnForeground()
            }
            .onChange(of: settingsSnapshot) { _, _ in
                guard !isScreenshotScenario else { return }
                vm.persistSettings()
            }
            .onChange(of: vm.cards.count) { _, _ in
                guard !isScreenshotScenario else { return }
                vm.persistCards()
            }
            // A BIN or bank tapped on the front page opens the card list narrowed to
            // it. The list itself picks the filter up; this only gets the user to the
            // tab it lives on.
            .onChange(of: vm.pendingCardFilter) { _, pending in
                guard pending != nil else { return }
                selectedTab = .savedCards
            }
            .onChange(of: vm.pendingStatusFilter) { _, pending in
                guard pending != nil else { return }
                selectedTab = .savedCards
            }
            .onChange(of: vm.pendingWorkingSegment) { _, pending in
                guard pending != nil else { return }
                selectedTab = .workingCards
            }
            .onChange(of: vm.pendingTab) { _, tab in
                guard let tab else { return }
                selectedTab = tab
                vm.pendingTab = nil
            }
            // Backgrounding used to freeze every WebView mid-run, so on return
            // every in-flight check was already past its limit and requeued.
            .onChange(of: scenePhase) { _, phase in
                handleScenePhase(phase)
            }
            .onOpenURL(perform: handleOpenURL)
    }

    /// Takes whatever a one-press action left behind and goes there.
    ///
    /// `take()` reads and clears in one step, so a destination is never opened twice
    /// — which matters here because this is called from two places on purpose.
    private func openPendingDestination() {
        guard let destination = NotchPendingDestination.take() else { return }
        if destination == NotchPendingDestination.oneTapList {
            vm.openOneTapList()
        }
    }

    /// Backgrounding used to freeze every WebView mid-run, so on return every
    /// in-flight check was already past its limit and requeued.
    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            vm.handleEnteringBackground()
            // The moving notch fits are driven by this process pushing a frame
            // at a time. A backgrounded app cannot, so the driver is stopped
            // rather than left to fail quietly in a loop.
            CopiedCardActivityController.shared.onBackground()
        case .active:
            handleBecameActive()
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    private func handleBecameActive() {
        guard !isScreenshotScenario else { return }
        vm.handleReturningToForeground()
        container.network.handleBecameActive()
        openPendingDestination()
        // The usual reason to leave this app is to go and change the VPN, so
        // coming back is exactly when the exit is worth asking about again.
        vm.checkExitCountryOnForeground()
        // Coming back from the Mullvad app is the moment the gate is asked
        // again: the user may have just connected, and the chip should say so
        // without a manual Recheck.
        Task { await container.network.refreshGate() }
        // A copied card cannot be trusted after a spell away: its five-minute
        // timer does not run on schedule while the app is suspended, and the
        // user may have copied something else in another app entirely.
        Task { await CopiedCardActivityController.shared.onForeground() }
        // A pill raised while the app was closed — Action Button, Control
        // Centre, Siri — was given the best look that process could read,
        // which may have been the defaults. Every pill is checked against the
        // real look now and corrected if it differs.
        NotchStyleRefresh.reconcile()
    }

    /// A tap on the run pill or the home screen widget lands here.
    private func handleOpenURL(_ url: URL) {
        if RunDeepLink.isOneTapList(url) {
            // The standby pill is about the cards, not the run, so it opens the
            // list itself rather than dropping the user on a tab to find it.
            vm.openOneTapList()
            return
        }
        guard RunDeepLink.isActiveRun(url) || RunDeepLink.isLastRun(url) else { return }
        selectedTab = .dashboard
    }

}

/// The global live watch: the PayWay page, photographed every second, in a
/// sheet that can be raised from any tab.
private struct WayLiveWatchSheet: View {
    @Bindable var vm: AutomationViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "eye")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.teal)
                Text("Live Payment Page")
                    .font(.headline)
                Spacer(minLength: 0)
                Button("Hide") {
                    vm.wayLiveWatchMinimised = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(ConsoleTheme.process)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            WayWatchView(vm: vm)
                .padding(.horizontal, 16)
                .padding(.top, 4)

            Spacer(minLength: 0)
        }
        .presentationDetents([.medium, .large])
    }
}

/// The global live watch for a BoatFacts run: the hull-report page,
/// photographed every second, in a sheet that can be raised from any tab.
private struct BoatFactsLiveWatchSheet: View {
    @Bindable var vm: AutomationViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sailboat.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.teal)
                Text("Live BoatFacts Page")
                    .font(.headline)
                Spacer(minLength: 0)
                Button("Hide") {
                    vm.boatFactsLiveWatchMinimised = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(ConsoleTheme.process)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            BoatFactsWatchView(vm: vm)
                .padding(.horizontal, 16)
                .padding(.top, 4)

            Spacer(minLength: 0)
        }
        .presentationDetents([.medium, .large])
    }
}

/// Sheets and alerts that used to live on the root expression.
///
/// Split out so the type-checker can finish an archive. They still present
/// from the root — a payment hand-off can happen from any tab.
///
/// Presentation flags still drive the covers during migration; `presentationRouter`
/// tracks the exclusive destination so `openOneTapList()` can clear competing
/// result sheets before raising the list (see `AutomationViewModel.openOneTapList`).
private struct RootCovers: ViewModifier {
    @Bindable var vm: AutomationViewModel
    @Binding var selectedTab: AppTab
    let handoff: WayPersonHandoff

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: oneTapListPresented) {
                oneTapListCover
            }
            .sheet(isPresented: queuePresented) {
                queueSheet
            }
            .sheet(isPresented: connectionPresented) {
                ConnectionSheetView()
            }
            .sheet(isPresented: batchResultPresented) {
                batchResultSheet
            }
            .sheet(isPresented: tokenisationResultPresented) {
                tokenisationSummarySheet
            }
            .sheet(isPresented: wayResultPresented) {
                wayResultSheet
            }
            // The live PayWay page, popped up wherever the user happens to
            // be the moment the page is fully loaded. Look-only: the sheet
            // photographs the page exactly the way the old bar-mounted watch
            // did. Dismissing it — even by swiping down — minimises it for
            // the rest of the run; the run-mode bar's chip brings it back.
            .sheet(isPresented: Binding(
                get: { vm.isWayRun && vm.isWayLivePageReady && !vm.wayLiveWatchMinimised },
                set: { if !$0 { vm.wayLiveWatchMinimised = true } }
            )) {
                WayLiveWatchSheet(vm: vm)
            }
            // The live BoatFacts page, the same way: popped up wherever the
            // user happens to be the moment the report form is fully drawn —
            // but only when the run is headful. A headless run is the user
            // having said they do not want to watch, so nothing pops up.
            .sheet(isPresented: Binding(
                get: {
                    vm.isBoatFactsRun && vm.isBoatFactsLivePageReady
                        && !vm.boatFactsLiveWatchMinimised && !vm.boatFactsHeadless
                },
                set: { if !$0 { vm.boatFactsLiveWatchMinimised = true } }
            )) {
                BoatFactsLiveWatchSheet(vm: vm)
            }
            .sheet(item: Binding(
                get: { handoff.request },
                set: { if $0 == nil { handoff.cancel() } }
            )) { request in
                WayPersonHandoffSheet(
                    request: request,
                    handoff: handoff,
                    onContinue: { handoff.goAhead() },
                    onCancel: { handoff.cancel() }
                )
            }
            .sheet(item: $vm.droppedImport) { file in
                SpreadsheetImportView(
                    vm: vm,
                    isPresented: Binding(
                        get: { vm.droppedImport != nil },
                        set: { if !$0 { vm.droppedImport = nil } }
                    ),
                    sharedFile: file
                )
            }
            .alert("Resume Interrupted Run?", isPresented: $vm.showResumePrompt) {
                Button("Resume") { vm.resumeInterruptedRun() }
                Button("Not Now", role: .cancel) { vm.dismissResumePrompt() }
            } message: {
                Text(resumeMessage)
            }
            .alert("Unusual Failures Detected", isPresented: $vm.showUnusualFailureAlert) {
                Button("Stop Now", role: .destructive) {
                    vm.stopQueueNow()
                    vm.consecutiveUnusualFailures = 0
                }
                Button("Keep Going", role: .cancel) {
                    vm.consecutiveUnusualFailures = 0
                }
            } message: {
                Text("Several checks in a row returned something the app could not read.\n\n\(vm.unusualFailureMessage)\n\nStop the run now, or keep going?")
            }
            .alert("Route Is Blocked", isPresented: $vm.showNetworkBlockAlert) {
                Button("Open Connection") {
                    vm.present(.connection)
                }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text("\(vm.networkBlockMessage)\n\nNothing is sent until the route is ready.")
            }
    }

    /// Keeps the presentation flag and `presentationRouter` in step.
    private func coverBinding(
        flag: ReferenceWritableKeyPath<AutomationViewModel, Bool>,
        destination: PresentationRouter.Destination
    ) -> Binding<Bool> {
        Binding(
            get: { vm[keyPath: flag] },
            set: { presented in
                vm[keyPath: flag] = presented
                if presented {
                    vm.presentationRouter.open(destination)
                } else if vm.presentationRouter.active == destination {
                    vm.presentationRouter.dismiss()
                }
            }
        )
    }

    private var oneTapListPresented: Binding<Bool> {
        coverBinding(flag: \.showOneTapList, destination: .oneTapList)
    }

    private var queuePresented: Binding<Bool> {
        coverBinding(flag: \.showQueue, destination: .queue)
    }

    private var connectionPresented: Binding<Bool> {
        coverBinding(flag: \.showConnectionSheet, destination: .connection)
    }

    private var batchResultPresented: Binding<Bool> {
        coverBinding(flag: \.showBatchResultSheet, destination: .batchResult)
    }

    private var tokenisationResultPresented: Binding<Bool> {
        coverBinding(flag: \.showTokenisationResultSheet, destination: .tokenisationResult)
    }

    private var wayResultPresented: Binding<Bool> {
        coverBinding(flag: \.showWayResultSheet, destination: .wayResult)
    }

    private var oneTapListCover: some View {
        NavigationStack {
            OneTapListView(vm: vm, onDone: {
                oneTapListPresented.wrappedValue = false
            })
        }
        .tint(ConsoleTheme.process)
        .preferredColorScheme(vm.appearanceMode.colorScheme)
    }

    private var queueSheet: some View {
        NavigationStack {
            QueueView(vm: vm)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { queuePresented.wrappedValue = false }
                    }
                }
                .navigationDestination(for: CardRoute.self) { route in
                    if let card = vm.cards.first(where: { $0.id == route.cardId }) {
                        CardDetailView(card: card, vm: vm)
                    } else {
                        MissingCardView()
                    }
                }
        }
        .tint(ConsoleTheme.process)
        .preferredColorScheme(vm.appearanceMode.colorScheme)
    }

    @ViewBuilder
    private var batchResultSheet: some View {
        if let result = vm.lastBatchResult {
            BatchResultSheet(
                result: result,
                previous: vm.previousBatchResult,
                vm: vm,
                onViewFailures: {
                    vm.pendingStatusFilter = .dead
                    selectedTab = .savedCards
                }
            )
        }
    }

    @ViewBuilder
    private var tokenisationSummarySheet: some View {
        if let summary = vm.lastTokenisationSummary {
            TokenisationSummarySheet(summary: summary, vm: vm)
        }
    }

    @ViewBuilder
    private var wayResultSheet: some View {
        if let summary = vm.lastWaySummary {
            WayRunSummarySheet(summary: summary, vm: vm)
        }
    }

    private var resumeMessage: String {
        let count = vm.interruptedCardCount
        let subject = count == 1 ? "card was" : "cards were"
        let pronoun = count == 1 ? "It has" : "They have"
        let place = vm.hasParkedWork
            ? " Resume picks the run up where it stopped, in the same order."
            : ""
        return "\(count) \(subject) still being tested when the app last closed. \(pronoun) been put back in the queue.\(place)"
    }
}

private struct RootTabView: View {
    let vm: AutomationViewModel
    @Binding var selectedTab: AppTab

    @Environment(\.isWideLayout) private var isWideLayout

    var body: some View {
        TabView(selection: $selectedTab) {
            // Icon only on a phone. The word is carried on the image instead of the
            // tab item so VoiceOver still announces the tab by name — an unlabelled
            // tab that is also silent is not a simplification, it is a hole. A
            // sidebar row has room for the word, so on iPad it gets one.
            Tab(value: AppTab.dashboard) {
                CardRoutingStack(vm: vm) {
                    DashboardView(vm: vm)
                }
            } label: {
                if isWideLayout {
                    Label("Dashboard", systemImage: "bolt.shield.fill")
                } else {
                    Image(systemName: "bolt.shield.fill")
                        .accessibilityLabel("Dashboard")
                }
            }
            // Counts belong beside a sidebar row, which the plan asked for. They
            // do not belong on a phone tab bar, where a permanent red badge
            // carrying the queue size would be a change to a screen that was not
            // asked to change. A zero badge draws nothing, so this is the switch.
            .badge(isWideLayout ? vm.orderedQueue.count : 0)

            Tab("Cards", systemImage: "creditcard.fill", value: AppTab.savedCards) {
                CardDetailSplit(vm: vm, isWide: isWideLayout) {
                    SavedCardsView(vm: vm)
                }
            }

            Tab("Working", systemImage: "checkmark.shield.fill", value: AppTab.workingCards) {
                CardDetailSplit(vm: vm, isWide: isWideLayout) {
                    WorkingCardsView(vm: vm)
                }
            }
            .badge(isWideLayout ? vm.workingCards.count : 0)

            Tab("Sessions", systemImage: "rectangle.stack", value: AppTab.sessions) {
                NavigationStack {
                    SessionMonitorView(vm: vm)
                }
            }
            .badge(isWideLayout ? (vm.activeTestCount + (vm.isWayRun || vm.isTokenisationRun ? 1 : 0)) : 0)

            // Activity used to hold a tab slot of its own, which pushed Settings out
            // to sixth. It is a log you open when something looks wrong rather than a
            // destination, so it lives inside Settings now — plus a micro shortcut in
            // the corner of the dashboard.
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack {
                    SettingsView(vm: vm)
                }
            }
        }
        // A phone keeps its tab bar. An iPad gets a sidebar it can collapse back to
        // a tab strip, which is what the system offers and what an iPad user
        // already knows how to use.
        .modifier(SidebarOnWideLayout(isWide: isWideLayout))
    }
}

/// Applies the sidebar tab style only where there is width for it.
private struct SidebarOnWideLayout: ViewModifier {
    let isWide: Bool

    func body(content: Content) -> some View {
        if isWide {
            content.tabViewStyle(.sidebarAdaptable)
        } else {
            content
        }
    }
}

/// The card list beside the card it opens.
///
/// On a wide layout the list is the leading column and the card fills the trailing
/// one, so choosing a card no longer replaces the list. The rows are unchanged:
/// SwiftUI resolves a `NavigationLink` in a leading column against the
/// `navigationDestination` of a stack in a later column, so the same link works
/// both ways. Anything narrower falls straight through to the phone's stack.
private struct CardDetailSplit<Content: View>: View {
    let vm: AutomationViewModel
    let isWide: Bool
    @ViewBuilder let content: Content

    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    /// The detail column's stack, owned here so the keyboard can drive it.
    @State private var detailPath: [CardRoute] = []

    /// What the list is showing, in its order, published up by the list itself.
    @State private var visibleOrder: [String] = []

    var body: some View {
        if isWide {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                NavigationStack {
                    content
                }
                .navigationSplitViewColumnWidth(min: 340, ideal: 400, max: 520)
            } detail: {
                NavigationStack(path: $detailPath) {
                    NoCardChosenView()
                        .navigationDestination(for: CardRoute.self) { route in
                            CardDestination(vm: vm, route: route)
                        }
                }
            }
            .navigationSplitViewStyle(.balanced)
            .onPreferenceChange(VisibleCardOrderKey.self) { order in
                Task { @MainActor in visibleOrder = order }
            }
            .background(cardStepShortcuts)
        } else {
            CardRoutingStack(vm: vm) {
                content
            }
        }
    }

    /// Walk the list from the keyboard without leaving the detail pane.
    ///
    /// Command is deliberate rather than bare arrow keys: this screen has a
    /// search field, and a plain Down that sometimes moves the selection and
    /// sometimes moves the text cursor is worse than no shortcut at all.
    private var cardStepShortcuts: some View {
        ZStack {
            Button("Next Card") { step(by: 1) }
                .keyboardShortcut(.downArrow, modifiers: .command)
            Button("Previous Card") { step(by: -1) }
                .keyboardShortcut(.upArrow, modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0.0001)
        .accessibilityHidden(true)
    }

    /// Moves to the neighbouring card in the order the list is actually showing.
    private func step(by delta: Int) {
        guard let next = ListStep.next(
            from: detailPath.last?.cardId,
            in: visibleOrder,
            delta: delta
        ) else { return }
        detailPath = [CardRoute(next)]
    }
}

/// The empty trailing column, before a card has been chosen.
private struct NoCardChosenView: View {
    var body: some View {
        ContentUnavailableView(
            "No Card Chosen",
            systemImage: "creditcard",
            description: Text("Pick a card on the left to see everything about it here.")
        )
        .navigationTitle("Card")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Resolves a route to its card, or says plainly that it has gone.
private struct CardDestination: View {
    let vm: AutomationViewModel
    let route: CardRoute

    var body: some View {
        if let card = vm.cards.first(where: { $0.id == route.cardId }) {
            CardDetailView(card: card, vm: vm)
        } else {
            MissingCardView()
        }
    }
}

/// Shown over everything while a file is held above the app.
private struct DropTargetOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "tablecells.badge.ellipsis")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.teal)
                    .symbolEffect(.bounce, options: .repeating)
                Text("Drop to Import")
                    .font(.title3.bold())
                Text("Spreadsheets and text lists of cards")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(32)
            .background(.regularMaterial, in: .rect(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.teal.opacity(0.6), style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
            )
        }
    }
}

/// The three card-bearing tabs shared an identical routing block.
///
/// The path is held here explicitly rather than left to the stack's own private
/// state. It costs one property and buys certainty: a press becomes a value
/// appended to an array, which either happens or does not, instead of an
/// implicit resolution that can be quietly consumed by something else on screen.
private struct CardRoutingStack<Content: View>: View {
    let vm: AutomationViewModel
    let content: Content

    @State private var path: [CardRoute]

    init(vm: AutomationViewModel, @ViewBuilder content: () -> Content) {
        self.vm = vm
        self.content = content()
        var initialPath: [CardRoute] = []
        #if DEBUG && targetEnvironment(simulator)
        if let route = ScreenshotMode.initialCardRoute {
            initialPath = [route]
        }
        #endif
        _path = State(initialValue: initialPath)
    }

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationDestination(for: CardRoute.self) { route in
                    // Always returns a view. A destination builder that returns
                    // nothing pushes an empty screen, and an empty push is
                    // indistinguishable from the press having missed — the worst
                    // way for this to fail, because it blames the user's thumb.
                    if let card = vm.cards.first(where: { $0.id == route.cardId }) {
                        CardDetailView(card: card, vm: vm)
                    } else {
                        MissingCardView()
                    }
                }
        }
    }
}

/// Shown when a card page is opened just after the card itself went away.
///
/// Reachable in one real situation: a purge or a delete lands between the press
/// and the push. Rare, but silent failure here would look exactly like the bug
/// this screen exists to rule out.
private struct MissingCardView: View {
    var body: some View {
        ContentUnavailableView(
            "Card Is No Longer Here",
            systemImage: "creditcard.trianglebadge.exclamationmark",
            description: Text("It was deleted or purged while this page was opening.")
        )
        .navigationTitle("Card")
        .navigationBarTitleDisplayMode(.inline)
    }
}
