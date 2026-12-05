import SwiftUI

struct SettingsView: View {
    @Bindable var vm: AutomationViewModel
    @State private var network = NetworkController.shared
    @State private var showEmailImport: Bool = false
    @State private var emailCSVText: String = ""

    @State private var cropX: String = ""
    @State private var cropY: String = ""
    @State private var cropW: String = ""
    @State private var cropH: String = ""
    @State private var showCropEditor: Bool = false
    @State private var showDuplicateConfirmation: Bool = false
    @State private var showRemovedCards: Bool = false
    @State private var showTokenisePurgeConfirmation: Bool = false
    @State private var isCheckingUnclearMoney: Bool = false

    @State private var showLookupKeyEditor: Bool = false
    @State private var lookupKeyDraft: String = ""
    @State private var lookupKeyValue: String = ""
    @State private var cachedRangeCount: Int = 0
    @State private var zoom = PageZoomSettings.shared
    @State private var identity = BrowserIdentitySettings.shared
    @State private var protection = TrackingProtectionSettings.shared
    @State private var recovery = LaunchRecovery.shared
    @State private var didCopyCrashReports: Bool = false

    /// The tokenisation login, prefilled with the sandbox values and written
    /// to the Keychain the moment any of them is edited.
    @State private var payAlias: String = PayAdvantageStore.alias
    @State private var payUsername: String = PayAdvantageStore.username
    @State private var payPassword: String = PayAdvantageStore.password

    /// The same shared flag the root view watches, so clearing it here swaps the
    /// whole app back to the cover screen.
    @AppStorage(AppLockState.storageKey, store: AppLockState.store)
    private var isUnlocked: Bool = false

    var body: some View {
        List {
            cardSections
            runSections
            deviceSections
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Settings")
        .sheet(isPresented: $showEmailImport) {
            emailImportSheet
        }
        .sheet(isPresented: $showCropEditor) {
            cropEditorSheet
        }
        .sheet(isPresented: $showLookupKeyEditor) {
            lookupKeySheet
        }
        .sheet(isPresented: $showRemovedCards) {
            RemovedCardsView(vm: vm)
        }
        .task {
            lookupKeyValue = BINAPIKeyStore.display()
            cachedRangeCount = await BINLookupService.shared.cachedRangeCount()
        }
        // Says how many will go before it removes anything: a card carries its own
        // test history, so a mis-tap here throws away paid results.
        .confirmationDialog(
            "Remove \(vm.duplicateCardCount) duplicate card\(vm.duplicateCardCount == 1 ? "" : "s")?",
            isPresented: $showDuplicateConfirmation,
            titleVisibility: .visible
        ) {
            Button("Remove \(vm.duplicateCardCount)", role: .destructive) {
                vm.removeDuplicateCards()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("One copy of each number is kept — the one with the most completed tests. The others are deleted along with their history.")
        }
        // Says what survives as well as what goes: the thing people fear here is
        // losing the record of money that actually moved.
        .confirmationDialog(
            "Delete all tokenise history?",
            isPresented: $showTokenisePurgeConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Everything", role: .destructive) {
                vm.purgeTokenisationHistory()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes every recorded tokenisation, the stored-card code on each card, and the tokenise rows in your permanent card history. Those cards go back to Untested and must be stored again before they can be charged. Your money history — charges, holds, captures and releases — is kept.")
        }
    }

    /// Settings are gathered into three groups rather than listed one by one.
    ///
    /// Fifteen siblings in a single builder is a parameter pack fifteen wide, and
    /// type-checking one of those costs far more than three of five. The order on
    /// screen is unchanged.
    @ViewBuilder
    private var cardSections: some View {
        connectionSection
        activitySection
        batchSection
        duplicatesSection
        importCleanupSection
        lookupSection
    }

    @ViewBuilder
    private var runSections: some View {
        automationSection
        tokenisationSection
        screenReaderSection
        timeoutSection
        stuckCardSection
        stealthSection
        emailSection
        screenshotSection
        debugSection
    }

    @ViewBuilder
    private var deviceSections: some View {
        appearanceSection
        iCloudSection
        concurrencySection
        endpointSection
        crashReportSection
        aboutSection
        lockSection
    }

    /// Puts the app back behind the register cover screen.
    ///
    /// Last section on the page on purpose. It is also what makes unlocking once
    /// safe rather than pointless: without a way back, the cover would be seen a
    /// single time on first launch and the real app would sit in the open from then
    /// on, for anyone who happened to open it.
    ///
    /// No confirmation step. Someone reaching for this is usually reaching for it in
    /// a hurry, and the cost of a mis-tap is retyping one word.
    private var lockSection: some View {
        Section {
            Button {
                relock()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                    Text("Hide This App")
                        .foregroundStyle(.primary)
                }
            }
        } footer: {
            Text("Returns to the vehicle register screen and takes down the widget, the quick actions and any Lock Screen pill. Enter the unlock word to come back. Nothing is deleted.")
        }
    }

    private func relock() {
        // Surfaces first, flag second. Done the other way round, the root view would
        // swap to the cover screen while a pill was still up behind it.
        Task {
            await AppLockService.silenceEverySurface()
            isUnlocked = false
        }
    }

    /// The activity log, which used to hold a tab slot of its own.
    ///
    /// First row in Settings rather than buried below the toggles: it is the one
    /// place that explains a failed run, so it has to be the first thing found
    /// when something looks wrong.
    private var activitySection: some View {
        Section {
            NavigationLink {
                ConsoleView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Activity")
                            .font(.body)
                        Text("Connection checks, retries, imports and run summaries")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if vm.logProblemCount > 0 {
                        Text("\(vm.logProblemCount)")
                            .font(.system(.caption2, design: .rounded, weight: .heavy))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.orange, in: Capsule())
                    }
                }
            }
        } header: {
            Text("Activity")
        }
    }

    /// What the Card History row says under its title.
    ///
    /// Read from the ledger rather than from the card list, because the whole
    /// point of that screen is the cards the list no longer has.
    private var historyDetail: String {
        let summary = CardLedger.shared.summary
        guard !summary.isEmpty else {
            return "Every verdict, kept for good — nothing recorded yet"
        }
        guard summary.failed > 0 else {
            return "\(summary.total) card\(summary.total == 1 ? "" : "s") recorded for good"
        }
        return "\(summary.total) recorded • \(summary.failed) failed, left out of future imports"
    }

    /// The three import rules, all on unless turned off.
    ///
    /// Grouped under the duplicates rather than in the Automation section:
    /// these are about which cards ever land in the app, not about how a run
    /// behaves once they have.
    private var importCleanupSection: some View {
        Section {
            Toggle(isOn: $vm.excludeJCB) {
                HStack(spacing: 10) {
                    Image(systemName: "j.circle.fill")
                        .foregroundStyle(.pink)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Exclude JCB")
                            .font(.body)
                        Text("JCB cards are left out of every import")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.pink)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.excludeJCB)

            Toggle(isOn: $vm.excludeDiscover) {
                HStack(spacing: 10) {
                    Image(systemName: "d.circle.fill")
                        .foregroundStyle(.indigo)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Exclude Discover")
                            .font(.body)
                        Text("Discover cards are left out of every import")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.indigo)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.excludeDiscover)

            Toggle(isOn: $vm.autoPurgeVerifiedDead) {
                HStack(spacing: 10) {
                    Image(systemName: "camera.viewfinder")
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Remove Verified Fails")
                            .font(.body)
                        Text(vm.doubleCheckFailedWithTokenise
                             ? "Moves certified dead cards to Removed once both registers and the bank agree"
                             : "Moves a dead card to Removed once its result screenshot confirms the fail")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.red)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.autoPurgeVerifiedDead)

            NavigationLink {
                BINCompatibilityManagementView(vm: vm)
            } label: {
                let binCount = BINCompatibilityStore.shared.allIncompatibleBINs.count
                HStack(spacing: 10) {
                    Image(systemName: "creditcard.trianglebadge.exclamationmark")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BIN Compatibility")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text(binCount == 0
                             ? "No BINs marked incompatible with PPSR or BoatFacts"
                             : "\(binCount) remembered 6-digit BIN rule\(binCount == 1 ? "" : "s")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .pointerHighlight(.highlight)

            Button {
                showRemovedCards = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Removed Cards")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text(vm.removedCards.isEmpty
                             ? "Nothing removed"
                             : "\(vm.removedCards.count) card\(vm.removedCards.count == 1 ? "" : "s") you can put back")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .pointerHighlight(.highlight)

            NavigationLink {
                CardHistoryView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Card History")
                            .font(.body)
                        Text(historyDetail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .pointerHighlight(.highlight)
        } header: {
            Text("Import And Cleanup")
        } footer: {
            Text("All on by default. Expired cards are always left out of imports and moved to Removed on launch — a paid search on them has a known answer. With Remove Verified Fails on, cards confirmed dead (either across both registers and tokenise when double-check is on, or via a verified fail screenshot when double-check is off) move to Removed; turn it off to keep dead cards in your Dead list. Working cards are never touched, and everything in Removed can be restored.")
        }
    }

    private var stealthSection: some View {
        Section {
            Picker(selection: $zoom.choice) {
                ForEach(PageZoomChoice.allCases) { choice in
                    Text(choice.label).tag(choice)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "textformat.size")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Page Zoom")
                            .font(.body)
                        Text("How large the form renders. Auto-fit is the default.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            NavigationLink {
                BrowserIdentityPickerView(identity: identity)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "globe")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Browser Identity")
                            .font(.body)
                        Text(identity.shortLabel)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(identity.markedSelection.device?.form.label ?? "This device")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Toggle(isOn: $identity.autoRotate) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-Rotate Identity")
                            .font(.body)
                        Text(identity.autoRotate
                             ? "Next report sends \(identity.markedSelection.device?.displayName ?? "this device")"
                             : "Locked to \(identity.peekIdentity().label)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.teal)
            .sensoryFeedback(.selection, trigger: identity.autoRotate)

            Picker(selection: $protection.level) {
                ForEach(TrackingProtectionLevel.allCases) { level in
                    Text(level.displayName).tag(level)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tracking Protection")
                            .font(.body)
                        Text(protection.level.summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .sensoryFeedback(.selection, trigger: protection.level)

            Toggle(isOn: $vm.freshSessionPerReport) {
                HStack(spacing: 10) {
                    Image(systemName: "bolt.shield")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Fresh Session Every Report")
                            .font(.body)
                        Text("Each report runs in its own browser, destroyed at its end")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.teal)
            .sensoryFeedback(.selection, trigger: vm.freshSessionPerReport)
            .onChange(of: vm.freshSessionPerReport) { _, isOn in
                vm.persistSettings()
                vm.log(
                    isOn
                        ? "Fresh session every report on — nothing carries over between reports"
                        : "Fresh session every report off — lanes reset and reuse within a run",
                    level: .info
                )
            }
        } header: {
            Text("Browser")
        } footer: {
            Text("Page zoom only changes how large the form renders. Browser identity changes the User-Agent header only — the engine is still WebKit, and the screen is still this phone. This iPhone leaves the header alone. With auto-rotate on, every report takes the next named identity and tapping one only moves the starting point; This iPhone and Custom stay out of the rotation. Tracking protection uses WebKit's own privacy tools and blocker lists — Maximum also strips referrers and blocks third-party storage, which can break some pages. Fresh session destroys each report's browser the moment its report finishes, so nothing carries over between reports.")
        }
    }

    /// The one place in Settings that talks about the route — and it only
    /// points at the sheet, rather than duplicating its controls here.
    private var connectionSection: some View {
        Section {
            Button {
                vm.showConnectionSheet = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Connection")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text(network.chipText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        } header: {
            Text("Route")
        } footer: {
            Text("One route for everything the app sends — the browser, lookups, diagnostics and uploads. Direct, Encrypted DNS, SOCKS5 or Mullvad.")
        }
    }

    private var automationSection: some View {
        Section {
            // The master switch, named as one at last. It was labelled "Run Pill"
            // and switching it off took the copied card and the standby list down
            // with it — a switch doing three things under the name of one of them.
            Toggle(isOn: $vm.liveActivityEnabled) {
                HStack(spacing: 10) {
                    Image(systemName: "platter.filled.top.iphone")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(DeviceLayout.isPad ? "Lock Screen Pills" : "Notch And Lock Screen Pills")
                            .font(.body)
                        // An iPad has no Dynamic Island, but it does have Lock
                        // Screen Live Activities — so the feature stays and only
                        // the promise changes.
                        Text(DeviceLayout.isPad
                             ? "The master switch for everything this app puts on your Lock Screen"
                             : "The master switch for everything this app puts on the notch")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.teal)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.liveActivityEnabled)

            if vm.liveActivityEnabled {
                // Four pills, four switches. Every one of these was already stored,
                // already read on each draw, and had no way of being changed.
                pillToggle(
                    title: "Run Progress",
                    detail: "How far through a batch run you are, card by card",
                    icon: "chart.bar.fill",
                    isOn: $vm.notchPreferences.runPillEnabled
                )

                pillToggle(
                    title: "One-Press Check",
                    detail: "The progress and verdict of a single screen check",
                    icon: "bolt.badge.clock.fill",
                    isOn: $vm.notchPreferences.screenCheckPillEnabled
                )

                pillToggle(
                    title: "Standby List",
                    detail: "A standing count of the cards that have passed",
                    icon: "creditcard.fill",
                    isOn: $vm.notchPreferences.standbyPillEnabled
                )
            }

            // Everything below is about the Dynamic Island, which no iPad has.
            // Hidden rather than dimmed: a disabled row for hardware that does
            // not exist is a permanent unanswered question.
            if vm.liveActivityEnabled, !DeviceLayout.isPad {
                NavigationLink {
                    NotchStylePickerView(vm: vm)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "paintpalette.fill")
                            .foregroundStyle(.teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Notch Style")
                                .font(.body)
                            Text("How the pills are drawn — preview each one at full size")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(vm.notchStyle.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $vm.notchPreferences.copiedCardPillEnabled) {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.on.clipboard.fill")
                            .foregroundStyle(.teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Copied Card On The Notch")
                                .font(.body)
                            Text("Copy one card and it shows in full for five minutes")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .tint(.teal)
                .sensoryFeedback(.impact(weight: .light), trigger: vm.notchPreferences.copiedCardPillEnabled)

                if vm.notchPreferences.copiedCardPillEnabled {
                    NavigationLink {
                        NotchCardFitPickerView(preferences: $vm.notchPreferences)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: vm.notchPreferences.cardFit.icon)
                                .foregroundStyle(.teal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("How It Fits The Notch")
                                    .font(.body)
                                // Counted rather than typed. This line promised
                                // eighteen looks for three releases after there
                                // were twenty-one of them.
                                Text("\(NotchCardFit.allCases.count) looks, four effects to layer on them, and a size you set")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(notchCombinationLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if vm.liveActivityEnabled {
                NavigationLink {
                    NotchPillDetailView(preferences: $vm.notchPreferences)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "slider.horizontal.below.rectangle")
                            .foregroundStyle(.teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("What The Pills Show")
                                .font(.body)
                            Text("The clock, the tallies, the newest card, and how long a finished pill stays up")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(vm.notchPreferences.linger.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Whether the pills are actually following the settings above. Shown
            // even with Live Activities off, because "off" is one of the answers
            // worth being able to see in one place.
            PillHealthRow(vm: vm)

            // The Action Button is iPhone-only hardware, and the whole
            // walkthrough is instructions for pressing it.
            if !DeviceLayout.isPad {
                NavigationLink {
                    ActionButtonSetupView()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "bolt.badge.clock.fill")
                            .foregroundStyle(.indigo)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("One-Press Screen Check")
                                .font(.body)
                            Text("Read a card off any screen and check it without opening the app")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("Automation")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("A submit is pressed again only when the app can prove the first press started nothing — no navigation, no page change, no answer. If that proof is unavailable, the card goes back to the queue untouched rather than risking a duplicate paid search.")
                Text("Concurrency is a ceiling, not a target. Measured suggestion for this device: \(vm.concurrencyRecommendation) concurrent check\(vm.concurrencyRecommendation == 1 ? "" : "s").")
                Text("The pill only updates while the app is open — iOS does not allow otherwise. Leave the app mid-run and it freezes at the last count and offers to resume, rather than pretending to still be working.")
                if DeviceLayout.isPad {
                    Text("Dynamic Island styling, the notch fits and the Action Button walkthrough are not shown here because this iPad has none of that hardware. Lock Screen progress works exactly as it does on iPhone.")
                }
                if vm.notchPreferences.copiedCardPillEnabled, !DeviceLayout.isPad {
                    Text("The copied card shows its full number, expiry and security code on every surface, including the Lock Screen — so it can be read and typed without unlocking the phone. It clears itself after five minutes. Bulk exports never raise it, and copying anything else takes it down.")
                }
            }
        }
    }

    /// The tokenisation mode: the master switch, the login it runs under,
    /// and the results it produces.
    ///
    /// Sits beside Automation rather than buried in it, because this is not a
    /// refinement of a run — it is a different meaning for every card action.
    private var tokenisationSection: some View {
        Section {
            Toggle(isOn: $vm.doubleCheckFailedWithTokenise) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Confirm Verdicts With Tokenise")
                            .font(.body)
                        Text("Confirms PPSR, BoatFacts and declined PayWay verdicts at $0 before they settle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.orange)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.doubleCheckFailedWithTokenise)
            .onChange(of: vm.doubleCheckFailedWithTokenise) { _, isOn in
                vm.log(
                    isOn
                        ? "Tokenise confirmation on — verdicts are confirmed with the payment service at $0"
                        : "Tokenise confirmation off — verdicts stand on their own, and standalone Tokenise mode is available",
                    level: .info
                )
            }

            if vm.doubleCheckFailedWithTokenise {
                doubleCheckTimingPicker
            }

            // Hidden rather than disabled while the double-check owns the payment
            // service. A switch you can see but not press invites the question
            // "why not?"; a switch that is simply not part of this mode does not.
            if !vm.doubleCheckFailedWithTokenise {
                Toggle(isOn: $vm.tokeniseModeEnabled) {
                    HStack(spacing: 10) {
                        Image(systemName: "creditcard.viewfinder")
                            .foregroundStyle(.mint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Tokenise Instead of PPSR")
                                .font(.body)
                            Text("Every card action stores the card with the payment service")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .tint(.mint)
                .sensoryFeedback(.impact(weight: .light), trigger: vm.tokeniseModeEnabled)
                .onChange(of: vm.tokeniseModeEnabled) { _, isOn in
                    vm.log(
                        isOn
                            ? "Tokenise mode on — runs store cards with Pay Advantage instead of checking PPSR"
                            : "Tokenise mode off — runs are PPSR checks again",
                        level: .info
                    )
                }

            }

            // The hull-report mode and its results. BoatFacts never touches
            // the payment service's own credentials, so the toggle is not
            // hidden behind the double-check the way the tokenise one is —
            // the two modes simply cannot be on at once.
            Toggle(isOn: $vm.boatFactsCheckEnabled) {
                HStack(spacing: 10) {
                    Image(systemName: "sailboat.fill")
                        .foregroundStyle(.cyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BoatFacts Instead of PPSR")
                            .font(.body)
                        Text("Every card action buys the $15 hull report — one card, one report at a time")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.cyan)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.boatFactsCheckEnabled)
            .onChange(of: vm.boatFactsCheckEnabled) { _, isOn in
                vm.log(
                    isOn
                        ? "BoatFacts mode on — runs buy the $15 hull report instead of checking PPSR"
                        : "BoatFacts mode off — runs are PPSR checks again",
                    level: .info
                )
            }

            // Whether a BoatFacts run shows itself. Headful is the default:
            // a run that buys real reports shows its page, and going quiet
            // is a choice made here or on the mode bar mid-run.
            Toggle(isOn: $vm.boatFactsHeadless) {
                HStack(spacing: 10) {
                    Image(systemName: "eye.slash")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Run BoatFacts Headless")
                            .font(.body)
                        Text(vm.boatFactsHeadless
                             ? "The page is driven invisibly — no live watch, no session snapshots"
                             : "Runs show the page: live watch, live sheet and session snapshots all on")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.orange)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.boatFactsHeadless)
            .onChange(of: vm.boatFactsHeadless) { _, isOn in
                vm.log(
                    isOn
                        ? "BoatFacts runs are headless — the page is driven invisibly"
                        : "BoatFacts runs are headful — the live watch is back",
                    level: .info
                )
            }

            NavigationLink {
                BoatFactsResultsView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sailboat")
                        .foregroundStyle(.cyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BoatFacts Results")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text(vm.boatFactsRecords.isEmpty
                             ? "No reports recorded yet"
                             : "\(vm.boatFactsRecords.count) report\(vm.boatFactsRecords.count == 1 ? "" : "s") recorded")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            NavigationLink {
                TokeniseResultsView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "list.bullet.clipboard")
                        .foregroundStyle(.mint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tokenise Results")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text(vm.tokenisationRecords.isEmpty
                             ? "Nothing recorded yet"
                             : "\(vm.tokenisationRecords.count) attempt\(vm.tokenisationRecords.count == 1 ? "" : "s") recorded")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            NavigationLink {
                PayWayTroubleshootView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "stethoscope")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Troubleshoot PayWay")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text("Test each part of the payment path separately — the checks pay nothing, and can prove a payment completes on request")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            NavigationLink {
                BoatFactsTroubleshootView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sailboat.circle")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Troubleshoot BoatFacts")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text("Test each part of the hull-report path separately — the checks pay nothing, and let you select a card to prove a real $15.00 check completes end to end")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            NavigationLink {
                WayResultsView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "dollarsign.square")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PayWay Results")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text(vm.wayPaymentRecords.isEmpty
                             ? "No payments recorded yet"
                             : "\(vm.wayPaymentRecords.count) payment\(vm.wayPaymentRecords.count == 1 ? "" : "s") recorded")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            TextField("Alias", text: $payAlias)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onChange(of: payAlias) { _, value in
                    PayAdvantageStore.saveAlias(value)
                }

            TextField("Username", text: $payUsername)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onChange(of: payUsername) { _, value in
                    PayAdvantageStore.saveUsername(value)
                }

            SecureField("Password", text: $payPassword)
                .onChange(of: payPassword) { _, value in
                    PayAdvantageStore.savePassword(value)
                }

            TextField("Service Address", text: Binding(
                get: { vm.payBaseURL },
                set: {
                    vm.payBaseURL = $0
                    PayAdvantageStore.baseURL = $0
                }
            ))
            .keyboardType(.URL)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)

            TextField("Customer Code", text: Binding(
                get: { vm.payCustomerCode },
                set: {
                    // Upper-cased on the way in, because the code is always
                    // capitals and typing it in lower case is the easiest way
                    // to be refused by the service on every single card.
                    let tidied = $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    vm.payCustomerCode = tidied
                    PayAdvantageStore.customerCode = tidied
                }
            ))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .font(.system(.body, design: .monospaced))

            customerCodeNote
            serviceAddressNote
            checkUnclearMoneyRow
            testSuiteLink
            purgeHistoryButton
        } header: {
            Text("Card Tokenisation")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if vm.doubleCheckFailedWithTokenise {
                    Text("Every PPSR check, BoatFacts check, and declined PayWay payment is followed by a $0 tokenise confirmation (no capture, no fees). If a PPSR or BoatFacts check fails — or PayWay declines — yet the bank accepts the card, it moves to Needs PayWay Verify ($20 default) rather than being written off; a paid Verify returns it to Working and remembers its BIN incompatibility for that register.")
                    Text("If a PPSR pass is refused by the bank, the card is badged \(RetestMark.badge) and re-queued for a second PPSR report. If both a register check and the bank refuse a card, a death certificate opens: run the other register on the card yourself — the Verify via BoatFacts / Verify via PPSR actions — and both registers failing certifies the card dead (and moves it to Removed when Remove Verified Fails is on). No check ever starts another register's run automatically.")
                    Text("While this is on, the payment service is dedicated to confirmation: standalone Tokenise mode and manual Pay Advantage charges/holds are hidden so nothing else spends against the card. Turning it off restores standalone Tokenise mode.")
                } else {
                    Text("When on, every card action — batch runs, single-card tests, the one-press chain and auto-run after import — stores the card with the payment service instead of running a PPSR report. Cards go one at a time, each with its own reference, at a zero amount with capture and fee pass-on off: nothing is ever charged.")
                }
                Text("Login details are kept in the device Keychain and never written into a settings file or a log. The sandbox service address is prefilled; point it at a live account when you are ready.")
            }
        }
    }

    /// When the second opinions happen.
    private var doubleCheckTimingPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("When", selection: $vm.doubleCheckTiming) {
                ForEach(DoubleCheckTiming.allCases) { timing in
                    Text(timing.label).tag(timing)
                }
            }
            .pickerStyle(.segmented)

            Text(vm.doubleCheckTiming.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("A card tested on its own — from its page, a swipe, or the one-press check — is always double-checked straight away.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    /// Says whether the customer code could possibly work, before a run finds
    /// out the hard way.
    ///
    /// This field used to ship holding `customer_1`, which cannot be a Pay
    /// Advantage customer code. Every request carrying it would have been
    /// refused before reaching a bank, and those refusals were filed against
    /// the cards as declines — so one bad default could mark a whole library
    /// dead. Now it says so here instead.
    @ViewBuilder
    private var customerCodeNote: some View {
        if let complaint = PayAdvantageStore.customerCodeComplaint(vm.payCustomerCode) {
            Label(complaint, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(MoneyTint.declined)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Label(
                "Customer \(vm.payCustomerCode) will be charged against "
                    + PayAdvantageStore.hostLabel(vm.payBaseURL) + ".",
                systemImage: "checkmark.seal.fill"
            )
            .font(.caption)
            .foregroundStyle(MoneyTint.captured)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Settles every unclear money answer in one tap, wherever its card is.
    ///
    /// An unclear charge is recorded and then waited on — the money may already
    /// have moved, and only a status check ever finds out. That check existed
    /// only on the card's own detail page, one row at a time; after a run that
    /// dropped out mid-flight there can be several of these scattered across
    /// the library. This is the same check, for all of them, in the one place
    /// the login and address they will use are also set.
    private var checkUnclearMoneyRow: some View {
        let unclear = MoneyLedger.shared.unclearActions
        return Button {
            guard !isCheckingUnclearMoney else { return }
            isCheckingUnclearMoney = true
            Task {
                let settled = await MoneyLedger.shared.checkAllUnclear(using: vm.makeMoneyService())
                vm.log(
                    settled == 0
                        ? "No unclear payment answer settled — the service had nothing new to say"
                        : "Settled \(settled) unclear payment answer\(settled == 1 ? "" : "s") by asking the service",
                    level: settled > 0 ? .success : .info
                )
                isCheckingUnclearMoney = false
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text(unclear.isEmpty ? "No Unclear Payment Answers" : "Check \(unclear.count) Unclear Payment Answer\(unclear.count == 1 ? "" : "s")")
                        .font(.body)
                    Text(unclear.isEmpty
                         ? "Every charge, hold and capture has a clear answer"
                         : "Asks the service what really happened — never re-sends anything")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if isCheckingUnclearMoney {
                    ProgressView()
                }
            }
        }
        .disabled(unclear.isEmpty || isCheckingUnclearMoney)
    }

    /// Runs the payment code against its own rules, on demand.
    ///
    /// The written test files cannot be executed on the machine that builds
    /// this app, so this screen is the only place any of it is ever actually
    /// run — and it can be pointed at the live gateway by whoever owns the
    /// account, which no test file could do.
    private var testSuiteLink: some View {
        NavigationLink {
            PayAdvantageTestSuiteView()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checklist")
                    .foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("API Test Suite")
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text("Proves every verdict, request and money rule against \(PayAdvantageStore.hostLabel(vm.payBaseURL))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// Throws away every stored-card verdict on the device.
    ///
    /// Here rather than on the results screen because it is not a way to tidy a
    /// list — it is the answer to "I no longer trust any of these", and it
    /// belongs beside the login and the address that produced them.
    private var purgeHistoryButton: some View {
        Button(role: .destructive) {
            showTokenisePurgeConfirmation = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "trash")
                    .foregroundStyle(MoneyTint.declined)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Delete Tokenise History")
                        .font(.body)
                        .foregroundStyle(MoneyTint.declined)
                    Text(purgeHistorySubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
        }
        .disabled(vm.tokenisationRecords.isEmpty && vm.lastTokenisationPurge == nil)
    }

    /// Says what is there to delete, or what the last delete took.
    private var purgeHistorySubtitle: String {
        if let report = vm.lastTokenisationPurge, vm.tokenisationRecords.isEmpty {
            return report.isEmpty ? "Nothing to delete" : report.summary
        }
        let count = vm.tokenisationRecords.count
        guard count > 0 else { return "Nothing recorded to delete" }
        return "Clears \(count) attempt\(count == 1 ? "" : "s"), the stored codes on your cards, and their history rows"
    }

    /// Which server everything is actually hitting, said plainly.
    ///
    /// Read-only on purpose: the address is edited in the field directly above,
    /// and this is here so that the answer to "where is my money going?" is
    /// never something anybody has to work out from a URL.
    private var serviceAddressNote: some View {
        let address = vm.payBaseURL
        let isSandbox = PayAdvantageStore.isSandbox(address)
        return HStack(spacing: 10) {
            Image(systemName: isSandbox ? "testtube.2" : "exclamationmark.shield.fill")
                .font(.title3)
                .foregroundStyle(isSandbox ? Color.teal : MoneyTint.declined)
            VStack(alignment: .leading, spacing: 2) {
                Text(isSandbox ? "Test service" : "Live service")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSandbox ? Color.primary : MoneyTint.declined)
                Text("Charges, holds, captures and releases all go to \(PayAdvantageStore.hostLabel(address)) against \(vm.payCustomerCode).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The two reader choices that belong to the user.
    ///
    /// Both sit next to the one-press screen check they govern rather than in a
    /// privacy section of their own, because they are only meaningful alongside the
    /// reader — and a switch filed somewhere thematic but unfindable is a switch
    /// nobody ever turns.
    private var screenReaderSection: some View {
        Section {
            Toggle(isOn: $vm.screenReaderPolicy.allowsCloudTier) {
                HStack(spacing: 10) {
                    Image(systemName: "cloud.fill")
                        .foregroundStyle(cloudReaderAvailable ? .blue : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cloud Reader")
                            .font(.body)
                        Text("The last resort for a screen the phone cannot read alone")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.blue)
            .disabled(!cloudReaderAvailable)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.screenReaderPolicy.allowsCloudTier)
            .onChange(of: vm.screenReaderPolicy.allowsCloudTier) { _, isOn in
                vm.persistSettings()
                vm.log(
                    isOn
                        ? "Cloud reader on \u{2014} a hard screenshot may be sent for reading"
                        : "Cloud reader off \u{2014} nothing about your screen will leave the phone",
                    level: isOn ? .info : .success
                )
            }

            Toggle(isOn: $vm.screenReaderPolicy.confirmsRepairedNumber) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.magnifyingglass")
                        .foregroundStyle(.mint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Check A Corrected Number")
                            .font(.body)
                        Text("Confirm a repaired digit before a search is spent")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.mint)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.screenReaderPolicy.confirmsRepairedNumber)
            .onChange(of: vm.screenReaderPolicy.confirmsRepairedNumber) { _, _ in
                vm.persistSettings()
            }

            if !cloudReaderAvailable {
                Label(
                    "No cloud service is configured in this build, so this step could not run either way.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        } header: {
            Text("Screen Reader")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text(vm.screenReaderPolicy.allowsCloudTier
                     ? "Three steps run on the phone first and settle almost everything. Only a screen none of them can read is sent away, and the pill says so when it happens."
                     : "Off. A screen the phone cannot read on its own is reported as no card found rather than sent anywhere. Nothing about your screen leaves the phone under any circumstances.")
                Text(vm.screenReaderPolicy.confirmsRepairedNumber
                     ? "When a number only adds up after correcting a digit, the other readings already gathered are checked for one that adds up on its own. If nothing confirms it, you are told the read is doubtful instead of a search being spent on a guess."
                     : "Off. A corrected digit goes straight to a paid search on the strength of the correction alone.")
                if let reason = modelState.reason {
                    Text("\(reason) The check still runs on the readings already gathered \u{2014} only the extra on-device pass behind it is unavailable.")
                }
            }
        }
    }

    /// Whether the cloud tier has anywhere to send a request in this build.
    private var cloudReaderAvailable: Bool {
        ScreenReaderAvailability.isCloudConfigured
    }

    /// Why the on-device model cannot run, when it cannot.
    private var modelState: ScreenReaderAvailability.ModelState {
        ScreenReaderAvailability.model
    }

    private var screenshotSection: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "text.viewfinder")
                    .foregroundStyle(.indigo)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Focus On The Verdict")
                        .font(.body)
                    Text("Centres on the first \"debt\" at 1.00x")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(vm.screenshotCropRect == .zero ? "Auto" : "Manual")
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .foregroundStyle(vm.screenshotCropRect == .zero ? .green : .orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((vm.screenshotCropRect == .zero ? Color.green : Color.orange).opacity(0.12))
                    .clipShape(Capsule())
            }

            HStack(spacing: 10) {
                Image(systemName: "internaldrive")
                    .foregroundStyle(.indigo)
                Text("Stored")
                Spacer()
                Text(vm.screenshotStorageDescription)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Button {
                cropX = vm.screenshotCropRect == .zero ? "" : "\(Int(vm.screenshotCropRect.origin.x))"
                cropY = vm.screenshotCropRect == .zero ? "" : "\(Int(vm.screenshotCropRect.origin.y))"
                cropW = vm.screenshotCropRect == .zero ? "" : "\(Int(vm.screenshotCropRect.size.width))"
                cropH = vm.screenshotCropRect == .zero ? "" : "\(Int(vm.screenshotCropRect.size.height))"
                showCropEditor = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "crop")
                        .foregroundStyle(.indigo)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Manual Override")
                            .font(.body)
                        Text(vm.screenshotCropRect == .zero ? "Not set — the verdict region is found automatically" : "Fixed crop: \(Int(vm.screenshotCropRect.origin.x)),\(Int(vm.screenshotCropRect.origin.y)) \(Int(vm.screenshotCropRect.width))×\(Int(vm.screenshotCropRect.height))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            if vm.screenshotCropRect != .zero {
                Button(role: .destructive) {
                    vm.screenshotCropRect = .zero
                    vm.persistSettings()
                    vm.log("Cleared manual crop — back to finding the verdict automatically")
                } label: {
                    Label("Back To Automatic", systemImage: "wand.and.stars")
                }
            }
        } header: {
            Text("Screenshots")
        } footer: {
            Text(vm.screenshotCropRect == .zero
                 ? "A check keeps one picture: the response page, cropped to the first place it says \"debt\" and photographed at 1.00x so the wording is sharp. If the page never says it, the crop falls back to the other outcome wording, then to the visible page. Failures still write their diagnostics to Activity as text."
                 : "A fixed region is being used instead of finding the verdict automatically. Clear it to go back to automatic — a manual crop stops matching as soon as the page layout changes.")
        }
    }

    private var debugSection: some View {
        Section {
            Toggle(isOn: $vm.debugMode) {
                HStack(spacing: 10) {
                    Image(systemName: "ladybug.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Debug Mode")
                            .font(.body)
                        Text("Keeps one verdict picture per check for review")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.orange)

            if vm.debugMode {
                NavigationLink {
                    DebugScreenshotsView(vm: vm)
                } label: {
                    HStack {
                        Image(systemName: "photo.stack")
                            .foregroundStyle(.orange)
                        Text("Verdict Captures")
                        Spacer()
                        Text("\(vm.debugScreenshots.count)")
                            .font(.system(.caption, design: .monospaced, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                }

                if !vm.debugScreenshots.isEmpty {
                    Button(role: .destructive) {
                        vm.clearDebugScreenshots()
                    } label: {
                        Label("Clear All Captures", systemImage: "trash")
                    }
                }
            }
        } header: {
            Text("Debug")
        } footer: {
            Text(vm.debugMode
                 ? "Captures the verdict picture from each check. DEBUG builds start with this on; Release starts off so shipping builds do not photograph card flows unless you turn it on. The \(vm.screenshotCap) most recent captures are kept."
                 : "Enable to keep the verdict picture from each check. Without it, disputing a result means paying for another search. Release builds leave this off by default.")
        }
    }

    /// Where a run is shaped, rather than started.
    ///
    /// Test All Untested used to live here, on a Settings screen five taps deep,
    /// which is a strange home for the app's single most-used control. It has moved
    /// to the dashboard where the queue is. What is left is the setting that
    /// governs it.
    private var batchSection: some View {
        Section {
            Picker(selection: $vm.batchCap) {
                ForEach(BatchCap.allCases) { cap in
                    Text(cap.label).tag(cap)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up")
                        .foregroundStyle(.indigo)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cards Per Wave")
                            .font(.body)
                        Text("How far a run goes before it stops and shows you")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .pickerStyle(.menu)
            .sensoryFeedback(.selection, trigger: vm.batchCap)

            if vm.hasParkedWork {
                Button {
                    vm.discardParkedWork()
                } label: {
                    Label("Forget the \(vm.parkedCardCount) card(s) waiting", systemImage: "xmark.circle")
                        .font(.subheadline)
                }
                .tint(.orange)
            }
        } header: {
            Text("Batches")
        } footer: {
            Text(batchFooter)
        }
    }

    private var batchFooter: String {
        let cap = vm.batchCap.rawValue
        // Spendable queue only — same rule as batch / Notch / ScreenCheck.
        let queued = LibraryCoordinator.waitingCount(in: vm.cards)
        var text = "A run works through \(cap) cards, stops, and shows you what came back. Carry on to the next wave then, or leave it — the app remembers exactly where it stopped, including after you close it."
        if queued > cap {
            let waves = LibraryCoordinator.waveETA(queued: queued, cap: cap).waves
            text += " Your \(queued) queued cards would take \(waves) waves."
        }
        if vm.hasParkedWork {
            text += " \(vm.parkedCardCount) card(s) are waiting from an earlier run — continue them from the dashboard."
        }
        return text
    }

    /// Where card details come from, and the optional key that lifts the free limit.
    ///
    /// Three services answer every lookup and vote on each field. The primary works
    /// without an account, but its free quota runs out after a dozen or so requests
    /// and then answers with a throttle notice — fine for browsing, thin for a
    /// freshly imported list of thousands. A key removes that ceiling.
    private var lookupSection: some View {
        Section {
            ForEach(BINProvider.all, id: \.name) { provider in
                LabeledContent(provider.displayName) {
                    Text(providerRole(of: provider.name))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                lookupKeyDraft = ""
                showLookupKeyEditor = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: lookupKeyValue.isEmpty ? "key" : "key.fill")
                        .foregroundStyle(lookupKeyValue.isEmpty ? Color.secondary : Color.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lookupKeyValue.isEmpty ? "Add a lookup key" : "Lookup key saved")
                            .foregroundStyle(.primary)
                        Text(lookupKeyValue.isEmpty ? "Optional — lifts the free request limit" : lookupKeyValue)
                            .font(lookupKeyValue.isEmpty ? .caption : .system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            LabeledContent("Ranges cached") {
                Text("\(cachedRangeCount)")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Button(role: .destructive) {
                Task {
                    await BINLookupService.shared.clearCache()
                    cachedRangeCount = await BINLookupService.shared.cachedRangeCount()
                    vm.log("Cleared the card details cache")
                }
            } label: {
                Label("Clear cached details", systemImage: "trash")
            }
            .disabled(cachedRangeCount == 0)
        } header: {
            Text("Card Details Lookup")
        } footer: {
            Text("Every range is asked of the primary and two backups at once. Where they disagree the majority wins, and each card page shows which service supplied each detail. Your key is kept in the device keychain and never leaves it.")
        }
    }

    private func providerRole(of name: String) -> String {
        let rank = BINProvider.all.firstIndex { $0.name == name } ?? 0
        if rank == 0 { return "Primary" }
        if rank <= 2 { return "Backup" }
        return "Last resort"
    }

    private var lookupKeySheet: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Paste your key", text: $lookupKeyDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                } header: {
                    Text("HandyAPI key")
                } footer: {
                    Text("Free accounts at handyapi.com raise the request limit. Without a key the app keeps working on the free sources.")
                }

                if !lookupKeyValue.isEmpty {
                    Section {
                        LabeledContent("Saved key") {
                            Text(lookupKeyValue)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        Button(role: .destructive) {
                            BINAPIKeyStore.clear()
                            lookupKeyValue = ""
                            lookupKeyDraft = ""
                            Task { await BINLookupService.shared.apiKeyChanged() }
                            showLookupKeyEditor = false
                        } label: {
                            Label("Remove saved key", systemImage: "key.slash")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Lookup Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showLookupKeyEditor = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveLookupKey()
                    }
                    .fontWeight(.semibold)
                    .disabled(lookupKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func saveLookupKey() {
        let saved = BINAPIKeyStore.save(lookupKeyDraft)
        if saved {
            lookupKeyValue = BINAPIKeyStore.display()
            lookupKeyDraft = ""
            Task { await BINLookupService.shared.apiKeyChanged() }
            vm.log("Saved the card details lookup key", level: .success)
        } else {
            vm.log("That key could not be saved to the keychain", level: .error)
        }
        showLookupKeyEditor = false
    }

    /// Duplicate control: one button that acts now, one switch that acts on import.
    private var duplicatesSection: some View {
        Section {
            Button {
                showDuplicateConfirmation = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "square.on.square.dashed")
                        .foregroundStyle(vm.duplicateCardCount > 0 ? .orange : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Remove Duplicates")
                            .font(.body)
                        Text(vm.duplicateCardCount == 0
                             ? "No duplicate numbers found"
                             : "\(vm.duplicateCardCount) card\(vm.duplicateCardCount == 1 ? "" : "s") share a number with another")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if vm.duplicateCardCount > 0 {
                        Text("\(vm.duplicateCardCount)")
                            .font(.system(.caption, design: .monospaced, weight: .bold))
                            .foregroundStyle(.orange)
                    }
                }
            }
            .disabled(vm.duplicateCardCount == 0)

            Toggle(isOn: $vm.autoRemoveDuplicates) {
                HStack(spacing: 10) {
                    Image(systemName: "wand.and.sparkles")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto Remove Duplicates")
                            .font(.body)
                        Text("Drops repeats as cards are imported")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.orange)
            .sensoryFeedback(.selection, trigger: vm.autoRemoveDuplicates)
        } header: {
            Text("Duplicates")
        } footer: {
            Text("Cards are matched on the number. The copy with the most completed tests is kept — that is where the paid searches went — and the oldest wins a tie, so the original entry survives rather than the newest import.")
        }
    }

    private var iCloudSection: some View {
        Section {
            Button {
                vm.syncFromiCloud()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "icloud.and.arrow.down")
                        .foregroundStyle(.blue)
                    Text("Sync from iCloud")
                }
            }
            .sensoryFeedback(.success, trigger: vm.cards.count)

            Button {
                vm.saveCardsNow()
                vm.log("Saved \(vm.cards.count) card(s) to this device", level: .success)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "square.and.arrow.down")
                        .foregroundStyle(.blue)
                    Text("Save Now")
                }
            }
        } header: {
            Text("iCloud Sync")
        } footer: {
            Text("Cards are saved on this device, a moment after each change settles, and immediately when a run ends or the app closes. iCloud keeps a running count rather than the cards themselves — it caps a value at 1MB and fails silently past it, so a full library was never really arriving. Sync still pulls in anything an older version left there.")
        }
    }

    private var emailSection: some View {
        Section {
            Toggle(isOn: $vm.useEmailRotation) {
                HStack(spacing: 10) {
                    Image(systemName: "envelope.arrow.triangle.branch.fill")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Generate Email")
                            .font(.body)
                        Text("Rotate through uploaded email list")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.teal)
            .sensoryFeedback(.selection, trigger: vm.useEmailRotation)

            if vm.useEmailRotation {
                // Opens the pool rather than just counting it: a pasted list is
                // only trustworthy once the addresses it produced can be seen.
                NavigationLink {
                    EmailPoolView(
                        addresses: vm.rotationEmails,
                        nextIndex: vm.rotationNextIndex,
                        environmentCount: vm.environmentEmailCount,
                        matchesEnvironment: vm.rotationEmailsMatchEnvironment
                    )
                } label: {
                    HStack {
                        Image(systemName: "list.bullet")
                            .foregroundStyle(.teal)
                        Text("Email Pool")
                        Spacer()
                        Text("\(vm.rotationEmailCount) emails")
                            .font(.system(.caption, design: .monospaced, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(vm.rotationEmailCount == 0)

                if vm.environmentEmailCount > 0 {
                    HStack {
                        Image(systemName: "gearshape.2.fill")
                            .foregroundStyle(.teal)
                        Text("From Environment")
                        Spacer()
                        Text("\(vm.environmentEmailCount)")
                            .font(.system(.caption, design: .monospaced, weight: .bold))
                            .foregroundStyle(vm.rotationEmailsMatchEnvironment ? Color.teal : Color.secondary)
                    }

                    // Only offered when the loaded list has drifted from the
                    // environment: a button that provably does nothing is noise.
                    if !vm.rotationEmailsMatchEnvironment {
                        Button {
                            vm.reloadRotationEmailsFromEnvironment()
                        } label: {
                            Label("Reload from Environment", systemImage: "arrow.clockwise.icloud")
                        }
                    }
                }

                Button {
                    showEmailImport = true
                } label: {
                    Label("Import Email CSV", systemImage: "square.and.arrow.down")
                }

                if vm.rotationEmailCount > 0 {
                    Button {
                        vm.resetRotationEmailsToDefault()
                    } label: {
                        Label(vm.environmentEmailCount > 0 ? "Reset to Environment List" : "Reset to Default Address",
                              systemImage: "arrow.counterclockwise")
                    }

                    Button(role: .destructive) {
                        vm.clearRotationEmails()
                    } label: {
                        Label("Clear Email List", systemImage: "trash")
                    }
                }
            }

            if !vm.useEmailRotation {
                TextField("Test email", text: $vm.testEmail)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .font(.system(.body, design: .monospaced))
            }
        } header: {
            Text("Email")
        } footer: {
            Text(vm.useEmailRotation ? rotationFooter : singleAddressFooter)
        }
    }

    private var rotationFooter: String {
        let base = "On by default. Each check draws from a shuffled pool of \(vm.rotationEmailCount) — every address is used once before any repeats, and the order is shuffled again each lap, so no two runs go out in the same sequence."
        guard vm.environmentEmailCount > 0 else {
            return base + " Import your own CSV, or reset to the built-in TEST@ppsr.gov.au address at any time."
        }
        return base + " \(vm.environmentEmailCount) came from \(EmailRotationService.environmentKey), split automatically however they were written, and edits there are picked up on the next launch. Importing a CSV or clearing the pool takes over from it; reload to go back to the configured list."
    }

    private var singleAddressFooter: String {
        "Every check will be sent from this one address, which is the most obvious pattern to spot. Turn rotation back on unless you have a reason not to."
    }

    private var concurrencySection: some View {
        Section {
            Picker("Max Sessions", selection: $vm.maxConcurrency) {
                ForEach(1...8, id: \.self) { n in
                    Text("\(n)").tag(n)
                }
            }
            .pickerStyle(.menu)
        } header: {
            Text("Concurrency")
        } footer: {
            Text("4 by default. Up to 8 concurrent WKWebView sessions — higher values use more memory and look more like a machine to the server.")
        }
    }

    private var endpointSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Target") {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(endpointColor)
                            .frame(width: 6, height: 6)
                        Text(vm.connectionStatus == .connected ? "Live Production" : vm.connectionStatus.rawValue)
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(endpointColor)
                    }
                }
                LabeledContent("URL") {
                    Text("transact.ppsr.gov.au/CarCheck/")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Cost") {
                    Text("$2.00 per check")
                        .foregroundStyle(.orange)
                }
            }

            Button {
                Task { await vm.testConnection() }
            } label: {
                HStack {
                    if vm.connectionStatus == .connecting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Image(systemName: "antenna.radiowaves.left.and.right")
                    Text(vm.connectionStatus == .connecting ? "Testing..." : "Test Connection")
                }
            }
            .disabled(vm.connectionStatus == .connecting)
            .sensoryFeedback(.impact(weight: .medium), trigger: vm.connectionStatus.rawValue)

            Button {
                Task { await vm.runFullDiagnostic() }
            } label: {
                HStack {
                    if vm.isDiagnosticRunning {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Image(systemName: "stethoscope")
                        .foregroundStyle(.cyan)
                    Text(vm.isDiagnosticRunning ? "Running Diagnostics..." : "Full Connection Diagnostic")
                }
            }
            .disabled(vm.isDiagnosticRunning)

            if let report = vm.diagnosticReport {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(report.steps) { step in
                        HStack(spacing: 6) {
                            Image(systemName: diagnosticStepIcon(step.status))
                                .font(.caption2)
                                .foregroundStyle(diagnosticStepColor(step.status))
                                .frame(width: 14)
                            Text(step.name)
                                .font(.system(.caption2, design: .monospaced, weight: .semibold))
                            Spacer()
                            if let ms = step.latencyMs {
                                Text("\(ms)ms")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(step.status.rawValue)
                                .font(.system(.caption2, design: .monospaced, weight: .bold))
                                .foregroundStyle(diagnosticStepColor(step.status))
                        }
                    }
                }

                Text(report.recommendation)
                    .font(.caption2)
                    .foregroundStyle(report.overallHealthy ? .green : .orange)
            }
        } header: {
            Text("Live Endpoint")
        } footer: {
            if let health = vm.lastHealthCheck {
                Text("Last check: \(health.healthy ? "Healthy" : "Unhealthy") — \(health.detail)")
            }
        }
    }

    /// The time limit for one check, on its own and called what it is.
    ///
    /// It used to be a row named "Budget Per Check", three quarters of the way
    /// down the Live Endpoint section, wedged between a connection tester and a
    /// diagnostic report. Both of those are things you press once when something
    /// looks wrong; this is a thing you set and leave. Filing a setting under the
    /// heading for a diagnostic tool is how a setting stops being findable.
    ///
    /// Same value, same effect on a run — it just has its own section and its own
    /// name now.
    private var timeoutSection: some View {
        Section {
            Picker(selection: $vm.testTimeout) {
                ForEach(Self.timeoutChoices, id: \.self) { seconds in
                    Text(Self.timeoutLabel(seconds)).tag(seconds)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "timer")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Timeout")
                            .font(.body)
                        Text("Page load, six fields, submit and response")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .pickerStyle(.menu)
            .sensoryFeedback(.selection, trigger: vm.testTimeout)
        } header: {
            Text("Timeout")
        } footer: {
            Text("How long one card gets before the run gives up on it and puts it back in the queue. It covers the whole check rather than any one step, and it cannot go below \(Int(AutomationEngine.minimumViableTimeout))s: shorter than that and a check is killed before it can submit, which charges a search and returns nothing.")
        }
    }

    /// One pill's own switch, under the master.
    ///
    /// All four of these were stored in `NotchPreferences` and read on every draw,
    /// and none of them could be changed from anywhere in the app — so the only way
    /// to stop one pill was the master switch, which stopped all of them.
    private func pillToggle(
        title: String,
        detail: String,
        icon: String,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(.teal)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .tint(.teal)
        .sensoryFeedback(.selection, trigger: isOn.wrappedValue)
    }

    /// The chosen look, plus how much is layered on it — "Settle + 2".
    ///
    /// The count comes from the effects the look can actually honour, so a row does
    /// not claim two effects for a fit that quietly ignores one of them.
    private var notchCombinationLabel: String {
        let preferences = vm.notchPreferences
        let applied = preferences.cardStyling.applied(to: preferences.cardFit)
        guard applied.activeCount > 0 else { return preferences.cardFit.label }
        return "\(preferences.cardFit.label) + \(applied.activeCount)"
    }

    /// Offered budgets, all at or above the engine's viable floor.
    private static let timeoutChoices: [TimeInterval] = [45, 60, 90, 120, 150, 180]

    /// What the app does about a card that stops responding on the last step.
    ///
    /// Its own section rather than a line in the timeout footer, because it is the
    /// answer to the timeout's worst case: the limit above exists to stop a card
    /// hanging forever, and this is what happens instead of waiting for it.
    private var stuckCardSection: some View {
        Section {
            Toggle(isOn: $vm.stallPolicy.isEnabled) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Rescue Stuck Cards")
                            .font(.body)
                        Text("Press again, then move it to the back")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .sensoryFeedback(.selection, trigger: vm.stallPolicy.isEnabled)

            if vm.stallPolicy.isEnabled {
                Picker(selection: $vm.stallPolicy.resubmitAfter) {
                    ForEach(StallPolicy.resubmitChoices, id: \.self) { seconds in
                        Text("\(Int(seconds))s").tag(seconds)
                    }
                } label: {
                    Label("Wait Before Pressing Again", systemImage: "hand.tap")
                }
                .pickerStyle(.menu)
                .sensoryFeedback(.selection, trigger: vm.stallPolicy.resubmitAfter)

                Picker(selection: $vm.stallPolicy.requeueAfter) {
                    ForEach(StallPolicy.requeueChoices, id: \.self) { seconds in
                        Text("\(Int(seconds))s").tag(seconds)
                    }
                } label: {
                    Label("Then Wait Before Giving Up", systemImage: "arrow.uturn.down")
                }
                .pickerStyle(.menu)
                .sensoryFeedback(.selection, trigger: vm.stallPolicy.requeueAfter)
            }
        } header: {
            Text("Stuck Cards")
        } footer: {
            Text(vm.stallPolicy.isEnabled
                 ? "A card that goes quiet on the last step gets its submit pressed once more after \(Int(vm.stallPolicy.resubmitAfter))s — and only when the app can prove the first press started nothing. If the proof is unavailable, the card moves to the back without a second press, to avoid a duplicate paid search. One rescue per card per run, and a page that has already answered — a result, a decline, an error under a field — is read rather than pressed again."
                 : "Off. A card that stops responding on the last step will sit there until its timeout above expires, and then be requeued having told you nothing.")
        }
    }

    /// Seconds below a minute, minutes above it — "2m 30s" reads faster than "150s".
    private static func timeoutLabel(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        guard whole >= 60 else { return "\(whole)s" }
        let minutes = whole / 60
        let remainder = whole % 60
        return remainder == 0 ? "\(minutes)m" : "\(minutes)m \(remainder)s"
    }

    private var endpointColor: Color {
        switch vm.connectionStatus {
        case .connected: .green
        case .connecting: .orange
        case .disconnected: .secondary
        case .error: .red
        }
    }

    private func diagnosticStepIcon(_ status: DiagnosticStep.StepStatus) -> String {
        switch status {
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .running: "arrow.triangle.2.circlepath"
        case .pending: "circle"
        }
    }

    private func diagnosticStepColor(_ status: DiagnosticStep.StepStatus) -> Color {
        switch status {
        case .passed: .green
        case .failed: .red
        case .warning: .orange
        case .running: .blue
        case .pending: .secondary
        }
    }

    /// The last few crashes, in full.
    ///
    /// Kept as plain readable text with a Copy button rather than an upload:
    /// there is no server to send it to, and a report the user can read is one
    /// they can decide to share. Shown exactly as it was recorded.
    private var crashReportSection: some View {
        Section {
            if recovery.reports.isEmpty {
                LabeledContent("Crashes recorded", value: "None")
            } else {
                ForEach(recovery.reports) { report in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(report.kind)
                            .font(.subheadline.weight(.semibold))
                        Text(report.breadcrumb.isEmpty ? "Activity was not recorded" : "While \(report.breadcrumb)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if report.detail != report.kind {
                            Text(report.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(report.recordedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = recovery.shareText(for: report)
                        } label: {
                            Label("Copy report", systemImage: "doc.on.doc")
                        }
                    }
                }

                Button {
                    UIPasteboard.general.string = recovery.reports
                        .map { recovery.shareText(for: $0) }
                        .joined(separator: "\n\n")
                    didCopyCrashReports = true
                } label: {
                    Label(didCopyCrashReports ? "Copied" : "Copy All Reports", systemImage: "doc.on.doc")
                }

                Button(role: .destructive) {
                    recovery.clearReports()
                } label: {
                    Label("Clear Crash Reports", systemImage: "trash")
                }
            }
        } header: {
            Text("Crash Reports")
        } footer: {
            Text("Written the moment the app dies, so the next launch can say what happened and what it was doing. Card numbers and card details are never recorded.")
        }
        .sensoryFeedback(.success, trigger: didCopyCrashReports)
    }

    private var appearanceSection: some View {
        Section {
            Picker(selection: $vm.appearanceMode) {
                ForEach(AutomationViewModel.AppearanceMode.allCases, id: \.self) { mode in
                    Label(mode.rawValue, systemImage: mode.icon).tag(mode)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "paintbrush.fill")
                        .foregroundStyle(.purple)
                    Text("Appearance")
                }
            }
        } header: {
            Text("Appearance")
        } footer: {
            Text("Choose between system, light, or dark theme.")
        }
    }

    private var diagnosticsText: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return LaunchDiaryStore.diagnosticText(
            build: build,
            extras: [
                "mode": network.mode.rawValue,
                "dns resolver": network.dnsResolver.name,
                "socks host": network.socks.trimmedHost.isEmpty ? "(none)" : network.socks.trimmedHost,
                "strict": network.isStrict ? "on" : "off",
                "route started": network.hasStartedRoute ? "yes" : "no",
                "safe start": network.isSafeStartActive ? "yes" : "no",
                "page zoom": zoom.choice.label,
                "browser identity": identity.shortLabel,
                "identity rotation": identity.autoRotate ? "on" : "off",
                "tracking protection": protection.level.displayName,
            ]
        )
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: "7.0.0")
            LabeledContent("Engine", value: "WKWebView Live")
            LabeledContent("Cards", value: "Unlimited · Local")
            LabeledContent("Screenshots", value: "\(vm.screenshotCap) most recent")
            LabeledContent("Activity log", value: "\(vm.logCap) most recent")
            LabeledContent("Browser", value: identity.shortLabel)
            LabeledContent("Tracking protection", value: protection.level.displayName)
            LabeledContent("Page zoom", value: zoom.choice.label)
            LabeledContent("Mode") {
                Text("Live — Real Transactions")
                    .foregroundStyle(.orange)
            }

            ShareLink(item: diagnosticsText) {
                Label("Send Diagnostics", systemImage: "square.and.arrow.up")
            }

            Button(role: .destructive) {
                vm.clearAll()
            } label: {
                Label("Clear Session History", systemImage: "trash")
            }
        } header: {
            Text("About")
        } footer: {
            Text("Send diagnostics shares the launch diary — how far the last launches got, and nothing about cards, emails or passwords.")
        }
    }

    private var cropEditorSheet: some View {
        NavigationStack {
            VStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Focus Crop Area")
                        .font(.headline)
                    Text("Only needed if the automatic verdict detection is picking the wrong region. A fixed rectangle stops matching as soon as the page layout changes, so leave this unset unless you have a reason.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("X")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            TextField("0", text: $cropX)
                                .keyboardType(.numberPad)
                                .font(.system(.body, design: .monospaced))
                                .padding(10)
                                .background(Color(.tertiarySystemGroupedBackground))
                                .clipShape(.rect(cornerRadius: 8))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Y")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            TextField("0", text: $cropY)
                                .keyboardType(.numberPad)
                                .font(.system(.body, design: .monospaced))
                                .padding(10)
                                .background(Color(.tertiarySystemGroupedBackground))
                                .clipShape(.rect(cornerRadius: 8))
                        }
                    }
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Width")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            TextField("390", text: $cropW)
                                .keyboardType(.numberPad)
                                .font(.system(.body, design: .monospaced))
                                .padding(10)
                                .background(Color(.tertiarySystemGroupedBackground))
                                .clipShape(.rect(cornerRadius: 8))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Height")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            TextField("400", text: $cropH)
                                .keyboardType(.numberPad)
                                .font(.system(.body, design: .monospaced))
                                .padding(10)
                                .background(Color(.tertiarySystemGroupedBackground))
                                .clipShape(.rect(cornerRadius: 8))
                        }
                    }
                }

                Spacer()
            }
            .padding()
            .navigationTitle("Focus Crop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showCropEditor = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let x = Double(cropX) ?? 0
                        let y = Double(cropY) ?? 0
                        let w = Double(cropW) ?? 0
                        let h = Double(cropH) ?? 0
                        if w > 0 && h > 0 {
                            vm.screenshotCropRect = CGRect(x: x, y: y, width: w, height: h)
                            vm.log("Manual crop set: \(Int(x)),\(Int(y)) \(Int(w))×\(Int(h)) — automatic verdict detection is now off", level: .warning)
                        } else {
                            vm.screenshotCropRect = .zero
                            vm.log("Manual crop cleared (invalid dimensions) — back to automatic")
                        }
                        vm.persistSettings()
                        showCropEditor = false
                    }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private var emailImportSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Import Emails")
                        .font(.headline)
                    Text("Paste addresses in any shape — commas, spaces, new lines, or one long run with no separators at all. Names, blanks and repeats are dropped.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                TextEditor(text: $emailCSVText)
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .background(Color(.tertiarySystemGroupedBackground))
                    .clipShape(.rect(cornerRadius: 10))
                    .frame(minHeight: 180)

                Spacer()
            }
            .padding()
            .navigationTitle("Import Emails")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showEmailImport = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        // `importEmails` already logs the accepted count; a
                        // second line here reported success even for zero.
                        _ = vm.importEmails(emailCSVText)
                        emailCSVText = ""
                        showEmailImport = false
                    }
                    .disabled(emailCSVText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
    }
}
