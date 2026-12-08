import SwiftUI
import Network

/// The chip on the home screen: always shows how outbound traffic is routed.
///
/// One line, deliberately — the sheet behind it holds the detail. The dot
/// carries the state: pine while the chosen route is carrying traffic, amber
/// while it is being re-established or a fallback is in use, quiet grey for
/// Direct, and rust only when Strict is actually refusing to send anything.
///
/// Amber rather than rust for a fallback on purpose. Nothing is broken in that
/// state — work is still going out and the results are labelled — so the chip
/// must not read as an emergency mid-run.
struct NetworkStatusChip: View {
    @State private var network = NetworkController.shared
    @State private var pulse: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Circle()
                    .fill(stateColor)
                    .frame(width: 8, height: 8)
                    .overlay {
                        // A quiet pulse while the app is working to get the chosen
                        // route back, so recovery is visible without a banner.
                        if isRecovering {
                            Circle()
                                .stroke(stateColor.opacity(0.6), lineWidth: 1.5)
                                .scaleEffect(pulse ? 2.1 : 1)
                                .opacity(pulse ? 0 : 0.9)
                        }
                    }
                Text(network.chipText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(stateColor)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            .overlay {
                Capsule().strokeBorder(stateColor.opacity(0.25), lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.25), value: network.chipText)
        .onChange(of: isRecovering) { _, recovering in
            pulse = false
            guard recovering else { return }
            withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
        .accessibilityLabel("Connection: \(network.chipText)")
        .accessibilityHint("Opens the connection settings")
    }

    private var isRecovering: Bool {
        switch network.routeHealth {
        case .recovering, .fallback: true
        case .preferred, .blocked: false
        }
    }

    private var stateColor: Color {
        switch network.routeHealth {
        case .preferred:
            network.mode == .direct
                ? Color(.systemGray)
                : ConsoleTheme.routePreferred
        case .recovering, .fallback:
            ConsoleTheme.routeFallback
        case .blocked:
            ConsoleTheme.danger
        }
    }
}

/// The connection sheet: one status line, the four-way control, and only the
/// fields for the mode that is picked.
struct ConnectionSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var network = NetworkController.shared
    @State private var exitGuard = ExitCountryGuard.shared

    // Local drafts, committed deliberately. Binding straight to the controller
    // would restart the route on every keystroke.
    @State private var socksHostDraft: String = ""
    @State private var socksPortDraft: String = ""
    @State private var socksUserDraft: String = ""
    @State private var socksPasswordDraft: String = ""
    @State private var socksPasteDraft: String = ""
    @State private var socksPastePreview: SocksProxyPaste?
    @State private var socksPasteError: String?
    @State private var accountDraft: String = ""
    @State private var customResolverURL: String = ""

    @State private var exportFile: ExportShareFile?
    @State private var exportError: String?
    @State private var settingsError: String?
    @State private var showExportBusy: Bool = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if network.isSafeStartActive {
                        SafeStartBanner()
                    }
                    statusBanner
                    modePicker
                    modeDetails
                    strictSection
                }
                .padding(.horizontal)
                .padding(.bottom, 28)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: network.mode) {
                loadDrafts()
                if network.mode == .mullvad, network.relays.isEmpty {
                    await network.fetchRelays()
                }
            }
            .sheet(item: $exportFile) { file in
                ShareSheet(items: [file.url]) {
                    try? FileManager.default.removeItem(at: file.url)
                    exportFile = nil
                }
            }
            .alert(
                "Connection Settings",
                isPresented: Binding(
                    get: { settingsError != nil },
                    set: { if !$0 { settingsError = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(settingsError ?? "")
            }
            .alert(
                "Could Not Export",
                isPresented: Binding(
                    get: { exportError != nil },
                    set: { if !$0 { exportError = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportError ?? "")
            }
        }
        .presentationDetents([.medium, .large])
        .presentationContentInteraction(.scrolls)
    }

    // MARK: - Status banner

    private var statusBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: bannerSymbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(bannerColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(bannerTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(bannerDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                Spacer(minLength: 0)
            }

            // What is carrying traffic right now, next to what was asked for.
            // The whole bargain of allowing a fallback is that this line never
            // lets the two be confused.
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.caption2)
                    .foregroundStyle(bannerColor)
                Text(network.liveRouteLine)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if network.isOnFallback {
                directFallbackChip
            }

            exitCountryRow
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bannerColor.opacity(0.09), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(bannerColor.opacity(0.3), lineWidth: 1)
        }
        .animation(.easeInOut(duration: 0.25), value: network.liveRouteLine)
    }

    /// Which country this connection is actually leaving from.
    ///
    /// The one line in this sheet that answers the question PPSR cares about.
    /// Every other line here describes the route the app chose; this one
    /// describes the address a report arrives from, which on a proxy route is a
    /// different thing entirely.
    private var exitCountryRow: some View {
        HStack(spacing: 6) {
            Image(systemName: exitSymbol)
                .font(.caption2)
                .foregroundStyle(exitTint)
            Text(exitLine)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button {
                Task { await exitGuard.read(maxAge: 0) }
            } label: {
                if exitGuard.isChecking {
                    ProgressView().controlSize(.mini)
                } else {
                    Text("Check")
                        .font(.caption2.weight(.semibold))
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(ConsoleTheme.process)
            .disabled(exitGuard.isChecking)
        }
        .task {
            await exitGuard.read()
        }
    }

    private var exitLine: String {
        guard let reading = exitGuard.reading else {
            return exitGuard.isChecking ? "Checking where traffic leaves from…" : "Exit country not checked yet"
        }
        return "Exit: \(reading.sheetLine)"
    }

    private var exitSymbol: String {
        switch exitGuard.reading?.verdict {
        case .australia: "globe.asia.australia.fill"
        case .elsewhere: "exclamationmark.triangle.fill"
        case .unknown, nil: "questionmark.circle"
        }
    }

    private var exitTint: Color {
        switch exitGuard.reading?.verdict {
        case .australia: ConsoleTheme.process
        case .elsewhere: ConsoleTheme.routeFallback
        case .unknown, nil: Color.secondary
        }
    }

    /// Explicit chip when traffic is on the phone's own network as a fallback.
    private var directFallbackChip: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.uturn.backward")
                .font(.caption2.weight(.bold))
            Text("Direct fallback")
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(ConsoleTheme.routeFallback)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(ConsoleTheme.routeFallback.opacity(0.14), in: Capsule())
        .overlay {
            Capsule().strokeBorder(ConsoleTheme.routeFallback.opacity(0.35), lineWidth: 1)
        }
        .accessibilityLabel("On Direct fallback")
    }

    private var bannerTitle: String {
        switch network.routeHealth {
        case .preferred: "On the route you picked"
        case .recovering: "Reconnecting — work continues"
        case .fallback: "On a fallback — results are tagged"
        case .blocked: "Strict is blocking — nothing is sent"
        }
    }

    private var bannerDetail: String {
        switch network.routeHealth {
        case .preferred:
            return network.gate.detail
        case .recovering(let reason):
            return reason
        case .fallback(let reason):
            return "\(reason) — still retrying it in the background."
        case .blocked(let reason):
            return reason
        }
    }

    private var bannerSymbol: String {
        switch network.routeHealth {
        case .preferred: "checkmark.shield.fill"
        case .recovering: "arrow.triangle.2.circlepath"
        case .fallback: "arrow.triangle.branch"
        case .blocked: "xmark.shield.fill"
        }
    }

    private var bannerColor: Color {
        switch network.routeHealth {
        case .preferred: ConsoleTheme.routePreferred
        case .recovering, .fallback: ConsoleTheme.routeFallback
        case .blocked: ConsoleTheme.danger
        }
    }

    // MARK: - Strict

    private var strictSection: some View {
        sectionCard("Strict") {
            Toggle(isOn: $network.isStrict) {
                Text("Only send on the route I picked")
                    .font(.subheadline)
            }
            .tint(ConsoleTheme.danger)

            Text(network.isStrict
                ? "On: nothing is sent unless \(network.mode.displayName) is proven, and a run will not start without it. A drop stops the run."
                : "Off: a drop never stops a run. Work continues on the phone's own network, every result it carries is tagged as a fallback, and \(network.mode.displayName) is re-established in the background.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            if network.mode == .direct {
                Text("Direct has nothing to fall back to, so this changes nothing while it is the chosen route.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Mode picker

    private var modePicker: some View {
        VStack(spacing: 10) {
            Picker("Route", selection: $network.mode) {
                ForEach(NetworkMode.allCases) { mode in
                    Text(network.pickerLabel(for: mode)).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                Image(systemName: network.mode.symbolName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(network.mode.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if network.mode == .encryptedDNS && network.isEncryptedDNSExperimental {
                Text("Experimental until this phone completes three clean launches on Encrypted DNS. The tag clears itself.")
                    .font(.caption2)
                    .foregroundStyle(ConsoleTheme.routeFallback)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Per-mode sections

    @ViewBuilder
    private var modeDetails: some View {
        switch network.mode {
        case .direct:
            directSection
        case .encryptedDNS:
            dnsSection
        case .socks5:
            socksSection
        case .mullvad:
            mullvadSection
        }
    }

    private var directSection: some View {
        infoCard(
            title: "Nothing is added",
            body: "The browser, lookups, diagnostics and uploads all use the phone's own network, exactly as the system routes them."
        )
    }

    // MARK: DNS

    private var dnsSection: some View {
        VStack(spacing: 12) {
            sectionCard("Resolver") {
                // A link rather than a menu: 26 resolvers with a city, a filter
                // and a response time each is a screen, not a drop-down.
                NavigationLink {
                    DNSResolverListView()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: network.dnsRotates ? "arrow.triangle.2.circlepath" : "network")
                            .foregroundStyle(ConsoleTheme.process)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(network.dnsRotates ? "Rotating" : network.dnsResolver.name)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Text(resolverSummaryLine)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)

                if network.dnsRotates, network.enabledBuiltIns.count <= 1 {
                    Label(
                        network.enabledBuiltIns.isEmpty
                            ? "Every resolver is switched off — the route is blocked until one is turned back on"
                            : "Only one resolver is on, so there is nothing to rotate",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption2)
                    .foregroundStyle(.orange)
                } else if !network.dnsRotates, network.dnsResolver.isBuiltIn, network.health(for: network.dnsResolver).isDisabled {
                    // A pinned pick is still asked first even when a test switched
                    // it off, so the sheet says so rather than letting the list
                    // and the route quietly disagree.
                    Label(
                        "\(network.dnsResolver.name) failed its last test and is switched off for rotation. It is still asked first here — Try Again in the list, or pick another.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption2)
                    .foregroundStyle(.orange)
                }

                if !network.dnsResolver.isBuiltIn, !network.dnsRotates {
                    TextField("https://…/dns-query", text: $customResolverURL)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(applyCustomResolver)
                    Button("Use This Address", action: applyCustomResolver)
                        .font(.caption.weight(.semibold))
                        .disabled(customResolverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            testButton(title: "Test DNS", action: { await network.testDNS() })

            NavigationLink {
                DNSStressTestView()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundStyle(ConsoleTheme.process)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("DNS Stress Test")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text("Run the route many times over and see every cycle pass or fail")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
            }
        }
    }

    private var displayResolverURL: String {
        network.dnsResolver.url.replacingOccurrences(of: "https://", with: "")
    }

    /// The second line under the resolver pick: the pool for Rotate, the
    /// address otherwise.
    private var resolverSummaryLine: String {
        if network.dnsRotates {
            let on = network.enabledBuiltIns.count
            let all = DNSResolverPresets.builtIns.count
            return "Random pick per lookup · \(on) of \(all) resolvers on"
        }
        let resolver = network.dnsResolver
        guard resolver.isBuiltIn else { return displayResolverURL }
        var line = displayResolverURL
        if !resolver.location.isEmpty {
            line = "\(resolver.location) · \(line)"
        }
        return line
    }

    private func applyCustomResolver() {
        let resolver = DNSResolver(
            name: "Custom",
            url: customResolverURL.trimmingCharacters(in: .whitespacesAndNewlines),
            isBuiltIn: false
        )
        guard resolver.isValid else {
            settingsError = "Encrypted DNS requires a valid HTTPS address with a host."
            return
        }
        network.dnsResolver = resolver
    }

    // MARK: SOCKS5

    private var socksSection: some View {
        VStack(spacing: 12) {
            sectionCard("Proxy") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Paste")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField("host:port or socks5://…", text: $socksPasteDraft)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: socksPasteDraft) { _, value in
                            interpretSocksPaste(value)
                        }
                    if let socksPasteError {
                        Text(socksPasteError)
                            .font(.caption2)
                            .foregroundStyle(ConsoleTheme.danger)
                    }
                    if let preview = socksPastePreview {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Host \(preview.host)")
                            Text("Port \(preview.port)")
                            Text(preview.hasUsername ? "Username \(preview.username)" : "No username")
                            Text(preview.hasPassword ? "Password found" : "No password")
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        Button("Use This Proxy") {
                            applySocksPaste(preview)
                        }
                        .font(.caption.weight(.semibold))
                    }
                }

                LabeledField("Host") {
                    TextField("proxy.example.com", text: $socksHostDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                LabeledField("Port") {
                    TextField("1080", text: $socksPortDraft)
                        .keyboardType(.numberPad)
                }
                LabeledField("Username (optional)") {
                    TextField("username", text: $socksUserDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                LabeledField("Password (optional)") {
                    SecureField(network.hasSocksPassword ? "•••••• (saved)" : "password", text: $socksPasswordDraft)
                        .textContentType(.password)
                }
                HStack {
                    Button("Apply Proxy Settings", action: applySocks)
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .disabled(socksHostDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    if network.hasSocksPassword {
                        Button("Clear Password", role: .destructive, action: clearSocksPassword)
                            .font(.caption.weight(.semibold))
                    }
                }
            }

            testButton(title: "Test Connection", action: { await network.testSocks() })
        }
    }

    private func interpretSocksPaste(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            socksPastePreview = nil
            socksPasteError = nil
            return
        }
        switch SocksProxyPasteParser.parse(trimmed) {
        case .success(let parsed):
            socksPastePreview = parsed
            socksPasteError = nil
        case .failure(let failure):
            socksPastePreview = nil
            socksPasteError = failure.message
        }
    }

    private func applySocksPaste(_ paste: SocksProxyPaste) {
        socksHostDraft = paste.host
        socksPortDraft = String(paste.port)
        socksUserDraft = paste.username
        guard network.setSocksConfiguration(paste.configuration, password: paste.password) else {
            settingsError = "The proxy password could not be saved securely."
            return
        }
        socksPasswordDraft = ""
        socksPasteDraft = ""
        socksPastePreview = nil
        socksPasteError = nil
    }

    private func applySocks() {
        guard let port = Int(socksPortDraft), (1...65535).contains(port) else {
            settingsError = "Enter a port from 1 to 65535."
            return
        }
        let configuration = SocksConfig(
            host: socksHostDraft,
            port: port,
            username: socksUserDraft
        )
        let password = socksPasswordDraft.isEmpty ? nil : socksPasswordDraft
        guard network.setSocksConfiguration(configuration, password: password) else {
            settingsError = "The proxy password could not be saved securely."
            return
        }
        socksPasswordDraft = ""
    }

    private func clearSocksPassword() {
        guard network.setSocksConfiguration(network.socks, password: "") else {
            settingsError = "The saved proxy password could not be cleared."
            return
        }
        socksPasswordDraft = ""
    }

    // MARK: Mullvad

    private var mullvadSection: some View {
        VStack(spacing: 12) {
            sectionCard("Account") {
                LabeledField("Account number") {
                    SecureField("16-digit account number", text: $accountDraft)
                        .keyboardType(.numberPad)
                        .textContentType(.password)
                }
                HStack {
                    Button("Save Account", action: saveAccount)
                        .font(.caption.weight(.semibold))
                        .disabled(accountDraft.isEmpty)
                    if network.mullvadAccountNumber != nil {
                        Button("Clear Saved Account", role: .destructive, action: clearAccount)
                            .font(.caption.weight(.semibold))
                    }
                }
                Text("Stored in the Keychain, never in a settings file.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            sectionCard("Tunnel") {
                mullvadProofRow

                Button {
                    network.openMullvadApp()
                } label: {
                    actionLabel(
                        icon: "arrow.up.forward.app.fill",
                        title: "Open or Install Mullvad",
                        subtitle: "Shows Mullvad's official App Store page; switch to the app and connect to Australia"
                    )
                }
                .buttonStyle(PressableButtonStyle())

                Button {
                    Task { await network.recheck() }
                } label: {
                    actionLabel(
                        icon: "arrow.clockwise",
                        title: "Recheck",
                        subtitle: "Ask Mullvad's own check whether you are on their network in Australia"
                    )
                }
                .buttonStyle(PressableButtonStyle())
            }

            sectionCard("Australia servers") {
                relayPickerRow

                if network.isLoadingRelays {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else if network.relays.isEmpty {
                    Text("No relays loaded.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(network.relays.count) active relays loaded from Mullvad's live list.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button("Refresh Relay List") {
                    Task { await network.fetchRelays() }
                }
                .font(.caption.weight(.semibold))
                .disabled(network.isLoadingRelays)
            }

            sectionCard("WireGuard handout") {
                Text("Export a ready Australia config for the official WireGuard app — a real tunnel, just not one this app owns. Registers a new device each time.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    Task { await runExport() }
                } label: {
                    if showExportBusy {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("Export WireGuard Config")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                }
                .disabled(showExportBusy)
                .padding(.vertical, 6)
            }
        }
    }

    private var mullvadProofRow: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: mullvadProofIsValid ? "checkmark.seal.fill" : "xmark.seal.fill")
                .foregroundStyle(mullvadProofIsValid ? ConsoleTheme.process : .secondary)
            if let proof = network.lastProof {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Exit: \(proof.exitLine)")
                        .font(.subheadline.weight(.medium))
                    Text("\(proof.ip) · checked \(proof.timestamp.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("No proof yet. Recheck after connecting in Mullvad.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var mullvadProofIsValid: Bool {
        network.mode == .mullvad && network.isMullvadProven && !network.isOnFallback
    }

    private var relayPickerRow: some View {
        Menu {
            Button("Automatic — first active Australian relay") {
                network.mullvadServer = nil
            }
            if !network.relays.isEmpty {
                Divider()
                ForEach(network.relays) { relay in
                    Button("\(relay.city) — \(relay.hostname)") {
                        network.mullvadServer = relay.hostname
                    }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "globe.asia.australia.fill")
                    .foregroundStyle(ConsoleTheme.process)
                VStack(alignment: .leading, spacing: 2) {
                    Text(network.mullvadServer ?? "Automatic")
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("The relay the WireGuard handout targets")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
    }

    private func saveAccount() {
        let digits = accountDraft.filter(\.isNumber)
        guard digits.count == 16 else {
            settingsError = "A Mullvad account number must contain 16 digits."
            return
        }
        guard network.setMullvadAccountNumber(digits) else {
            settingsError = "The Mullvad account number could not be saved securely."
            return
        }
        accountDraft = ""
    }

    private func clearAccount() {
        guard network.setMullvadAccountNumber("") else {
            settingsError = "The saved Mullvad account number could not be cleared."
            return
        }
        accountDraft = ""
    }

    private func runExport() async {
        showExportBusy = true
        defer { showExportBusy = false }
        do {
            let url = try await network.exportWireGuardConfig()
            exportFile = ExportShareFile(url: url)
        } catch {
            exportError = error.localizedDescription
        }
    }

    // MARK: - Shared pieces

    private func infoCard(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(body)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14, style: .continuous))
    }

    private func sectionCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14, style: .continuous))
    }

    private struct LabeledField<Content: View>: View {
        let label: String
        @ViewBuilder let content: Content

        init(_ label: String, @ViewBuilder content: () -> Content) {
            self.label = label
            self.content = content()
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                content
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func actionLabel(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(ConsoleTheme.process)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
    }

    private func testButton(title: String, action: @escaping () async -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Task { await action() }
            } label: {
                HStack {
                    if network.isProbing {
                        ProgressView()
                    } else {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
                .contentShape(.rect)
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(network.isProbing)

            if let result = network.probeResult {
                Text(result)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func loadDrafts() {
        socksHostDraft = network.socks.host
        socksPortDraft = String(network.socks.port)
        socksUserDraft = network.socks.username
        accountDraft = network.mullvadAccountNumber ?? ""
        if !network.dnsResolver.isBuiltIn {
            customResolverURL = network.dnsResolver.url
        }
    }
}

/// UIKit's share sheet, for handing the WireGuard config to the WireGuard app
/// or to Files.
private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    let onComplete: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in onComplete() }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// A file to share, wrapped so the sheet can present it by identity.
private struct ExportShareFile: Identifiable {
    let id = UUID()
    let url: URL
}
