import SwiftUI
import UIKit

/// One card, ordered the way it is actually used.
///
/// The page was rebuilt around a single observation: almost every visit to it ends
/// with the user copying something into somebody else's checkout form. So the
/// order is the order of that job — the card itself, then the billing details that
/// the same form asks for next, then the evidence of what happened last time.
/// Everything that is *about* the card rather than *from* it (lookup data, import
/// notes, history) sits below the fold.
///
/// Three rules hold the layout together:
///
/// 1. **Every value is one tap to copy**, and the confirmation names what it took.
/// 2. **Nothing is abbreviated.** No masks, no ellipses through the middle of a
///    number. If it does not fit, the type shrinks.
/// 3. **The card strip is small on purpose.** It used to be a 180-point gradient
///    slab that pushed everything useful below the fold; it is now a reference
///    strip, because a card you have already chosen does not need selling to you.
struct CardDetailView: View {
    let card: TestCard
    let vm: AutomationViewModel

    @State private var toast = CopyToast()
    @State private var isRefreshingBIN: Bool = false
    @State private var showingEvidence: Bool = false
    @State private var showingExport: Bool = false
    @State private var issuerURLToOpen: URL?
    @State private var showDeleteConfirm: Bool = false
    @State private var ledger = MoneyLedger.shared
    @State private var isCheckingTokenisation: Bool = false
    @State private var checkingMoneyID: UUID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .bottom) {
            List {
                cardStripSection
                if let conflict = card.registerConflict {
                    registerConflictSection(conflict)
                } else if BINCompatibilityStore.shared.hasAnyIncompatibility(bin: card.binPrefix) {
                    binCompatibilitySection
                }
                if card.needsPayWayVerify {
                    needsVerifySection
                }
                if let settlement = card.failSettlement, card.status == .dead {
                    failConfirmedSection(settlement)
                }
                if let mark = card.retestMark {
                    retestSection(mark)
                }
                billingSection
                evidenceSection
                exportSection
                runSection
                CardPaymentsSection(
                    card: card,
                    records: vm.wayPayments(for: card)
                ) { message in
                    toast.show(message)
                }
                if let tokenisation = card.tokenisation {
                    tokenisationSection(tokenisation)
                }
                // Hidden while the payment service is reserved for second
                // opinions. The history below stays: money already spent is a
                // fact about this card, and hiding it would be a lie.
                if vm.moneyActionsAvailable {
                    moneySection
                }
                moneyHistorySection
                lookupSection
                importNotesSection
                historySection
                CardNotesSection(card: card) { vm.persistCards() }
                provenanceSection
            }
            .listStyle(.insetGrouped)

            if let message = toast.message {
                CopyConfirmation(message: message)
                    .padding(.bottom, 24)
            }
        }
        .navigationTitle(card.brand.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .topLeading) {
            #if DEBUG && targetEnvironment(simulator)
            ScreenshotMode.targetMarker("card-detail")
            #endif
        }
        // Pinned to the card, so a list rebuilding behind this screen cannot swap
        // it for another card's page — or restart this lookup — mid-edit.
        .id(card.id)
        .task(id: card.id) {
            if card.binData == nil {
                await card.loadBINData()
            }
        }
        .sheet(isPresented: $showingEvidence) {
            if let shot = latestEvidence {
                CardEvidenceViewer(screenshot: shot, card: card)
            }
        }
        .sheet(isPresented: $showingExport) {
            SingleCardExportSheet(card: card, toast: toast)
        }
        .sheet(
            isPresented: Binding(
                get: { issuerURLToOpen != nil },
                set: { if !$0 { issuerURLToOpen = nil } }
            )
        ) {
            if let issuerURLToOpen {
                RoutedBrowserView(url: issuerURLToOpen)
            }
        }
        .confirmationDialog(
            "Delete this working card?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                vm.deleteCard(card)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It passed a check and is removed from the app along with its test history. Export it first if you want to keep the line.")
        }
    }

    // MARK: - The card

    /// A reference strip: everything on the card, at a size that leaves room for
    /// the rest of the page.
    private var cardStripSection: some View {
        Section {
            CardFaceStrip(
                vm: vm,
                card: card,
                flag: card.binData?.flag ?? "",
                country: countryName,
                bank: bankName,
                onCopy: { label, value in toast.copy(value, named: label) }
            )
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            .listRowBackground(Color.clear)

            CardCopyRow(
                label: "Whole card",
                value: card.pipeFormat,
                icon: "rectangle.on.rectangle",
                isMonospaced: true,
                onCopy: { label, value in toast.copy(value, named: label) }
            )

            // The two quiet buttons every card carries, on every screen.
            HStack(spacing: 12) {
                Text("Run this card")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                CardActionButtons(
                    vm: vm,
                    card: card,
                    wayAmountOverride: card.needsPayWayVerify ? .twenty : nil
                )
            }
        } footer: {
            Text("Tap any part of the card to copy just that part, or the row above for the whole line. Copying the whole card also puts it on the notch for five minutes. The shield runs PPSR on this card alone; the card runs PayWay.")
        }
    }

    // MARK: - Billing

    /// The details a checkout form asks for, high on the page rather than buried.
    private var billingSection: some View {
        CardBillingSection(card: card, toast: toast) { vm.persistCards() }
    }

    // MARK: - Evidence

    /// The last result photo for this exact card.
    ///
    /// It used to live only in a separate gallery grouped by card, which meant the
    /// evidence for the card you were looking at was three screens away from the
    /// card you were looking at.
    @ViewBuilder
    private var evidenceSection: some View {
        Section {
            if let shot = latestEvidence {
                Button {
                    showingEvidence = true
                } label: {
                    HStack(spacing: 12) {
                        Color(.secondarySystemBackground)
                            .frame(width: 96, height: 68)
                            .overlay {
                                // The full capture is built when the viewer opens,
                                // not for a 96-point preview on every card page
                                // that happens to have evidence.
                                Image(uiImage: shot.thumbnail)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .allowsHitTesting(false)
                            }
                            .clipShape(.rect(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                            )

                        VStack(alignment: .leading, spacing: 4) {
                            evidenceVerdict(shot)
                            Text(shot.timestamp.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("Tap to see it full size")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }

                        Spacer(minLength: 0)

                        if evidenceCount > 1 {
                            Text("\(evidenceCount)")
                                .font(.system(.caption, design: .monospaced, weight: .bold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No result photo yet")
                            .font(.subheadline)
                        Text(card.totalTests == 0
                             ? "Run a check and the verdict screen is kept here."
                             : "The photos for this card have been cleared or aged out.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Last Result")
        }
    }

    private func evidenceVerdict(_ shot: DebugScreenshot) -> some View {
        let result = shot.effectiveResult
        let isPass = result == .markedPass
        let isFail = result == .markedFail
        let tint: Color = isPass ? .green : isFail ? .red : .orange
        let word = isPass ? "Passed" : isFail ? "Failed" : "No verdict"
        let icon = isPass ? "checkmark.circle.fill" : isFail ? "xmark.circle.fill" : "questionmark.circle.fill"

        return HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption)
            Text(word)
                .font(.subheadline.weight(.semibold))
            if shot.hasUserOverride {
                Text("· by you")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(tint)
    }

    /// Every photo taken of this card, newest first.
    ///
    /// Matched on the card's id rather than its number so two cards that share a
    /// number — which import allows, deliberately — do not adopt each other's
    /// evidence.
    private var evidenceShots: [DebugScreenshot] {
        vm.debugScreenshots.filter { $0.cardId == card.id }
    }

    private var latestEvidence: DebugScreenshot? { evidenceShots.first }

    private var evidenceCount: Int { evidenceShots.count }

    // MARK: - Export

    private var exportSection: some View {
        Section {
            Button {
                showingExport = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "list.bullet.rectangle.portrait")
                        .font(.title3)
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Export this card")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Every field on its own labelled line, ready to paste")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Running

    private var runSection: some View {
        Section {
            Button {
                vm.testSingleCard(card)
            } label: {
                HStack {
                    Spacer()
                    Label(
                        card.status == .testing
                            ? (vm.tokeniseModeActive ? "Tokenising\u{2026}" : (vm.boatFactsModeActive ? "Buying Report\u{2026}" : "Checking\u{2026}"))
                            : (vm.tokeniseModeActive ? "Tokenise Card" : (vm.boatFactsModeActive ? "Buy BoatFacts Report ($15)" : "Run PPSR Check")),
                        systemImage: card.status == .testing
                            ? "hourglass"
                            : (vm.boatFactsModeActive ? "sailboat.fill" : "play.fill")
                    )
                        .font(.headline)
                    Spacer()
                }
            }
            .disabled(card.status == .testing)
            .listRowBackground(card.status == .testing ? Color.teal.opacity(0.3) : Color.teal)
            .foregroundStyle(.white)
            .sensoryFeedback(.impact(weight: .medium), trigger: card.status)

            if card.status == .dead {
                Button {
                    vm.restoreCard(card)
                } label: {
                    Label("Put back in the queue", systemImage: "arrow.counterclockwise")
                }
            }

            // Every card is deletable, not only dead ones. A working card asks
            // first — it passed a check and its line may be the one being copied.
            Button(role: .destructive) {
                if card.status == .working {
                    showDeleteConfirm = true
                } else {
                    vm.deleteCard(card)
                    dismiss()
                }
            } label: {
                Label("Delete permanently", systemImage: "trash")
            }

            statsRow
        } header: {
            Text("Testing")
        } footer: {
            if vm.tokeniseModeActive {
                Text("Tokenises the card with the payment service — a zero-amount store against \(vm.payCustomerCode). Nothing is charged.")
            } else if vm.boatFactsModeActive {
                Text("Buys a $15 BoatFacts hull report. A paid report marks the card Working; a declined one marks it Dead and runs tokenise confirmation if enabled.")
            } else if card.isFailConfirmed {
                Text("This fail has been through its second opinion and was confirmed by a second report. It will not be offered to the payment service again.")
            } else if vm.doubleCheckFailedWithTokenise, card.status == .dead {
                Text("A fail is put to the payment service for a second opinion. If the bank accepts the card it moves to Needs PayWay Verify, where a $20 PayWay payment settles it.")
            } else if card.isStuckInRequeueLoop {
                Text("Requeued \(card.requeueCount)× without ever reaching a verdict. Each attempt costs a paid search — this card may be worth removing.")
            } else if card.status == .dead {
                Text("Marked dead by its last check. Putting it back in the queue does not undo that verdict; it only makes the card eligible to be tried again.")
            } else if card.totalTests == 0 {
                Text("One check, one paid search. The verdict screen is photographed and kept above.")
            }
        }
    }

    // MARK: - Needs PayWay Verify

    // MARK: - Register conflict & BIN compatibility

    private func registerConflictSection(_ conflict: RegisterConflict) -> some View {
        let bin = card.binPrefix
        let current = BINCompatibilityStore.shared.incompatibleTests(for: bin)
        return Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.bold))
                    Text("PPSR & BOATFACTS DISAGREE")
                        .font(.caption.weight(.bold))
                        .tracking(0.6)
                }
                .foregroundStyle(.orange)

                Text("\(conflict.detailSummary) If BIN \(bin) is blocked by one or both tests, mark its compatibility below so future batches and death-certificate checks respect it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 8) {
                    binChoiceButton(
                        title: "Mark BIN \(bin) Not Compatible with BoatFacts",
                        icon: "sailboat",
                        isSelected: current == [.boatFacts]
                    ) {
                        vm.setBINIncompatibility(for: card, tests: [.boatFacts])
                    }
                    binChoiceButton(
                        title: "Mark BIN \(bin) Not Compatible with PPSR",
                        icon: "xmark.shield",
                        isSelected: current == [.ppsr]
                    ) {
                        vm.setBINIncompatibility(for: card, tests: [.ppsr])
                    }
                    binChoiceButton(
                        title: "Mark BIN \(bin) Not Compatible with Either Test",
                        icon: "nosign",
                        isSelected: current == [.ppsr, .boatFacts]
                    ) {
                        vm.setBINIncompatibility(for: card, tests: [.ppsr, .boatFacts])
                    }
                    if !current.isEmpty {
                        Button {
                            vm.setBINIncompatibility(for: card, tests: [])
                        } label: {
                            Text("Clear BIN \(bin) Restriction")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var binCompatibilitySection: some View {
        let bin = card.binPrefix
        let current = BINCompatibilityStore.shared.incompatibleTests(for: bin)
        return Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    BINIncompatibilityBadge(bin: bin)
                    Spacer(minLength: 4)
                    Button("Clear") {
                        vm.setBINIncompatibility(for: card, tests: [])
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
                    .fixedSize()
                }
                Text("Marked \(BINCompatibilityStore.summaryPhrase(for: current))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("BIN Compatibility")
        }
    }

    private func binChoiceButton(
        title: String,
        icon: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : icon)
                    .font(.subheadline.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.bold))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                Color.orange.opacity(isSelected ? 0.24 : 0.12),
                in: .rect(cornerRadius: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.orange.opacity(isSelected ? 0.65 : 0.25), lineWidth: 0.8)
            )
            .foregroundStyle(.orange)
        }
        .buttonStyle(PressableButtonStyle())
    }

    private var needsVerifySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "banknote.fill")
                        .font(.caption.weight(.bold))
                    Text("NEEDS PAYWAY VERIFY")
                        .font(.caption.weight(.bold))
                        .tracking(0.6)
                }
                .foregroundStyle(.orange)

                Text(verifyDetailExplanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    vm.runVerifyPayWay(on: card)
                } label: {
                    // The spinner stands in for the dollar sign while this
                    // card's own payment is going out; the button refuses a
                    // second tap until it lands.
                    HStack(spacing: 8) {
                        if vm.isWayCheckRunning(for: card) {
                            ProgressView().tint(.green)
                            Text("Payment in progress…")
                        } else {
                            Image(systemName: "dollarsign.circle.fill")
                            Text("PayWay verify at $20")
                        }
                    }
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.green.opacity(0.16), in: .rect(cornerRadius: 10))
                        .foregroundStyle(.green)
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(vm.isRunning || vm.isWayCheckRunning(for: card))

                // The other register's say, beside the payment: a pass from
                // the register that never failed the card is the same evidence
                // a paid payment is, at $15 rather than $20 when it is a
                // BoatFacts report. Never the register that failed it.
                Button {
                    vm.verifyByAlternativeRegister(on: card)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield")
                        Text(verifyAlternativeButtonLabel)
                    }
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.teal.opacity(0.16), in: .rect(cornerRadius: 10))
                        .foregroundStyle(.teal)
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(vm.isRunning)
            }
            .padding(.vertical, 4)
        }
    }

    /// The alternative register's label, from the register that failed the
    /// card. No register against it (a PayWay-only contradiction) offers PPSR.
    private var verifyAlternativeButtonLabel: String {
        switch card.verifyFailedRegister {
        case .ppsr: "Verify via BoatFacts (\(BoatFactsRunner.amountLabel))"
        case .boatFacts, nil: "Verify via PPSR"
        }
    }

    private var verifyDetailExplanation: String {
        switch card.verifyFailedRegister {
        case .ppsr:
            return "The zero-dollar tokenise test accepted this card after a PPSR fail, so it is waiting on a $20 PayWay payment to settle the question. A paid payment returns it to Working Cards and marks BIN \(card.binPrefix) not compatible with PPSR."
        case .boatFacts:
            return "The zero-dollar tokenise test accepted this card after a BoatFacts decline, so it is waiting on a $20 PayWay payment to settle the question. A paid payment returns it to Working Cards and marks BIN \(card.binPrefix) not compatible with BoatFacts."
        case nil:
            return "The zero-dollar tokenise test accepted this card after a PayWay decline, so it is waiting on a $20 PayWay payment to settle the question. A paid payment returns it to Working Cards."
        }
    }

    // MARK: - Fail confirmed

    /// Why this fail will never be argued with again.
    ///
    /// The other end of the second opinion, and it needs saying out loud: a
    /// card that has been through the whole loop looks identical to one that
    /// simply failed, and without this the natural question — "why isn't this
    /// one being double-checked?" — has no answer anywhere on screen.
    private func failConfirmedSection(_ settlement: FailSettlement) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                FailConfirmedBadge()

                Text(settlement.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !settlement.contradicted.isEmpty {
                    Text("At the time, \(settlement.contradicted).")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text(settlement.settledAt.formatted(DateFormatting.mediumDateTime))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Needs re-test

    /// Why this card is back in the queue after failing.
    ///
    /// Given its own section rather than a line in the history, because it is
    /// not a record of something that happened — it is the reason the card is
    /// waiting, and it disappears the moment it stops being true.
    private func retestSection(_ mark: RetestMark) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                        .font(.caption.weight(.bold))
                    Text(RetestMark.badge)
                        .font(.caption.weight(.bold))
                        .tracking(0.6)
                }
                .foregroundStyle(.orange)

                Text(mark.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !mark.contradicts.isEmpty {
                    Text("The report said: \(mark.contradicts)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text(mark.markedAt.formatted(DateFormatting.mediumDateTime))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Tokenisation

    /// What the payment service stored this card as, when a tokenisation
    /// exists. An undetermined row can be settled right here.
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

    private var statsRow: some View {
        HStack(spacing: 0) {
            StatItem(value: "\(card.totalTests)", label: "Attempts", color: .blue)
            StatItem(value: "\(card.successCount)", label: "Passed", color: .green)
            StatItem(value: "\(card.failureCount)", label: "Failed", color: .red)
            StatItem(value: "\(card.requeueCount)", label: "Requeued", color: .orange)
            if card.conclusiveCount > 0 {
                StatItem(
                    value: String(format: "%.0f%%", card.successRate * 100),
                    label: "Rate",
                    color: card.successRate >= 0.5 ? .green : .red
                )
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Lookup

    private var countryName: String {
        guard let details = card.binData else { return card.billing?.country ?? "" }
        let typed = card.billing?.country ?? ""
        if !typed.isEmpty { return typed }
        return details.country.isEmpty ? details.countryCode : details.country
    }

    private var bankName: String {
        let typed = card.billing?.bank ?? ""
        if !typed.isEmpty { return typed }
        return card.binData?.issuer ?? ""
    }

    @ViewBuilder
    private var lookupSection: some View {
        if let binData = card.binData, binData.isLoaded {
            Section {
                lookupRow("BIN", card.binPrefix, monospaced: true)
                if !binData.scheme.isEmpty {
                    votedRow(.scheme, in: binData, value: binData.scheme.capitalized)
                }
                if !binData.brandVariant.isEmpty, binData.brandVariant.lowercased() != binData.scheme.lowercased() {
                    votedRow(.brandVariant, in: binData, value: binData.brandVariant)
                }
                if !binData.type.isEmpty {
                    votedRow(.type, in: binData, value: typeDisplay(binData))
                }
                if !binData.category.isEmpty {
                    votedRow(.category, in: binData, value: binData.category.capitalized)
                }
                if binData.numberLength > 0 {
                    LabeledContent("Number length") {
                        Text("\(binData.numberLength) digits")
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundStyle(card.number.count == binData.numberLength ? Color.secondary : Color.orange)
                    }
                }
                if let luhn = binData.passesLuhn {
                    LabeledContent("Checksum") {
                        Label(
                            luhn ? "Valid" : "Fails",
                            systemImage: luhn ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.subheadline)
                        .foregroundStyle(luhn ? .green : .orange)
                    }
                }
            } header: {
                lookupHeader
            } footer: {
                if binData.respondents > 1 {
                    Text(sourcesFooter(binData))
                }
            }

            if binData.hasIssuerDetail {
                Section("Issuing Bank") {
                    if !binData.issuer.isEmpty {
                        votedRow(.issuer, in: binData, value: binData.issuer)
                    }
                    if !binData.issuerCity.isEmpty {
                        votedRow(.issuerCity, in: binData, value: binData.issuerCity)
                    }
                    if !binData.issuerPhone.isEmpty {
                        CardCopyRow(
                            label: "Phone",
                            value: binData.issuerPhone,
                            isMonospaced: true,
                            onCopy: { label, value in toast.copy(value, named: label) }
                        )
                    }
                    if !binData.issuerURL.isEmpty {
                        if let url = issuerLink(binData.issuerURL) {
                            Button {
                                issuerURLToOpen = url
                            } label: {
                                Label(binData.issuerURL, systemImage: "safari")
                                    .font(.subheadline)
                                    .lineLimit(1)
                            }
                        } else {
                            LabeledContent("Website", value: binData.issuerURL)
                        }
                    }
                }
            }

            if binData.hasCountryDetail {
                Section("Issuing Country") {
                    LabeledContent("Country") {
                        HStack(spacing: 6) {
                            if !binData.flag.isEmpty {
                                Text(binData.flag)
                            }
                            Text(binData.country.isEmpty ? binData.countryCode : binData.country)
                        }
                    }
                    if let clash = binData.disagreement(for: .country) {
                        disagreementNote(clash)
                    }
                    if !binData.countryCode.isEmpty {
                        lookupRow("Code", codeDisplay(binData), monospaced: true)
                    }
                    if !binData.currency.isEmpty {
                        lookupRow("Currency", binData.currency, monospaced: true)
                    }
                    if !binData.continent.isEmpty {
                        votedRow(.continent, in: binData, value: binData.continentName)
                    }
                    if !binData.dialCode.isEmpty {
                        lookupRow("Dialling code", binData.dialCode, monospaced: true)
                    }
                }
            }
        } else {
            Section {
                if isRefreshingBIN || card.binData == nil {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Looking up this card's range…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    // Honest about having nothing rather than spinning forever:
                    // every provider was asked and none knew this range.
                    VStack(alignment: .leading, spacing: 6) {
                        Label("No details found for BIN \(card.binPrefix)", systemImage: "questionmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("None of the lookup sources recognised this card range. Refresh to ask again — it costs nothing.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            } header: {
                lookupHeader
            }
        }
    }

    private func lookupRow(_ label: String, _ value: String, monospaced: Bool) -> some View {
        LabeledContent(label) {
            Text(value)
                .font(monospaced ? .system(.subheadline, design: .monospaced) : .subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var lookupHeader: some View {
        HStack {
            Text("What The Lookup Knows")
            Spacer()
            Button {
                refreshBINData()
            } label: {
                if isRefreshingBIN {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .labelStyle(.titleAndIcon)
                }
            }
            .disabled(isRefreshingBIN)
            .textCase(nil)
        }
    }

    /// "Agreed by 3 sources: handyapi, wellcart, antipublic" under the card facts.
    private func sourcesFooter(_ binData: BINDetails) -> String {
        let list = binData.sources.joined(separator: ", ")
        let verb = binData.hasDisagreements ? "Decided by a vote of" : "Agreed by"
        return "\(verb) \(binData.respondents) sources: \(list)"
    }

    /// A detail row that also says which lookup source supplied it.
    ///
    /// Where the sources contradicted each other, the losing answers are printed
    /// underneath: a bank name that looks wrong can then be traced to whoever said
    /// it, instead of being an anonymous mistake the app appears to have invented.
    @ViewBuilder
    private func votedRow(_ field: BINField, in binData: BINDetails, value: String) -> some View {
        LabeledContent(field.title) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(value)
                    .font(.subheadline)
                let source = binData.source(for: field)
                if !source.isEmpty {
                    Text(source)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        if let clash = binData.disagreement(for: field) {
            disagreementNote(clash)
        }
    }

    private func disagreementNote(_ clash: BINDisagreement) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "arrow.triangle.branch")
                .font(.caption2)
                .foregroundStyle(.orange)
            Text("Sources disagreed — also seen as \(clash.rejectedSummary)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// credit / debit / prepaid, with prepaid noted when the type does not say so.
    private func typeDisplay(_ binData: BINDetails) -> String {
        var text = binData.type.capitalized
        if binData.isPrepaid == true, !binData.type.lowercased().contains("prepaid") {
            text += " · Prepaid"
        }
        return text
    }

    private func codeDisplay(_ binData: BINDetails) -> String {
        binData.countryCodeAlpha3.isEmpty
            ? binData.countryCode
            : "\(binData.countryCode) · \(binData.countryCodeAlpha3)"
    }

    /// These APIs return bare hostnames, which `URL` alone will not open.
    private func issuerLink(_ raw: String) -> URL? {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return URL(string: raw)
        }
        return URL(string: "https://\(raw)")
    }

    private func refreshBINData() {
        isRefreshingBIN = true
        Task {
            await card.loadBINData(forceRefresh: true)
            vm.persistCards()
            isRefreshingBIN = false
        }
    }

    // MARK: - Import notes

    /// Anything the importer had to fix or flag on this card.
    @ViewBuilder
    private var importNotesSection: some View {
        if let info = card.importInfo, info.hasAnything {
            Section("How It Arrived") {
                if info.repairedCheckDigit, !info.originalNumber.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Last digit rebuilt", systemImage: "wrench.adjustable.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.blue)
                        HStack(spacing: 6) {
                            Text(CardDigits.grouped(info.originalNumber))
                                .strikethrough()
                                .foregroundStyle(.tertiary)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                            Text(card.displayNumber)
                                .foregroundStyle(.blue)
                        }
                        .font(.system(.caption, design: .monospaced))
                        Text("Excel had zeroed the checksum digit. It was recalculated from the other digits, not guessed.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if info.failsChecksum {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Fails the card checksum", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                        Text("The number does not satisfy its own check digit, so it is very likely mistyped somewhere. A check on it will probably cost a search and tell you nothing.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(Array(info.warnings.enumerated()), id: \.offset) { entry in
                    Text(entry.element)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !info.sourceName.isEmpty {
                    LabeledContent("Source file", value: info.sourceName)
                        .font(.caption)
                }
            }
        }
    }

    // MARK: - History

    @ViewBuilder
    private var historySection: some View {
        if !card.testResults.isEmpty {
            Section("Every Attempt") {
                ForEach(card.testResults) { result in
                    HStack(spacing: 10) {
                        Image(systemName: historyIcon(result))
                            .foregroundStyle(historyColor(result))
                            .font(.subheadline)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(historyLabel(result))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(historyColor(result))
                                Text(result.formattedDuration)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Text(result.formattedDate)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            if let route = result.route {
                                routeTag(route)
                            }
                            if let summary = result.technicalSummary, !summary.isEmpty {
                                Text(summary)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            if let err = result.errorMessage {
                                Text(err)
                                    .font(.caption2)
                                    .foregroundStyle(historyColor(result))
                                    .lineLimit(2)
                            }
                        }

                        Spacer()
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    /// The route this attempt actually went out on.
    ///
    /// Amber and spelled out when it took a fallback, quiet when it did not:
    /// allowing a fallback is only honest if the results that took one are
    /// obvious at a glance, without having to read anything.
    private func routeTag(_ route: RouteStamp) -> some View {
        HStack(spacing: 4) {
            Image(systemName: route.isPreferred ? "lock.shield.fill" : "arrow.triangle.branch")
                .font(.system(size: 9, weight: .bold))
            Text(route.isPreferred ? route.label : "\(route.mode.shortName) unavailable — sent \(route.label)")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(route.isPreferred ? Color(red: 0.16, green: 0.30, blue: 0.29) : Color(red: 0.78, green: 0.55, blue: 0.16))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            (route.isPreferred ? Color(red: 0.16, green: 0.30, blue: 0.29) : Color(red: 0.78, green: 0.55, blue: 0.16))
                .opacity(0.12),
            in: Capsule()
        )
        .accessibilityLabel(route.isPreferred
            ? "Sent over \(route.label)"
            : "\(route.mode.displayName) was unavailable, so this went over \(route.label)")
    }

    private func historyIcon(_ result: CardTestResult) -> String {
        if result.requeued { return "arrow.uturn.backward.circle.fill" }
        return result.success ? "checkmark.circle.fill" : "xmark.circle.fill"
    }

    private func historyColor(_ result: CardTestResult) -> Color {
        if result.requeued { return .orange }
        return result.success ? .green : .red
    }

    private func historyLabel(_ result: CardTestResult) -> String {
        if result.requeued { return "No verdict — requeued" }
        return result.success ? "Passed" : "Failed"
    }

    // MARK: - Provenance

    private var provenanceSection: some View {
        Section("Record") {
            LabeledContent("Added") {
                Text(card.addedAt, style: .date)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let lastTest = card.lastTestedAt {
                LabeledContent("Last checked") {
                    Text(CardAge.text(since: lastTest))
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent("Status") {
                HStack(spacing: 5) {
                    Circle()
                        .fill(card.status.color)
                        .frame(width: 7, height: 7)
                    Text(card.status.rawValue)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if card.isExpired {
                Label("This card's expiry date has passed", systemImage: "calendar.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - The card face

/// The card as a compact reference strip, every part of it tappable.
///
/// Deliberately about half the height of the slab it replaces. The old one was
/// 180 points of gradient that pushed the billing details — the thing people
/// actually came for — off the bottom of the screen on a small phone.
struct CardFaceStrip: View {
    let vm: AutomationViewModel
    let card: TestCard
    let flag: String
    let country: String
    let bank: String
    let onCopy: (String, String) -> Void

    private var primaryInk: Color {
        card.prestige == .none ? .white : CardPrestigePalette.lettering
    }

    private var secondaryInk: Color {
        card.prestige == .none ? .white.opacity(0.85) : CardPrestigePalette.lettering.opacity(0.78)
    }

    private var tertiaryInk: Color {
        card.prestige == .none ? .white.opacity(0.55) : CardPrestigePalette.lettering.opacity(0.6)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: card.brand.iconName)
                    .font(.title3)
                    .foregroundStyle(primaryInk)

                if !flag.isEmpty {
                    Text(flag)
                        .font(.subheadline)
                        .fixedSize()
                }

                Text(bank.isEmpty ? card.brand.rawValue : bank)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                statusPip
            }

            HStack(alignment: .center, spacing: 8) {
                FlowLayout(spacing: 6, lineSpacing: 4) {
                    BINIncompatibilityBadge(bin: card.binPrefix, onDarkPlate: true)

                    if !card.combinedTallyText.isEmpty {
                        Text(card.combinedTallyText)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(secondaryInk)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                CardActionButtons(
                    vm: vm,
                    card: card,
                    wayAmountOverride: card.needsPayWayVerify ? .twenty : nil
                )
            }

            // Under the result, never beside it. A badge that sits level with
            // the status pip gets read as a second verdict, which is precisely
            // what these are not.
            CardOutcomeBadgeRow(card: card, vm: vm)

            Button {
                onCopy("card number", card.number)
            } label: {
                Text(groupedNumber)
                    .font(.system(size: 21, weight: .semibold, design: .monospaced))
                    .foregroundStyle(primaryInk)
                    .tracking(1.2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)

            HStack(alignment: .bottom, spacing: 22) {
                faceField("EXPIRES", card.formattedExpiry, copyLabel: "expiry")
                faceField("CVV", card.cvv, copyLabel: "security code")

                Spacer(minLength: 0)

                if !country.isEmpty {
                    Text(country.uppercased())
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(0.8)
                        .foregroundStyle(tertiaryInk)
                        .lineLimit(1)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                LinearGradient(
                    colors: card.prestige == .none
                        ? [card.brand.color, card.brand.color.opacity(0.55)]
                        : [CardPrestigePalette.diamondLight, CardPrestigePalette.diamond, CardPrestigePalette.diamondDeep],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                // A soft highlight running off the top corner, so the strip reads
                // as a surface catching light rather than a flat coloured box.
                RadialGradient(
                    colors: [.white.opacity(0.22), .clear],
                    center: .topTrailing,
                    startRadius: 4,
                    endRadius: 220
                )
            }
        }
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
        .overlay {
            if card.prestige == .onFire {
                FlameBorder(burst: false)
                    .clipShape(.rect(cornerRadius: 14, style: .continuous))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(card.prestige == .none ? .white.opacity(0.16) : CardPrestigePalette.diamondDeep.opacity(0.7), lineWidth: card.prestige == .none ? 0.5 : 1.4)
        )
    }

    private var statusPip: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(card.status.color)
                .frame(width: 6, height: 6)
            Text(card.status.rawValue.uppercased())
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .tracking(0.5)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.black.opacity(0.22), in: Capsule())
    }

    private func faceField(_ label: String, _ value: String, copyLabel: String) -> some View {
        Button {
            onCopy(copyLabel, value)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .tracking(0.7)
                    .foregroundStyle(tertiaryInk)
                Text(value)
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .foregroundStyle(primaryInk)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// Grouped in fours, like every other place this app shows a number.
    ///
    /// This used to give Amex its printed 4-6-5. It no longer does, and that is the
    /// point: grouping is only useful if the shape is the same on the card page, in
    /// the list and on the notch, and a number that regroups itself between screens
    /// is harder to read back than one grouped slightly differently from the
    /// plastic. See `CardDigits.grouped`.
    private var groupedNumber: String {
        card.displayNumber
    }
}

struct StatItem: View {
    let value: String
    let label: String
    let color: Color

    var body: some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(.title3, design: .monospaced, weight: .bold))
                .foregroundStyle(color)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
