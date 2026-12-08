import SwiftUI

/// Notch / Live Activity pills, browser identity, and appearance.
struct SettingsNotchSection: View {
    @Bindable var vm: AutomationViewModel
    @Bindable var zoom: PageZoomSettings
    @Bindable var identity: BrowserIdentitySettings
    @Bindable var protection: TrackingProtectionSettings
    @AppStorage(ConsoleTheme.prestigeAnimationsStorageKey) private var prestigeAnimationsEnabled: Bool = false

    var body: some View {
        automationSection
        stealthSection
        appearanceSection
    }

    private var automationSection: some View {
        Section {
            // The master switch, named as one at last. It was labelled "Run Pill"
            // and switching it off took the copied card and the standby list down
            // with it — a switch doing three things under the name of one of them.
            Toggle(isOn: $vm.liveActivityEnabled) {
                HStack(spacing: 10) {
                    Image(systemName: "platter.filled.top.iphone")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(DeviceLayout.isPad ? "Lock Screen Pills" : "Notch And Lock Screen Pills")
                            .font(.body)
                        // An iPad has no Dynamic Island, but it does have Lock
                        // Screen Live Activities — so the feature stays and only
                        // the promise changes.
                        Text(DeviceLayout.isPad
                             ? "The master switch for everything this app puts on your Lock Screen"
                             : "The master switch for everything this app puts on the notch")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.teal)
            .sensoryFeedback(.impact(weight: .light), trigger: vm.liveActivityEnabled)

            if vm.liveActivityEnabled {
                // Four pills, four switches. Every one of these was already stored,
                // already read on each draw, and had no way of being changed.
                pillToggle(
                    title: "Run Progress",
                    detail: "How far through a batch run you are, card by card",
                    icon: "chart.bar.fill",
                    isOn: $vm.notchPreferences.runPillEnabled
                )

                pillToggle(
                    title: "One-Press Check",
                    detail: "The progress and verdict of a single screen check",
                    icon: "bolt.badge.clock.fill",
                    isOn: $vm.notchPreferences.screenCheckPillEnabled
                )

                pillToggle(
                    title: "Standby List",
                    detail: "A standing count of the cards that have passed",
                    icon: "creditcard.fill",
                    isOn: $vm.notchPreferences.standbyPillEnabled
                )
            }

            // Everything below is about the Dynamic Island, which no iPad has.
            // Hidden rather than dimmed: a disabled row for hardware that does
            // not exist is a permanent unanswered question.
            if vm.liveActivityEnabled, !DeviceLayout.isPad {
                NavigationLink {
                    NotchStylePickerView(vm: vm)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "paintpalette.fill")
                            .foregroundStyle(.teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Notch Style")
                                .font(.body)
                            Text("How the pills are drawn — preview each one at full size")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(vm.notchStyle.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $vm.notchPreferences.copiedCardPillEnabled) {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.on.clipboard.fill")
                            .foregroundStyle(.teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Copied Card On The Notch")
                                .font(.body)
                            Text("Copy one card and it shows in full for five minutes")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .tint(.teal)
                .sensoryFeedback(.impact(weight: .light), trigger: vm.notchPreferences.copiedCardPillEnabled)

                if vm.notchPreferences.copiedCardPillEnabled {
                    NavigationLink {
                        NotchCardFitPickerView(preferences: $vm.notchPreferences)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: vm.notchPreferences.cardFit.icon)
                                .foregroundStyle(.teal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("How It Fits The Notch")
                                    .font(.body)
                                // Counted rather than typed. This line promised
                                // eighteen looks for three releases after there
                                // were twenty-one of them.
                                Text("\(NotchCardFit.allCases.count) looks, four effects to layer on them, and a size you set")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(notchCombinationLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if vm.liveActivityEnabled {
                NavigationLink {
                    NotchPillDetailView(preferences: $vm.notchPreferences)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "slider.horizontal.below.rectangle")
                            .foregroundStyle(.teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("What The Pills Show")
                                .font(.body)
                            Text("The clock, the tallies, the newest card, and how long a finished pill stays up")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(vm.notchPreferences.linger.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Whether the pills are actually following the settings above. Shown
            // even with Live Activities off, because "off" is one of the answers
            // worth being able to see in one place.
            PillHealthRow(vm: vm)

            // The Action Button is iPhone-only hardware, and the whole
            // walkthrough is instructions for pressing it.
            if !DeviceLayout.isPad {
                NavigationLink {
                    ActionButtonSetupView()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "bolt.badge.clock.fill")
                            .foregroundStyle(.indigo)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("One-Press Screen Check")
                                .font(.body)
                            Text("Read a card off any screen and check it without opening the app")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("Automation")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("A submit is pressed again only when the app can prove the first press started nothing — no navigation, no page change, no answer. If that proof is unavailable, the card goes back to the queue untouched rather than risking a duplicate paid search.")
                Text("Concurrency is a ceiling, not a target. Measured suggestion for this device: \(vm.concurrencyRecommendation) concurrent check\(vm.concurrencyRecommendation == 1 ? "" : "s").")
                Text("The pill only updates while the app is open — iOS does not allow otherwise. Leave the app mid-run and it freezes at the last count and offers to resume, rather than pretending to still be working.")
                if DeviceLayout.isPad {
                    Text("Dynamic Island styling, the notch fits and the Action Button walkthrough are not shown here because this iPad has none of that hardware. Lock Screen progress works exactly as it does on iPhone.")
                }
                if vm.notchPreferences.copiedCardPillEnabled, !DeviceLayout.isPad {
                    Text("The copied card shows its full number, expiry and security code on every surface, including the Lock Screen — so it can be read and typed without unlocking the phone. It clears itself after five minutes. Bulk exports never raise it, and copying anything else takes it down.")
                }
            }
        }
    }
    private var stealthSection: some View {
        Section {
            Picker(selection: $zoom.choice) {
                ForEach(PageZoomChoice.allCases) { choice in
                    Text(choice.label).tag(choice)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "textformat.size")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Page Zoom")
                            .font(.body)
                        Text("How large the form renders. Auto-fit is the default.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            NavigationLink {
                BrowserIdentityPickerView(identity: identity)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "globe")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Browser Identity")
                            .font(.body)
                        Text(identity.shortLabel)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(identity.markedSelection.device?.form.label ?? "This device")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Toggle(isOn: $identity.autoRotate) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-Rotate Identity")
                            .font(.body)
                        Text(identity.autoRotate
                             ? "Next report sends \(identity.markedSelection.device?.displayName ?? "this device")"
                             : "Locked to \(identity.peekIdentity().label)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.teal)
            .sensoryFeedback(.selection, trigger: identity.autoRotate)

            Picker(selection: $protection.level) {
                ForEach(TrackingProtectionLevel.allCases) { level in
                    Text(level.displayName).tag(level)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tracking Protection")
                            .font(.body)
                        Text(protection.level.summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .sensoryFeedback(.selection, trigger: protection.level)

            Toggle(isOn: $vm.freshSessionPerReport) {
                HStack(spacing: 10) {
                    Image(systemName: "bolt.shield")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Fresh Session Every Report")
                            .font(.body)
                        Text("Each report runs in its own browser, destroyed at its end")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.teal)
            .sensoryFeedback(.selection, trigger: vm.freshSessionPerReport)
            .onChange(of: vm.freshSessionPerReport) { _, isOn in
                vm.persistSettings()
                vm.log(
                    isOn
                        ? "Fresh session every report on — nothing carries over between reports"
                        : "Fresh session every report off — lanes reset and reuse within a run",
                    level: .info
                )
            }
        } header: {
            Text("Browser")
        } footer: {
            Text("Page zoom only changes how large the form renders. Browser identity changes the User-Agent header only — the engine is still WebKit, and the screen is still this phone. This iPhone leaves the header alone. With auto-rotate on, every report takes the next named identity and tapping one only moves the starting point; This iPhone and Custom stay out of the rotation. Tracking protection uses WebKit's own privacy tools and blocker lists — Maximum also strips referrers and blocks third-party storage, which can break some pages. Fresh session destroys each report's browser the moment its report finishes, so nothing carries over between reports.")
        }
    }
    private var appearanceSection: some View {
        Section {
            Picker(selection: $vm.appearanceMode) {
                ForEach(AutomationViewModel.AppearanceMode.allCases, id: \.self) { mode in
                    Label(mode.rawValue, systemImage: mode.icon).tag(mode)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "paintbrush.fill")
                        .foregroundStyle(ConsoleTheme.process)
                    Text("Appearance")
                }
            }

            Toggle(isOn: $prestigeAnimationsEnabled) {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(ConsoleTheme.process)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Prestige Animations")
                            .font(.body)
                        Text("Diamond shimmer and fire motion on earned cards")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(ConsoleTheme.process)
            .sensoryFeedback(.selection, trigger: prestigeAnimationsEnabled)
        } header: {
            Text("Appearance")
        } footer: {
            Text("Prestige animations stay off by default so the console stays calm. Reduce Motion also pauses them.")
        }
    }

    private func pillToggle(
        title: String,
        detail: String,
        icon: String,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(.teal)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .tint(.teal)
        .sensoryFeedback(.selection, trigger: isOn.wrappedValue)
    }

    /// The chosen look, plus how much is layered on it — "Settle + 2".
    ///
    /// The count comes from the effects the look can actually honour, so a row does
    /// not claim two effects for a fit that quietly ignores one of them.
    private var notchCombinationLabel: String {
        let preferences = vm.notchPreferences
        let applied = preferences.cardStyling.applied(to: preferences.cardFit)
        guard applied.activeCount > 0 else { return preferences.cardFit.label }
        return "\(preferences.cardFit.label) + \(applied.activeCount)"
    }

}
