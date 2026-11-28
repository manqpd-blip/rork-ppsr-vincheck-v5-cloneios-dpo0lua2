import SwiftUI
import UIKit

/// Every tokenisation the app has recorded, newest first.
///
/// Reached from Settings and from the card list. Undetermined rows carry a
/// Check Status button that asks the payment service for the truth; nothing
/// here ever retries a tokenisation on its own.
struct TokeniseResultsView: View {
    let vm: AutomationViewModel

    @State private var searchTerm: String = ""
    @State private var checkingIDs: Set<UUID> = []

    /// The records the search bar keeps, newest first as stored.
    private var filteredRecords: [TokenisationRecord] {
        let term = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return vm.tokenisationRecords }
        return vm.tokenisationRecords.filter { $0.matches(searchTerm: term) }
    }

    var body: some View {
        List {
            if vm.tokenisationRecords.isEmpty {
                ContentUnavailableView {
                    Label("No Tokenisations Yet", systemImage: "creditcard.circle")
                } description: {
                    Text("Turn on Tokenise mode in Settings, then run cards to store them with the payment service.")
                }
            } else if filteredRecords.isEmpty {
                ContentUnavailableView {
                    Label("No Matches", systemImage: "magnifyingglass")
                } description: {
                    Text("Nothing recorded matches \"\(searchTerm)\" in its number or security code.")
                }
            } else {
                Section {
                    ForEach(filteredRecords) { record in
                        row(record)
                    }
                } footer: {
                    Text(footerText)
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(
            text: $searchTerm,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Any part of the number, or the CVV"
        )
        .navigationTitle("Tokenise Results")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var footerText: String {
        let base = "Undetermined rows were never retried — check them when you are ready."
        guard !searchTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return base
        }
        return "\(filteredRecords.count) of \(vm.tokenisationRecords.count) records match. \(base)"
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(_ record: TokenisationRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                outcomeBadge(record)
                Text(record.number)
                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .textSelection(.enabled)
                Spacer(minLength: 6)
                Text(record.formattedExpiry)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if !record.cvv.isEmpty {
                    Text(record.cvv)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .textSelection(.enabled)
                }
            }

            if let accountCode = record.accountCode, !accountCode.isEmpty {
                codeRow("Stored code", accountCode)
            }
            if let authorization = record.authorizationCode, !authorization.isEmpty {
                codeRow("Authorisation", authorization)
            }
            if let cvn = record.cvnResponse, !cvn.isEmpty {
                LabeledContent("Card check") {
                    Text(cvn.capitalized)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if let status = record.status, !status.isEmpty {
                LabeledContent("Status") {
                    Text(status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = record.errorMessage, !error.isEmpty {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Text(record.timestamp.formatted(DateFormatting.mediumDateTime))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                if record.checkedAt != nil {
                    Text("\u{2022} status checked")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                if record.isUndetermined {
                    checkButton(record)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func checkButton(_ record: TokenisationRecord) -> some View {
        if checkingIDs.contains(record.id) {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking\u{2026}")
                    .font(.caption)
            }
            .foregroundStyle(.secondary)
        } else {
            Button {
                checkingIDs.insert(record.id)
                Task {
                    await vm.checkUndeterminedTokenisation(record)
                    checkingIDs.remove(record.id)
                }
            } label: {
                Label("Check Status", systemImage: "arrow.clockwise.circle")
                    .font(.caption.bold())
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(.orange)
        }
    }

    private func codeRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            LabeledContent(label) {
                Text(value)
                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                    .textSelection(.enabled)
            }
            Button {
                UIPasteboard.general.string = value
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy \(label)")
        }
    }

    private func outcomeBadge(_ record: TokenisationRecord) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon(for: record.outcome))
            Text(record.outcome.rawValue)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .font(.caption2.bold())
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color(for: record.outcome).opacity(0.14), in: Capsule())
        .foregroundStyle(color(for: record.outcome))
    }

    private func icon(for outcome: TokenisationOutcome) -> String {
        switch outcome {
        case .tokenised: "checkmark.seal.fill"
        case .declined: "xmark.octagon.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .undetermined: "questionmark.circle.fill"
        }
    }

    private func color(for outcome: TokenisationOutcome) -> Color {
        switch outcome {
        case .tokenised: .mint
        case .declined: .red
        case .failed: .orange
        case .undetermined: .yellow
        }
    }
}
