import SwiftUI

/// Every BoatFacts report the app has recorded, newest first.
///
/// Reached from Settings. An unclear row carries the reference to quote to
/// BoatFacts before anything is resent; nothing here ever rebuys a report on
/// its own. Paid and declined reports write card status through
/// `applyBoatFacts`; this list is the history those runs leave behind.
struct BoatFactsResultsView: View {
    let vm: AutomationViewModel

    @State private var searchTerm: String = ""
    @State private var isConfirmingClear: Bool = false
    @State private var isShowingTestCheck: Bool = false
    @State private var isShowingTroubleshoot: Bool = false

    private var filteredRecords: [BoatFactsRecord] {
        let term = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return vm.boatFactsRecords }
        let lowered = term.lowercased()
        return vm.boatFactsRecords.filter {
            $0.number.lowercased().contains(lowered)
                || $0.reference.contains(lowered)
                || $0.hin.lowercased().contains(lowered)
                || ($0.detail ?? "").lowercased().contains(lowered)
        }
    }

    var body: some View {
        List {
            if vm.boatFactsRecords.isEmpty {
                ContentUnavailableView {
                    Label("No BoatFacts Reports Yet", systemImage: "sailboat")
                } description: {
                    Text("Choose BoatFacts on the mode bar, then run cards to buy the $15 hull report.")
                }
            } else if filteredRecords.isEmpty {
                ContentUnavailableView {
                    Label("No Matches", systemImage: "magnifyingglass")
                } description: {
                    Text("Nothing recorded matches \"\(searchTerm)\" in its number, reference, hull or detail.")
                }
            } else {
                Section {
                    ForEach(filteredRecords) { record in
                        row(record)
                    }
                } footer: {
                    Text(
                        "Reports are charged to the card at the moment BoatFacts accepts the payment. "
                            + "A paid report marks Working; a decline can mark Dead — same authority as a PPSR check."
                    )
                }

                Section {
                    Button(role: .destructive) {
                        isConfirmingClear = true
                    } label: {
                        Label("Clear BoatFacts history", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(
            text: $searchTerm,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Number, reference or hull"
        )
        .navigationTitle("BoatFacts Results")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isShowingTroubleshoot = true
                } label: {
                    Label("Troubleshoot BoatFacts", systemImage: "stethoscope")
                }
                .disabled(vm.isRunning)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isShowingTestCheck = true
                } label: {
                    Label("Run Test Check", systemImage: "checkmark.seal")
                }
                .disabled(vm.isRunning)
            }
        }
        .confirmationDialog(
            "Clear the report history?",
            isPresented: $isConfirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear All Records", role: .destructive) {
                BoatFactsRecordStore.shared.clear()
                vm.clearBoatFactsRecordsMirror()
            }
        } message: {
            Text("A record is the only proof the app keeps that a report was paid for.")
        }
        .sheet(isPresented: $isShowingTestCheck) {
            BoatFactsTestCheckSheet(vm: vm)
        }
        .sheet(isPresented: $isShowingTroubleshoot) {
            NavigationStack {
                BoatFactsTroubleshootView(vm: vm)
            }
        }
    }

    private func row(_ record: BoatFactsRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(for: record.outcome))
                .foregroundStyle(color(for: record.outcome))
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.brand)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(record.number)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text("Hull \(record.hin) · ref \(record.reference)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail = record.detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text(record.outcome.rawValue.capitalized)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(color(for: record.outcome))
                    .lineLimit(1)
                Text(record.startedAt, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 2)
    }

    private func icon(for outcome: BoatFactsOutcome) -> String {
        switch outcome {
        case .paid: "checkmark.circle.fill"
        case .declined: "hand.raised.fill"
        case .failed: "xmark.octagon.fill"
        case .undetermined: "questionmark.circle.fill"
        }
    }

    private func color(for outcome: BoatFactsOutcome) -> Color {
        switch outcome {
        case .paid: .green
        case .declined: .red
        case .failed: .orange
        case .undetermined: .yellow
        }
    }
}
