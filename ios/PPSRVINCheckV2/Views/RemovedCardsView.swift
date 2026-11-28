import SwiftUI

/// Cards the app took out of the library, and the way back.
///
/// This screen exists because a verdict can be wrong. A card used to be deleted
/// the moment a photograph agreed with a fail, and since the fail itself could
/// come from a stray word in a footer, that was a good card gone for good.
struct RemovedCardsView: View {
    let vm: AutomationViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var showEmptyConfirmation: Bool = false

    var body: some View {
        NavigationStack {
            Group {
                if vm.removedCards.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("Removed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if !vm.removedCards.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button {
                                vm.restoreAllRemovedCards()
                            } label: {
                                Label("Restore All", systemImage: "arrow.uturn.backward")
                            }
                            Divider()
                            Button(role: .destructive) {
                                showEmptyConfirmation = true
                            } label: {
                                Label("Empty Removed", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .confirmationDialog(
                "Delete \(vm.removedCards.count) card\(vm.removedCards.count == 1 ? "" : "s") for good?",
                isPresented: $showEmptyConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete Permanently", role: .destructive) {
                    vm.emptyRemovedCards()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This cannot be undone. Their test history goes with them.")
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Nothing Removed", systemImage: "tray")
        } description: {
            Text("Cards taken out of your library land here so you can put them back.")
        }
    }

    private var list: some View {
        List {
            Section {
                ForEach(vm.removedCards) { entry in
                    RemovedCardRow(entry: entry)
                        .pointerHighlight(.highlight)
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            CardTestSwipeButton(vm: vm, title: "Restore & Test") {
                                vm.restoreRemovedCardAndTest(entry)
                            }
                            Button {
                                vm.restoreRemovedCard(entry)
                            } label: {
                                Label("Restore", systemImage: "arrow.uturn.backward")
                            }
                            .tint(.indigo)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                vm.deleteRemovedCardPermanently(entry)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            } footer: {
                Text("Swipe right to put a card back — straight into a test, or just into the library. Swipe left to delete it for good. The most recent \(PersistenceService.removedCardLimit) removals are kept.")
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// One removed card: what it was, and why it left.
private struct RemovedCardRow: View {
    let entry: RemovedCard

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.card.brand.iconName)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.card.displayNumber)
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                FlowLayout(spacing: 6, lineSpacing: 3) {
                    Text(entry.card.formattedExpiry)
                        .lineLimit(1)
                    Text("·")
                    Text(entry.reason.label)
                        .lineLimit(1)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)

                Text("Removed \(entry.formattedRemovedAt)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            if entry.card.totalTests > 0 {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(entry.card.totalTests)")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Text(entry.card.totalTests == 1 ? "search" : "searches")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.vertical, 3)
    }
}
