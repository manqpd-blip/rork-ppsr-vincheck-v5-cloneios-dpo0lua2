import SwiftUI

/// Run shaping: batches, concurrency, timeout, stuck cards, screen reader.
struct SettingsRunSection: View {
    @Bindable var vm: AutomationViewModel

    var body: some View {
        batchSection
        screenReaderSection
        timeoutSection
        stuckCardSection
        concurrencySection
    }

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
                Text("Screenshots stay on-device by default. Cloud Reader is the only path that can send a hard screen away, and it is off unless you turn it on.")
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

    /// Offered budgets, all at or above the engine's viable floor.
    private static let timeoutChoices: [TimeInterval] = [45, 60, 90, 120, 150, 180]

    /// Seconds below a minute, minutes above it — "2m 30s" reads faster than "150s".
    private static func timeoutLabel(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        guard whole >= 60 else { return "\(whole)s" }
        let minutes = whole / 60
        let remainder = whole % 60
        return remainder == 0 ? "\(minutes)m" : "\(minutes)m \(remainder)s"
    }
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

}
