import SwiftUI

/// Card tokenisation / Pay Advantage money settings.
struct SettingsMoneySection: View {
    @Bindable var vm: AutomationViewModel
    @Binding var showTokenisePurgeConfirmation: Bool

    @State private var payAlias: String = PayAdvantageStore.alias
    @State private var payUsername: String = PayAdvantageStore.username
    @State private var payPassword: String = PayAdvantageStore.password
    @State private var isCheckingUnclearMoney: Bool = false
    @State private var capSolverKeyValue: String = CapSolverKeyStore.display()
    @State private var capSolverKeyDraft: String = ""
    @State private var showCapSolverKeyEditor: Bool = false

    var body: some View {
        tokenisationSection
        capSolverSection
    }

    private var capSolverSection: some View {
        Section {
            Button {
                capSolverKeyDraft = ""
                showCapSolverKeyEditor = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.shield")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(capSolverKeyValue.isEmpty ? "Add CapSolver API Key" : "CapSolver API Key")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text(capSolverKeyValue.isEmpty
                             ? "Auto-solves PayWay / BoatFacts Turnstile so runs don’t stop for a person"
                             : "Saved — Turnstile is solved automatically when CapSolver answers")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if !capSolverKeyValue.isEmpty {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
            }
            if !capSolverKeyValue.isEmpty {
                Button(role: .destructive) {
                    CapSolverKeyStore.clear()
                    capSolverKeyValue = ""
                    vm.log("Removed CapSolver API key — robot checks fall back to person handoff", level: .info)
                } label: {
                    Label("Remove CapSolver key", systemImage: "key.slash")
                }
            }
        } header: {
            Text("Turnstile Auto-Solve")
        } footer: {
            Text("Uses CapSolver’s AntiTurnstileTaskProxyLess API (best GitHub/production option for always-on Cloudflare Turnstile). Key stays in the device Keychain. Without a key, PayWay and BoatFacts still hand the live page to you.")
        }
        .sheet(isPresented: $showCapSolverKeyEditor) {
            NavigationStack {
                List {
                    Section {
                        SecureField("Paste CapSolver API key", text: $capSolverKeyDraft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                    } footer: {
                        Text("Create a key at capsolver.com. Tokens are requested only when a Turnstile widget is on the payment page.")
                    }
                }
                .navigationTitle("CapSolver")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showCapSolverKeyEditor = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            if CapSolverKeyStore.save(capSolverKeyDraft) {
                                capSolverKeyValue = CapSolverKeyStore.display()
                                vm.log("Saved CapSolver API key — Turnstile auto-solve is on", level: .success)
                            } else {
                                vm.log("CapSolver key could not be saved to the keychain", level: .error)
                            }
                            showCapSolverKeyEditor = false
                        }
                        .fontWeight(.semibold)
                        .disabled(capSolverKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private var tokenisationSection: some View {
        Section {
            WayAmountControlRow(vm: vm, prompt: "PayWay charges")

            Toggle(isOn: $vm.doubleCheckFailedWithTokenise) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Confirm Verdicts With Tokenise")
                            .font(.body)
                        Text("Confirms PPSR, BoatFacts and declined PayWay verdicts at $0 before they settle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.orange)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.doubleCheckFailedWithTokenise)
            .onChange(of: vm.doubleCheckFailedWithTokenise) { _, isOn in
                vm.log(
                    isOn
                        ? "Tokenise confirmation on — verdicts are confirmed with the payment service at $0"
                        : "Tokenise confirmation off — verdicts stand on their own, and standalone Tokenise mode is available",
                    level: .info
                )
            }

            if vm.doubleCheckFailedWithTokenise {
                doubleCheckTimingPicker
            }

            // Hidden rather than disabled while the double-check owns the payment
            // service. A switch you can see but not press invites the question
            // "why not?"; a switch that is simply not part of this mode does not.
            if !vm.doubleCheckFailedWithTokenise {
                Toggle(isOn: $vm.tokeniseModeEnabled) {
                    HStack(spacing: 10) {
                        Image(systemName: "creditcard.viewfinder")
                            .foregroundStyle(.mint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Tokenise Instead of PPSR")
                                .font(.body)
                            Text("Every card action stores the card with the payment service")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .tint(.mint)
                .sensoryFeedback(.impact(weight: .light), trigger: vm.tokeniseModeEnabled)
                .onChange(of: vm.tokeniseModeEnabled) { _, isOn in
                    vm.log(
                        isOn
                            ? "Tokenise mode on — runs store cards with Pay Advantage instead of checking PPSR"
                            : "Tokenise mode off — runs are PPSR checks again",
                        level: .info
                    )
                }

            }

            // The hull-report mode and its results. BoatFacts never touches
            // the payment service's own credentials, so the toggle is not
            // hidden behind the double-check the way the tokenise one is —
            // the two modes simply cannot be on at once.
            Toggle(isOn: $vm.boatFactsCheckEnabled) {
                HStack(spacing: 10) {
                    Image(systemName: "sailboat.fill")
                        .foregroundStyle(.cyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BoatFacts Instead of PPSR")
                            .font(.body)
                        Text("Every card action buys the $15 hull report — each card gets its own page session and progress")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.cyan)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.boatFactsCheckEnabled)
            .onChange(of: vm.boatFactsCheckEnabled) { _, isOn in
                vm.log(
                    isOn
                        ? "BoatFacts mode on — runs buy the $15 hull report instead of checking PPSR"
                        : "BoatFacts mode off — runs are PPSR checks again",
                    level: .info
                )
            }

            // Whether a BoatFacts run shows itself. Headful is the default:
            // a run that buys real reports shows its page, and going quiet
            // is a choice made here or on the mode bar mid-run.
            Toggle(isOn: $vm.boatFactsHeadless) {
                HStack(spacing: 10) {
                    Image(systemName: "eye.slash")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Run BoatFacts Headless")
                            .font(.body)
                        Text(vm.boatFactsHeadless
                             ? "Page driven quietly — proof screenshots + Live Activity still record every report; live watch sheet stays hidden"
                             : "Runs show the page: live watch sheet and session panes on (proof photos always kept)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.orange)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.boatFactsHeadless)
            .onChange(of: vm.boatFactsHeadless) { _, isOn in
                vm.log(
                    isOn
                        ? "BoatFacts runs are headless — the page is driven invisibly"
                        : "BoatFacts runs are headful — the live watch is back",
                    level: .info
                )
            }

            NavigationLink {
                BoatFactsResultsView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sailboat")
                        .foregroundStyle(.cyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BoatFacts Results")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text(vm.boatFactsRecords.isEmpty
                             ? "No reports recorded yet"
                             : "\(vm.boatFactsRecords.count) report\(vm.boatFactsRecords.count == 1 ? "" : "s") recorded")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            NavigationLink {
                TokeniseResultsView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "list.bullet.clipboard")
                        .foregroundStyle(.mint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tokenise Results")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text(vm.tokenisationRecords.isEmpty
                             ? "Nothing recorded yet"
                             : "\(vm.tokenisationRecords.count) attempt\(vm.tokenisationRecords.count == 1 ? "" : "s") recorded")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            NavigationLink {
                PayWayTroubleshootView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "stethoscope")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Troubleshoot PayWay")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text("Test each part of the payment path separately — the checks pay nothing, and can prove a payment completes on request")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            NavigationLink {
                BoatFactsTroubleshootView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sailboat.circle")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Troubleshoot BoatFacts")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text("Test each part of the hull-report path separately — the checks pay nothing, and let you select a card to prove a real $15.00 check completes end to end")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            NavigationLink {
                WayResultsView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "dollarsign.square")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PayWay Results")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text(vm.wayPaymentRecords.isEmpty
                             ? "No payments recorded yet"
                             : "\(vm.wayPaymentRecords.count) payment\(vm.wayPaymentRecords.count == 1 ? "" : "s") recorded")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            TextField("Alias", text: $payAlias)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onChange(of: payAlias) { _, value in
                    PayAdvantageStore.saveAlias(value)
                }

            TextField("Username", text: $payUsername)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onChange(of: payUsername) { _, value in
                    PayAdvantageStore.saveUsername(value)
                }

            SecureField("Password", text: $payPassword)
                .onChange(of: payPassword) { _, value in
                    PayAdvantageStore.savePassword(value)
                }

            TextField("Service Address", text: Binding(
                get: { vm.payBaseURL },
                set: {
                    vm.payBaseURL = $0
                    PayAdvantageStore.baseURL = $0
                }
            ))
            .keyboardType(.URL)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)

            TextField("Customer Code", text: Binding(
                get: { vm.payCustomerCode },
                set: {
                    // Upper-cased on the way in, because the code is always
                    // capitals and typing it in lower case is the easiest way
                    // to be refused by the service on every single card.
                    let tidied = $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    vm.payCustomerCode = tidied
                    PayAdvantageStore.customerCode = tidied
                }
            ))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .font(.system(.body, design: .monospaced))

            customerCodeNote
            serviceAddressNote
            checkUnclearMoneyRow
            testSuiteLink
            purgeHistoryButton
        } header: {
            Text("Card Tokenisation")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if vm.doubleCheckFailedWithTokenise {
                    Text("Every PPSR check, BoatFacts check, and declined PayWay payment is followed by a $0 tokenise confirmation (no capture, no fees). If a PPSR or BoatFacts check fails — or PayWay declines — yet the bank accepts the card, it moves to Needs PayWay Verify ($20 default) rather than being written off; a paid Verify returns it to Working and remembers its BIN incompatibility for that register.")
                    Text("If a PPSR pass is refused by the bank, the card is badged \(RetestMark.badge) and re-queued for a second PPSR report. If both a register check and the bank refuse a card, a death certificate opens: run the other register on the card yourself — the Verify via BoatFacts / Verify via PPSR actions — and both registers failing certifies the card dead (and moves it to Removed when Remove Verified Fails is on). No check ever starts another register's run automatically.")
                    Text("While this is on, the payment service is dedicated to confirmation: standalone Tokenise mode and manual Pay Advantage charges/holds are hidden so nothing else spends against the card. Turning it off restores standalone Tokenise mode.")
                } else {
                    Text("When on, every card action — batch runs, single-card tests, the one-press chain and auto-run after import — stores the card with the payment service instead of running a PPSR report. Cards go one at a time, each with its own reference, at a zero amount with capture and fee pass-on off: nothing is ever charged.")
                }
                Text("Login details are kept in the device Keychain and never written into a settings file or a log. The sandbox service address is prefilled; point it at a live account when you are ready.")
            }
        }
    }

    /// When the second opinions happen.
    private var doubleCheckTimingPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("When", selection: $vm.doubleCheckTiming) {
                ForEach(DoubleCheckTiming.allCases) { timing in
                    Text(timing.label).tag(timing)
                }
            }
            .pickerStyle(.segmented)

            Text(vm.doubleCheckTiming.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("A card tested on its own — from its page, a swipe, or the one-press check — is always double-checked straight away.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    /// Says whether the customer code could possibly work, before a run finds
    /// out the hard way.
    ///
    /// This field used to ship holding `customer_1`, which cannot be a Pay
    /// Advantage customer code. Every request carrying it would have been
    /// refused before reaching a bank, and those refusals were filed against
    /// the cards as declines — so one bad default could mark a whole library
    /// dead. Now it says so here instead.
    @ViewBuilder
    private var customerCodeNote: some View {
        if let complaint = PayAdvantageStore.customerCodeComplaint(vm.payCustomerCode) {
            Label(complaint, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(MoneyTint.declined)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Label(
                "Customer \(vm.payCustomerCode) will be charged against "
                    + PayAdvantageStore.hostLabel(vm.payBaseURL) + ".",
                systemImage: "checkmark.seal.fill"
            )
            .font(.caption)
            .foregroundStyle(MoneyTint.captured)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Settles every unclear money answer in one tap, wherever its card is.
    ///
    /// An unclear charge is recorded and then waited on — the money may already
    /// have moved, and only a status check ever finds out. That check existed
    /// only on the card's own detail page, one row at a time; after a run that
    /// dropped out mid-flight there can be several of these scattered across
    /// the library. This is the same check, for all of them, in the one place
    /// the login and address they will use are also set.
    private var checkUnclearMoneyRow: some View {
        let unclear = MoneyLedger.shared.unclearActions
        return Button {
            guard !isCheckingUnclearMoney else { return }
            isCheckingUnclearMoney = true
            Task {
                let settled = await MoneyLedger.shared.checkAllUnclear(using: vm.makeMoneyService())
                vm.log(
                    settled == 0
                        ? "No unclear payment answer settled — the service had nothing new to say"
                        : "Settled \(settled) unclear payment answer\(settled == 1 ? "" : "s") by asking the service",
                    level: settled > 0 ? .success : .info
                )
                isCheckingUnclearMoney = false
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text(unclear.isEmpty ? "No Unclear Payment Answers" : "Check \(unclear.count) Unclear Payment Answer\(unclear.count == 1 ? "" : "s")")
                        .font(.body)
                    Text(unclear.isEmpty
                         ? "Every charge, hold and capture has a clear answer"
                         : "Asks the service what really happened — never re-sends anything")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if isCheckingUnclearMoney {
                    ProgressView()
                }
            }
        }
        .disabled(unclear.isEmpty || isCheckingUnclearMoney)
    }

    /// Runs the payment code against its own rules, on demand.
    ///
    /// The written test files cannot be executed on the machine that builds
    /// this app, so this screen is the only place any of it is ever actually
    /// run — and it can be pointed at the live gateway by whoever owns the
    /// account, which no test file could do.
    private var testSuiteLink: some View {
        NavigationLink {
            PayAdvantageTestSuiteView()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checklist")
                    .foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("API Test Suite")
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text("Proves every verdict, request and money rule against \(PayAdvantageStore.hostLabel(vm.payBaseURL))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// Throws away every stored-card verdict on the device.
    ///
    /// Here rather than on the results screen because it is not a way to tidy a
    /// list — it is the answer to "I no longer trust any of these", and it
    /// belongs beside the login and the address that produced them.
    private var purgeHistoryButton: some View {
        Button(role: .destructive) {
            showTokenisePurgeConfirmation = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "trash")
                    .foregroundStyle(MoneyTint.declined)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Delete Tokenise History")
                        .font(.body)
                        .foregroundStyle(MoneyTint.declined)
                    Text(purgeHistorySubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
        }
        .disabled(vm.tokenisationRecords.isEmpty && vm.lastTokenisationPurge == nil)
    }

    /// Says what is there to delete, or what the last delete took.
    private var purgeHistorySubtitle: String {
        if let report = vm.lastTokenisationPurge, vm.tokenisationRecords.isEmpty {
            return report.isEmpty ? "Nothing to delete" : report.summary
        }
        let count = vm.tokenisationRecords.count
        guard count > 0 else { return "Nothing recorded to delete" }
        return "Clears \(count) attempt\(count == 1 ? "" : "s"), the stored codes on your cards, and their history rows"
    }

    /// Which server everything is actually hitting, said plainly.
    ///
    /// Read-only on purpose: the address is edited in the field directly above,
    /// and this is here so that the answer to "where is my money going?" is
    /// never something anybody has to work out from a URL.
    private var serviceAddressNote: some View {
        let address = vm.payBaseURL
        let isSandbox = PayAdvantageStore.isSandbox(address)
        return HStack(spacing: 10) {
            Image(systemName: isSandbox ? "testtube.2" : "exclamationmark.shield.fill")
                .font(.title3)
                .foregroundStyle(isSandbox ? Color.teal : MoneyTint.declined)
            VStack(alignment: .leading, spacing: 2) {
                Text(isSandbox ? "Test service" : "Live service")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSandbox ? Color.primary : MoneyTint.declined)
                Text("Charges, holds, captures and releases all go to \(PayAdvantageStore.hostLabel(address)) against \(vm.payCustomerCode).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The two reader choices that belong to the user.
    ///
    /// Both sit next to the one-press screen check they govern rather than in a
    /// privacy section of their own, because they are only meaningful alongside the
    /// reader — and a switch filed somewhere thematic but unfindable is a switch
    /// nobody ever turns.

}
