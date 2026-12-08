import SwiftUI

/// About / diagnostics / session clear — extracted from `SettingsView`.
struct SettingsAboutSection: View {
    @Bindable var vm: AutomationViewModel
    let identity: BrowserIdentitySettings
    let protection: TrackingProtectionSettings
    let zoom: PageZoomSettings
    let diagnosticsText: String

    var body: some View {
        Section {
            LabeledContent(
                "Version",
                value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
            )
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
}
