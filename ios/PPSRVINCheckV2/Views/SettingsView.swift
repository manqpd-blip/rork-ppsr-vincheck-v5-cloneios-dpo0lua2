import SwiftUI

struct SettingsView: View {
    @Bindable var vm: AutomationViewModel
    @State private var network = NetworkController.shared
    @State private var zoom = PageZoomSettings.shared
    @State private var identity = BrowserIdentitySettings.shared
    @State private var protection = TrackingProtectionSettings.shared
    @State private var recovery = LaunchRecovery.shared

    @State private var showDuplicateConfirmation: Bool = false
    @State private var showRemovedCards: Bool = false
    @State private var showTokenisePurgeConfirmation: Bool = false
    @State private var searchText: String = ""

    /// The same shared flag the root view watches, so clearing it here swaps the
    /// whole app back to the cover screen.
    @AppStorage(AppLockState.storageKey, store: AppLockState.store)
    private var isUnlocked: Bool = false

    var body: some View {
        List {
            // Hub order: Run → Money → Network → Library → Notch → Diagnostics → About → Lock
            if matchesSearch(["run", "batch", "batches", "timeout", "stuck", "concurrency", "screen reader", "reader", "wave", "cards per"]) {
                SettingsRunSection(vm: vm)
            }
            if matchesSearch(["token", "money", "pay", "boat", "charge", "tokenise", "tokenisation", "card tokenisation"]) {
                SettingsMoneySection(vm: vm, showTokenisePurgeConfirmation: $showTokenisePurgeConfirmation)
            }
            if matchesSearch(["route", "connection", "network", "lookup", "endpoint", "live", "card details"]) {
                SettingsNetworkSection(vm: vm, network: network)
            }
            if matchesSearch(["duplicate", "import", "cleanup", "email", "icloud", "library", "history", "removed", "jcb", "discover"]) {
                SettingsLibrarySection(
                    vm: vm,
                    showDuplicateConfirmation: $showDuplicateConfirmation,
                    showRemovedCards: $showRemovedCards
                )
            }
            if matchesSearch(["notch", "pill", "automation", "browser", "identity", "appearance", "zoom", "tracking", "lock screen", "prestige", "diamond", "fire", "animation"]) {
                SettingsNotchSection(vm: vm, zoom: zoom, identity: identity, protection: protection)
            }
            if matchesSearch(["activity", "diagnostics", "screenshot", "debug", "crash", "capture", "verdict"]) {
                SettingsDiagnosticsSection(vm: vm, recovery: recovery)
            }
            if matchesSearch(["about", "version", "engine", "clear session"]) {
                aboutSection
            }
            if matchesSearch(["lock", "hide", "cover"]) {
                lockSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Settings")
        .searchable(text: $searchText, prompt: "Search settings")
        .sheet(isPresented: $showRemovedCards) {
            RemovedCardsView(vm: vm)
        }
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

    /// Empty query shows every section; otherwise any keyword hit keeps the module.
    private func matchesSearch(_ keywords: [String]) -> Bool {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        return keywords.contains { $0.contains(q) || q.contains($0) }
    }

    private var aboutSection: some View {
        SettingsAboutSection(
            vm: vm,
            identity: identity,
            protection: protection,
            zoom: zoom,
            diagnosticsText: diagnosticsText
        )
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

    /// Puts the app back behind the register cover screen.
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
            Text("Returns to the vehicle register screen and takes down the widget, the quick actions and any Lock Screen pill. Unlock with Face ID / Touch ID (or device passcode) to come back. Nothing is deleted.")
        }
    }

    private func relock() {
        // Setting unlocked=false triggers RootGateView's lock path, which halts
        // runs, silences surfaces, and replaces the automation graph.
        isUnlocked = false
    }
}
