import SwiftUI

/// Route, live endpoint, and card-details lookup.
struct SettingsNetworkSection: View {
    @Bindable var vm: AutomationViewModel
    @Bindable var network: NetworkController

    @State private var showLookupKeyEditor: Bool = false
    @State private var lookupKeyDraft: String = ""
    @State private var lookupKeyValue: String = ""
    @State private var cachedRangeCount: Int = 0

    var body: some View {
        connectionSection
            .sheet(isPresented: $showLookupKeyEditor) {
                lookupKeySheet
            }
            .task {
                lookupKeyValue = BINAPIKeyStore.display()
                cachedRangeCount = await BINLookupService.shared.cachedRangeCount()
            }
        lookupSection
        endpointSection
    }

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

}
