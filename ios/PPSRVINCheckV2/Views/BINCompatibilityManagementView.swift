import SwiftUI

/// Inspect, edit, add, or clear per-BIN register compatibility rules (`BINCompatibilityStore`).
struct BINCompatibilityManagementView: View {
    let vm: AutomationViewModel

    @State private var store = BINCompatibilityStore.shared
    @State private var newBINInput: String = ""
    @State private var newBINPPSR: Bool = true
    @State private var newBINBoatFacts: Bool = false
    @State private var showClearAllConfirmation: Bool = false

    private var normalizedInput: String {
        String(newBINInput.filter(\.isNumber).prefix(6))
    }

    private var canAddBIN: Bool {
        normalizedInput.count == 6 && (newBINPPSR || newBINBoatFacts)
    }

    var body: some View {
        List {
            if store.allIncompatibleBINs.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No Remembered BIN Rules",
                        systemImage: "creditcard.trianglebadge.exclamationmark",
                        description: Text("When a card fails PPSR or BoatFacts, passes tokenise confirmation, and then pays via PayWay Verify, its 6-digit BIN is remembered here so future runs warn before spending on that register.")
                    )
                    .padding(.vertical, 12)
                }
            } else {
                Section {
                    ForEach(store.allIncompatibleBINs, id: \.self) { bin in
                        binRow(bin)
                    }
                    .onDelete { offsets in
                        let bins = store.allIncompatibleBINs
                        for index in offsets where bins.indices.contains(index) {
                            let bin = bins[index]
                            store.clearIncompatibility(for: bin)
                            vm.log("Cleared BIN \(bin) compatibility rule", level: .info)
                        }
                    }
                } header: {
                    HStack {
                        Text("Remembered 6-Digit BINs")
                        Spacer()
                        Text("\(store.allIncompatibleBINs.count)")
                            .font(.system(.caption, design: .monospaced, weight: .bold))
                    }
                } footer: {
                    Text("Tap a register chip to toggle whether that BIN is marked incompatible with PPSR or BoatFacts. Clearing both removes the BIN rule.")
                }
            }

            Section {
                TextField("6-digit BIN (e.g. 456468)", text: $newBINInput)
                    .keyboardType(.numberPad)
                    .font(.system(.body, design: .monospaced))
                    .onChange(of: newBINInput) { _, val in
                        let filtered = String(val.filter(\.isNumber).prefix(6))
                        if filtered != val {
                            newBINInput = filtered
                        }
                    }

                Toggle("Incompatible with PPSR", isOn: $newBINPPSR)
                    .tint(.orange)

                Toggle("Incompatible with BoatFacts", isOn: $newBINBoatFacts)
                    .tint(.cyan)

                Button {
                    var tests: Set<RegisterTest> = []
                    if newBINPPSR { tests.insert(.ppsr) }
                    if newBINBoatFacts { tests.insert(.boatFacts) }
                    store.setIncompatibility(for: normalizedInput, tests: tests)
                    vm.log(
                        "Saved BIN \(normalizedInput) rule: \(BINCompatibilityStore.summaryPhrase(for: tests))",
                        level: .info
                    )
                    newBINInput = ""
                } label: {
                    Label("Save BIN Rule", systemImage: "plus.circle.fill")
                        .fontWeight(.semibold)
                }
                .disabled(!canAddBIN)
            } header: {
                Text("Add Or Update BIN Rule")
            }

            if !store.allIncompatibleBINs.isEmpty {
                Section {
                    Button(role: .destructive) {
                        showClearAllConfirmation = true
                    } label: {
                        Label("Clear All Remembered BIN Rules", systemImage: "trash")
                    }
                }
            }
        }
        .navigationTitle("BIN Compatibility")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Clear all \(store.allIncompatibleBINs.count) remembered BIN rules?",
            isPresented: $showClearAllConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear All Rules", role: .destructive) {
                let count = store.allIncompatibleBINs.count
                store.removeAll()
                vm.log("Cleared all \(count) remembered BIN compatibility rule(s)", level: .info)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Cards stay untouched; future PPSR and BoatFacts runs will no longer warn or skip these BINs until marked again.")
        }
    }

    private func binRow(_ bin: String) -> some View {
        let tests = store.incompatibleTests(for: bin)
        let matchingCount = vm.cards.filter { $0.binPrefix == bin }.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(bin)
                    .font(.system(.headline, design: .monospaced, weight: .bold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if matchingCount > 0 {
                    Text("\(matchingCount) card\(matchingCount == 1 ? "" : "s")")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            BINIncompatibilityBadge(bin: bin)

            HStack(spacing: 8) {
                FlowLayout(spacing: 8, lineSpacing: 6) {
                    registerChip(
                        title: "No PPSR",
                        icon: "checkmark.shield",
                        isSelected: tests.contains(.ppsr)
                    ) {
                        var updated = tests
                        if updated.contains(.ppsr) {
                            updated.remove(.ppsr)
                        } else {
                            updated.insert(.ppsr)
                        }
                        store.setIncompatibility(for: bin, tests: updated)
                        vm.log("Updated BIN \(bin): \(BINCompatibilityStore.summaryPhrase(for: updated))", level: .info)
                    }

                    registerChip(
                        title: "No BoatFacts",
                        icon: "sailboat",
                        isSelected: tests.contains(.boatFacts)
                    ) {
                        var updated = tests
                        if updated.contains(.boatFacts) {
                            updated.remove(.boatFacts)
                        } else {
                            updated.insert(.boatFacts)
                        }
                        store.setIncompatibility(for: bin, tests: updated)
                        vm.log("Updated BIN \(bin): \(BINCompatibilityStore.summaryPhrase(for: updated))", level: .info)
                    }
                }

                Spacer(minLength: 0)

                Button("Clear") {
                    store.clearIncompatibility(for: bin)
                    vm.log("Cleared BIN \(bin) compatibility rule", level: .info)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .fixedSize()
            }
        }
        .padding(.vertical, 4)
    }

    private func registerChip(
        title: String,
        icon: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : icon)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Color.orange.opacity(isSelected ? 0.22 : 0.08),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.orange.opacity(isSelected ? 0.6 : 0.2), lineWidth: 0.8)
            )
            .foregroundStyle(isSelected ? Color.orange : Color.secondary)
        }
        .buttonStyle(.plain)
    }
}
