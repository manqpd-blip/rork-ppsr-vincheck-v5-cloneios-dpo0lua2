import ActivityKit
import SwiftUI

/// Everything the Pill Health row and screen say, gathered in one read.
///
/// A plain value rather than a live object so the row in Settings and the full
/// screen describe the same moment, and so the wording can be checked without
/// standing up a view. Nothing here ever includes a card: the screen is about
/// whether the pills are following the settings, not what is on them.
struct PillHealthReport {
    /// The colour of the dot, and the order things are worth worrying about in.
    enum Status {
        /// Every pill on screen carries the current look, and the channels work.
        case good
        /// Something is worth a look but the pills can still be made right.
        case attention
        /// A pill cannot be shown, or shared storage cannot be opened at all.
        case broken

        var tint: Color {
            switch self {
            case .good: .green
            case .attention: .orange
            case .broken: .red
            }
        }

        var word: String {
            switch self {
            case .good: "Healthy"
            case .attention: "Needs a look"
            case .broken: "Not working"
            }
        }
    }

    /// One Live Activity currently on screen, and whether it carries the look.
    struct PillOnScreen: Identifiable {
        let id: String
        let name: String
        /// The look the pill is carrying, or `nil` for a pill from an older build.
        let carried: NotchLook?
        /// True when what it carries is exactly what the user has chosen now.
        let matches: Bool
    }

    let status: Status
    let headline: String
    /// The App Group entitlement resolved to a container.
    let sharedStorageReachable: Bool
    /// A value written to shared defaults came back.
    let sharedDefaultsRoundTrip: Bool
    /// iOS will show Live Activities for this app.
    let activitiesAllowed: Bool
    /// The app's own master switch.
    let appSwitchOn: Bool
    /// The look the app believes in.
    let look: NotchLook
    /// The look shared storage holds. Should equal `look`.
    let storedLook: NotchLook
    let pills: [PillOnScreen]
    let lastDraw: NotchDrawReport?
    let missingFaces: [String]
    let lastPushedAt: Date?
    let takenAt: Date

    /// True when the pill drawer has never managed to leave a note.
    var drawerSilent: Bool { lastDraw == nil }

    /// Reads everything once.
    @MainActor
    static func take(vm: AutomationViewModel, now: Date = Date()) -> PillHealthReport {
        let look = vm.notchLook
        let storedLook = NotchLook.stored
        let reachable = AppGroup.containerURL != nil
        let roundTrip = Self.roundTrip()
        let allowed = ActivityAuthorizationInfo().areActivitiesEnabled
        let pills = Self.pillsOnScreen(matching: look)
        let lastDraw = NotchDrawHeartbeat.last
        let missing = NotchTypeface.missingFaces

        let status: Status
        let headline: String
        if !reachable || !roundTrip {
            status = .broken
            headline = "Shared storage cannot be opened"
        } else if vm.liveActivityEnabled, !allowed {
            status = .broken
            headline = "Live Activities are off in iOS Settings"
        } else if pills.contains(where: { !$0.matches }) {
            status = .attention
            headline = pills.count == 1 ? "The pill on screen is out of date" : "A pill on screen is out of date"
        } else if look != storedLook {
            status = .attention
            headline = "Settings and shared storage disagree"
        } else if !missing.isEmpty {
            status = .attention
            headline = "A display face did not load"
        } else if let lastDraw, !lastDraw.faceAvailable, now.timeIntervalSince(lastDraw.drawnAt) < 600 {
            status = .attention
            headline = "The pill drawer could not load a display face"
        } else if !vm.liveActivityEnabled {
            status = .good
            headline = "Live Activities are switched off here"
        } else if pills.isEmpty {
            status = .good
            headline = "Ready — nothing on screen right now"
        } else {
            status = .good
            headline = pills.count == 1 ? "The pill on screen carries your look" : "Every pill on screen carries your look"
        }

        return PillHealthReport(
            status: status,
            headline: headline,
            sharedStorageReachable: reachable,
            sharedDefaultsRoundTrip: roundTrip,
            activitiesAllowed: allowed,
            appSwitchOn: vm.liveActivityEnabled,
            look: look,
            storedLook: storedLook,
            pills: pills,
            lastDraw: lastDraw,
            missingFaces: missing,
            lastPushedAt: NotchStyleRefresh.lastPushedAt,
            takenAt: now
        )
    }

    /// Writes a value to shared defaults and reads it straight back.
    ///
    /// `UserDefaults(suiteName:)` hands back an object even for a group the app has
    /// no right to; it just never keeps anything. So the container check above and
    /// this round trip together are what "shared storage works" actually means.
    private static func roundTrip() -> Bool {
        guard let defaults = AppGroup.defaults else { return false }
        let key = "pill_health_round_trip"
        let stamp = Int(Date().timeIntervalSince1970)
        defaults.set(stamp, forKey: key)
        let readBack = defaults.integer(forKey: key) == stamp
        defaults.removeObject(forKey: key)
        return readBack
    }

    private static func pillsOnScreen(matching look: NotchLook) -> [PillOnScreen] {
        var pills: [PillOnScreen] = []
        for activity in Activity<RunActivityAttributes>.activities {
            let carried = activity.content.state.look
            pills.append(PillOnScreen(
                id: activity.id,
                name: activity.attributes.runLabel == "Style demo" ? "Style demo" : "Run progress",
                carried: carried,
                matches: carried == look
            ))
        }
        for activity in Activity<ScreenCheckActivityAttributes>.activities {
            let carried = activity.content.state.look
            pills.append(PillOnScreen(id: activity.id, name: "One-press check", carried: carried, matches: carried == look))
        }
        for activity in Activity<StandbyActivityAttributes>.activities {
            let carried = activity.content.state.look
            pills.append(PillOnScreen(id: activity.id, name: "Standby list", carried: carried, matches: carried == look))
        }
        for activity in Activity<CopiedCardActivityAttributes>.activities {
            let carried = activity.content.state.look
            pills.append(PillOnScreen(id: activity.id, name: "Copied card", carried: carried, matches: carried == look))
        }
        return pills
    }

    /// The one line under the row's title.
    var rowDetail: String {
        switch status {
        case .broken, .attention:
            return headline
        case .good:
            if let lastDraw {
                return "Pill drawer last drew \(lastDraw.style.displayName) \(Self.ago(lastDraw.drawnAt, from: takenAt))"
            }
            return pills.isEmpty ? "Every pill carries its own look" : headline
        }
    }

    /// `12 s ago`, `4 min ago`, `2 h ago` — short enough for a row.
    static func ago(_ date: Date, from now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "\(Int(seconds)) s ago" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) h ago" }
        return "\(Int(seconds / 86_400)) d ago"
    }
}

// MARK: - The row in Settings

/// The one-line row under the notch settings, colour-coded.
struct PillHealthRow: View {
    let vm: AutomationViewModel

    @State private var report: PillHealthReport?

    var body: some View {
        NavigationLink {
            PillHealthView(vm: vm)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(report?.status.tint ?? Color.secondary.opacity(0.4))
                    .frame(width: 10, height: 10)
                    .padding(.horizontal, 5)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pill Health")
                        .font(.body)
                    Text(report?.rowDetail ?? "Checking the pills…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                if let report {
                    Text(report.status.word)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: vm.notchLook) {
            report = PillHealthReport.take(vm: vm)
        }
        .onAppear {
            report = PillHealthReport.take(vm: vm)
        }
    }
}

// MARK: - The screen

/// Whether the pills are following the settings, and what to do if not.
///
/// Every line here is a fact read a moment ago. Settings changes refresh
/// immediately; a slow background poll (cancelled when the screen leaves) catches
/// pills raised from outside the view. The two buttons are the two things that
/// can actually be done about it from inside the app.
struct PillHealthView: View {
    let vm: AutomationViewModel

    @State private var report: PillHealthReport?
    @State private var lastAction: String?

    private var demo: NotchStyleDemoController { NotchStyleDemoController.shared }

    var body: some View {
        List {
            if let report {
                statusSection(report)
                channelsSection(report)
                pillsSection(report)
                drawerSection(report)
                if !report.missingFaces.isEmpty {
                    facesSection(report)
                }
                actionsSection(report)
            } else {
                Section {
                    HStack {
                        ProgressView()
                        Text("Checking the pills…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Pill Health")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: vm.notchLook) { _, _ in
            report = PillHealthReport.take(vm: vm)
        }
        .onChange(of: vm.liveActivityEnabled) { _, _ in
            report = PillHealthReport.take(vm: vm)
        }
        .task {
            report = PillHealthReport.take(vm: vm)
            // Slow poll only as a backstop for Live Activity changes that do
            // not flow through the view model; `.task` cancels on disappear.
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(15))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                report = PillHealthReport.take(vm: vm)
            }
        }
    }

    // MARK: - Sections

    private func statusSection(_ report: PillHealthReport) -> some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                Circle()
                    .fill(report.status.tint)
                    .frame(width: 16, height: 16)
                    .shadow(color: report.status.tint.opacity(0.5), radius: 6)
                    .padding(.top, 3)
                VStack(alignment: .leading, spacing: 4) {
                    Text(report.headline)
                        .font(.headline)
                    Text(explanation(report))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func channelsSection(_ report: PillHealthReport) -> some View {
        Section {
            fact(
                ok: report.sharedStorageReachable && report.sharedDefaultsRoundTrip,
                title: "Shared storage",
                detail: report.sharedStorageReachable
                    ? (report.sharedDefaultsRoundTrip
                        ? "This app can open it and a value written comes straight back."
                        : "The container opens, but a value written did not come back.")
                    : "The app group cannot be opened from this app, so nothing written here is shared."
            )

            fact(
                ok: report.activitiesAllowed || !report.appSwitchOn,
                title: "Live Activities",
                detail: report.appSwitchOn
                    ? (report.activitiesAllowed
                        ? "Allowed by iOS and switched on here."
                        : "Switched on here, but iOS Settings has Live Activities off for this app.")
                    : "Switched off in this app's Settings, so no pill is raised."
            )

            fact(
                ok: report.look == report.storedLook,
                title: "Your look",
                detail: report.look == report.storedLook
                    ? report.look.summary
                    : "Settings says \(report.look.summary); shared storage says \(report.storedLook.summary). Sending the look again puts them back in step."
            )
        } header: {
            Text("Right now")
        }
    }

    private func pillsSection(_ report: PillHealthReport) -> some View {
        Section {
            if report.pills.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "rectangle.dashed")
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                    Text("Nothing on screen. Copy a card, raise the standby list or press Show me on my phone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(report.pills) { pill in
                    fact(
                        ok: pill.matches,
                        title: pill.name,
                        detail: pillDetail(pill)
                    )
                }
            }
        } header: {
            Text("Pills on screen")
        } footer: {
            if let pushed = report.lastPushedAt {
                Text("The look was last sent to the pills \(PillHealthReport.ago(pushed, from: report.takenAt)).")
            }
        }
    }

    private func drawerSection(_ report: PillHealthReport) -> some View {
        Section {
            if let draw = report.lastDraw {
                fact(
                    ok: draw.faceAvailable,
                    title: "Last drew \(draw.style.displayName)",
                    detail: drawDetail(draw, now: report.takenAt)
                )
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Never reported back")
                            .font(.subheadline.weight(.medium))
                        Text("Pills are drawn from the look sent with each one, so this does not stop them following your settings. It does mean the pill drawer could not write to shared storage from its side — which is exactly why the pills used to ignore them.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Pill drawer")
        } footer: {
            Text("The pill drawer is the separate process iOS runs to draw the notch and Lock Screen. It leaves a note here every time it draws a pill.")
        }
    }

    private func facesSection(_ report: PillHealthReport) -> some View {
        Section {
            fact(
                ok: false,
                title: "Display faces",
                detail: "\(report.missingFaces.joined(separator: ", ")) did not load in this app, so the styles set in them fall back to the system face."
            )
        }
    }

    private func actionsSection(_ report: PillHealthReport) -> some View {
        Section {
            Button {
                vm.resendNotchLook()
                lastAction = "Sent \(vm.notchLook.summary) to \(report.pills.count == 1 ? "the pill" : "\(report.pills.count) pills") on screen"
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    self.report = PillHealthReport.take(vm: vm)
                }
            } label: {
                Label("Send the look to every pill now", systemImage: "paperplane.fill")
            }
            .disabled(report.pills.isEmpty)
            .sensoryFeedback(.success, trigger: lastAction)

            Button {
                if demo.isShowing {
                    demo.stop()
                    lastAction = "Took the test pill down"
                } else {
                    demo.show { message in vm.log(message) }
                    lastAction = demo.isShowing ? "Raised a test pill — swipe down from the top to see it" : "The test pill could not be raised"
                }
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    self.report = PillHealthReport.take(vm: vm)
                }
            } label: {
                Label(
                    demo.isShowing ? "Take the test pill down" : "Show me on my phone",
                    systemImage: demo.isShowing ? "rectangle.badge.xmark" : "iphone.gen3.radiowaves.left.and.right"
                )
            }
            .disabled(!report.activitiesAllowed || !report.appSwitchOn)
        } footer: {
            if let lastAction {
                Text(lastAction)
            } else {
                Text("Sending the look re-pushes what you have chosen to everything on screen. The test pill puts a real run pill up for a few seconds so you can judge the look on the notch itself.")
            }
        }
    }

    // MARK: - Wording

    private func explanation(_ report: PillHealthReport) -> String {
        switch report.status {
        case .broken:
            if !report.sharedStorageReachable || !report.sharedDefaultsRoundTrip {
                return "The pills still draw from the look sent inside each one, but the Control Centre controls, the home screen tile and the one-tap shortcuts all depend on this box. Reinstalling the app usually restores it."
            }
            return "Turn on Live Activities for PPSR VINCheck in iOS Settings, then come back here."
        case .attention:
            if report.pills.contains(where: { !$0.matches }) {
                return "Press Send the look to every pill now. It happens on its own the next time you change a setting or return to the app."
            }
            if report.look != report.storedLook {
                return "Sending the look writes Settings' answer back to shared storage."
            }
            return "The style set in that face draws in the system face instead. The build is missing a font file."
        case .good:
            if report.pills.isEmpty {
                return "The moment a pill goes up it is handed the look you chose, and it is checked every time you come back to the app."
            }
            return "Each pill draws from the look sent inside it, so it cannot fall back to a default you did not choose."
        }
    }

    private func pillDetail(_ pill: PillHealthReport.PillOnScreen) -> String {
        guard let carried = pill.carried else {
            return "Carrying no look — raised by an older build. It will be corrected on the next send."
        }
        return pill.matches ? "Carrying \(carried.summary)" : "Carrying \(carried.summary), which is not what you have chosen now"
    }

    private func drawDetail(_ draw: NotchDrawReport, now: Date) -> String {
        var parts: [String] = ["\(pillName(draw.pill)) pill, \(PillHealthReport.ago(draw.drawnAt, from: now))."]
        parts.append(draw.carriedLook ? "Drawn from the look inside the pill." : "Drawn from a fallback read, not the pill's own look.")
        if !draw.faceAvailable {
            parts.append("Its display face did not load in the pill drawer.")
        }
        return parts.joined(separator: " ")
    }

    private func pillName(_ raw: String) -> String {
        switch raw {
        case "run": "Run progress"
        case "check": "One-press check"
        case "standby": "Standby list"
        case "copied-card": "Copied card"
        default: raw.capitalized
        }
    }

    private func fact(ok: Bool, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Color.green : Color.orange)
                .frame(width: 20)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
