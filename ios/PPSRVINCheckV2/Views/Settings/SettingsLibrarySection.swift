import SwiftUI

/// Card library: duplicates, import cleanup, email, iCloud.
struct SettingsLibrarySection: View {
    @Bindable var vm: AutomationViewModel
    @Binding var showDuplicateConfirmation: Bool
    @Binding var showRemovedCards: Bool

    @State private var showEmailImport: Bool = false
    @State private var emailCSVText: String = ""

    var body: some View {
        duplicatesSection
        importCleanupSection
        emailSection
            .sheet(isPresented: $showEmailImport) {
                emailImportSheet
            }
        iCloudSection
    }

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
                             ? "Moves certain-dead cards to Removed once ≥3 of PPSR, PayWay, BoatFacts, and Tokenise have failed them"
                             : "Moves a certain-dead card to Removed once a fail screenshot confirms it (≥3 of 4 systems)")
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
            Text("All on by default. Expired cards are always left out of imports and moved to Removed on launch — a paid search on them has a known answer. With Remove Verified Fails on, only certain-dead cards move to Removed: at least 3 of PPSR, PayWay, BoatFacts, and Tokenise must have failed the card (screenshot evidence still required when double-check is off). Turn it off to keep dead cards in your Dead list. Working cards are never touched, and everything in Removed can be restored.")
        }
    }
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
