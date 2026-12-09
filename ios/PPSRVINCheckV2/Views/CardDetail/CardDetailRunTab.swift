import SwiftUI

/// Run / verify / evidence actions for one card.
struct CardDetailRunTab: View {
    let card: TestCard
    let vm: AutomationViewModel
    @Binding var showingEvidence: Bool
    @Binding var showDeleteConfirm: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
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
        evidenceSection
        runSection
    }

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
                Label("Move to Removed", systemImage: "trash")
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
                // Hidden when the alternative register is BIN-blocked — the
                // VM would only log and return, which looks like a dead button.
                if canOfferAlternativeVerify {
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
            }
            .padding(.vertical, 4)
        }
    }

    /// True when the alternative-register button can actually start a run.
    private var canOfferAlternativeVerify: Bool {
        let alternative: RegisterTest = switch card.verifyFailedRegister {
        case .ppsr: .boatFacts
        case .boatFacts, nil: .ppsr
        }
        return !BINCompatibilityStore.shared.isIncompatible(bin: card.binPrefix, with: alternative)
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


}
