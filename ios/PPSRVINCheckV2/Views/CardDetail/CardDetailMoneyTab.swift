import SwiftUI

/// Payments, tokenisation, and money history for one card.
struct CardDetailMoneyTab: View {
    let card: TestCard
    let vm: AutomationViewModel
    @Bindable var toast: CopyToast
    @Bindable var ledger: MoneyLedger
    @State private var isCheckingTokenisation: Bool = false
    @State private var checkingMoneyID: UUID?

    var body: some View {
        CardPaymentsSection(
            card: card,
            records: vm.wayPayments(for: card)
        ) { message in
            toast.show(message)
        }
        if let tokenisation = card.tokenisation {
            tokenisationSection(tokenisation)
        }
        if vm.moneyActionsAvailable {
            moneySection
        }
        moneyHistorySection
    }

    @ViewBuilder
    private func tokenisationSection(_ record: TokenisationRecord) -> some View {
        Section {
            LabeledContent("Outcome") {
                HStack(spacing: 5) {
                    Image(systemName: tokenisationIcon(record.outcome))
                        .font(.caption)
                    Text(record.outcome.rawValue)
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(tokenisationColor(record.outcome))
            }
            if let accountCode = record.accountCode, !accountCode.isEmpty {
                tokenisationCopyRow("Stored code", accountCode)
            }
            if let authorization = record.authorizationCode, !authorization.isEmpty {
                tokenisationCopyRow("Authorisation", authorization)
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
            if record.isUndetermined {
                UnclearAnswerBanner(
                    title: "The bank's answer was not clear",
                    detail: record.errorMessage
                        ?? "This card was sent, but the payment service did not say whether it was stored. It is not a working card until it says so.",
                    isChecking: isCheckingTokenisation
                ) {
                    isCheckingTokenisation = true
                    Task {
                        await vm.checkUndeterminedTokenisation(record)
                        isCheckingTokenisation = false
                    }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
            }
        } header: {
            Text("Tokenisation")
        } footer: {
            Text(record.timestamp.formatted(DateFormatting.mediumDateTime))
        }
    }

    // MARK: - Money

    /// The things that move money, and the hold still open if there is one.
    private var moneySection: some View {
        Section {
            CardMoneyActionsRow(
                card: card,
                ledger: ledger,
                onCharge: {
                    Task {
                        await ledger.charge(card, using: vm.makeMoneyService())
                        announceMoney()
                    }
                },
                onHold: {
                    Task {
                        await ledger.holdAndRelease(card, using: vm.makeMoneyService())
                        announceMoney()
                    }
                }
            )

            if let hold = ledger.openHold(for: card.id) {
                CardHoldRow(
                    hold: hold,
                    onCapture: {
                        Task {
                            await ledger.capture(hold, card: card, using: vm.makeMoneyService())
                            announceMoney()
                        }
                    },
                    onRelease: {
                        Task {
                            await ledger.release(hold, using: vm.makeMoneyService())
                            announceMoney()
                        }
                    },
                    isBusy: ledger.isBusy
                )
            }

            // Anything the service left unclear gets the one button that can
            // settle it. Without this, an unclear charge was recorded and then
            // permanently unknowable from inside the app.
            ForEach(ledger.records(for: card.id).filter(\.needsStatusCheck)) { unclear in
                MoneyStatusCheckRow(
                    record: unclear,
                    isChecking: checkingMoneyID == unclear.id
                ) {
                    checkingMoneyID = unclear.id
                    Task {
                        await ledger.checkStatus(unclear, using: vm.makeMoneyService())
                        checkingMoneyID = nil
                        announceMoney()
                    }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
            }
        } header: {
            Text("Money")
        } footer: {
            Text(moneyFooter)
        }
    }

    /// Where the money goes, and against which customer.
    private var moneyFooter: String {
        let host = PayAdvantageStore.hostLabel(vm.payBaseURL)
        guard PayAdvantageStore.isValidCustomerCode(vm.payCustomerCode) else {
            return "No usable customer code is set, so nothing here can be sent. "
                + "Set it in Settings first."
        }
        return "Every one of these talks to \(host) against \(vm.payCustomerCode). "
            + "Amounts come from this card's pay price — nothing is ever charged at a guessed figure."
    }

    /// Everything this card's money has done, newest first.
    @ViewBuilder
    private var moneyHistorySection: some View {
        let history = ledger.records(for: card.id)
        if !history.isEmpty {
            Section("Money History") {
                ForEach(history) { record in
                    MoneyHistoryRow(record: record)
                }
            }
        }
    }

    /// Says what just happened, without ever naming the card.
    private func announceMoney() {
        guard let message = ledger.lastMessage else { return }
        toast.show(message)
    }

    /// A copyable code row that never raises the copied-card pill — an
    /// account code is not a card line.
    private func tokenisationCopyRow(_ label: String, _ value: String) -> some View {
        Button {
            UIPasteboard.general.string = value
            toast.show("Copied \(label)")
        } label: {
            HStack(spacing: 10) {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(value)
                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "doc.on.doc")
                    .font(.caption2)
                    .foregroundStyle(.quaternary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func tokenisationIcon(_ outcome: TokenisationOutcome) -> String {
        switch outcome {
        case .tokenised: "checkmark.seal.fill"
        case .declined: "xmark.octagon.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .undetermined: "questionmark.circle.fill"
        }
    }

    private func tokenisationColor(_ outcome: TokenisationOutcome) -> Color {
        switch outcome {
        case .tokenised: .mint
        case .declined: .red
        case .failed: .orange
        case .undetermined: .yellow
        }
    }

}
