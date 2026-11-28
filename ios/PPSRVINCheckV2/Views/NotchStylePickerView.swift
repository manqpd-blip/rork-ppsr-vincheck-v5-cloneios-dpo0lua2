import SwiftUI

/// Where a notch style is chosen, and judged before it is.
///
/// Every preview on this screen is the real pill view, drawn by the same code the
/// widget extension runs, at the size the system will give it. Nothing here is a
/// screenshot or a mock-up of a pill: if a style looks wrong on this screen it will
/// look wrong on the Lock Screen, which is the only way a picker is worth having.
struct NotchStylePickerView: View {
    let vm: AutomationViewModel

    @State private var pill: PreviewPill = .run
    @State private var moment: PreviewMoment = .working
    /// Fixed at first appearance so the sample clocks tick from one stable point
    /// instead of restarting on every redraw.
    @State private var anchor: Date = Date().addingTimeInterval(-42)

    /// The chosen style, read from the view model so this screen and the Settings
    /// row it was pushed from can never disagree about which one is set.
    private var selection: NotchStyle { vm.notchStyle }

    private var demo: NotchStyleDemoController { NotchStyleDemoController.shared }

    /// The accent chosen for one style, so the chips show the colours that style
    /// would actually be drawn in rather than its shipped defaults.
    private func accent(for style: NotchStyle) -> NotchAccent {
        vm.notchPreferences.accent(for: style)
    }

    var body: some View {
        List {
            controlSection

            ForEach(NotchStyle.allCases) { style in
                styleSection(style)
            }

            demoSection
            honestySection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Notch Style")
        .sensoryFeedback(.selection, trigger: selection)
    }

    // MARK: - Controls

    private var controlSection: some View {
        Section {
            Picker("Pill", selection: $pill) {
                ForEach(PreviewPill.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)

            Picker("Moment", selection: $moment) {
                ForEach(PreviewMoment.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Preview")
        } footer: {
            Text(moment.explanation)
        }
    }

    // MARK: - One style

    @ViewBuilder
    private func styleSection(_ style: NotchStyle) -> some View {
        Section {
            Button {
                select(style)
            } label: {
                styleHeader(style)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 14) {
                previewLabel("Lock Screen")
                LockScreenStage(tint: lockScreenTint(style)) {
                    pillView(style, slot: .lockScreen)
                }

                previewLabel("Dynamic Island — collapsed")
                CollapsedIslandStage {
                    pillView(style, slot: .compactLeading)
                } trailing: {
                    pillView(style, slot: .compactTrailing)
                }

                previewLabel("Dynamic Island — expanded")
                ExpandedIslandStage {
                    pillView(style, slot: .expandedLeading)
                } trailing: {
                    pillView(style, slot: .expandedTrailing)
                } bottom: {
                    pillView(style, slot: .expandedBottom)
                }

                Text("The island cannot grow past this height. Anything that does not fit is cut off here exactly as it would be on the phone.")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)

                accentRow(style)
            }
            .padding(.vertical, 4)
        } footer: {
            if selection == style {
                Text(style.blurb)
            }
        }
    }

    /// The six colours a style may be drawn in.
    ///
    /// Every one of these was already stored per style in `NotchPreferences`,
    /// already applied to the palette on every draw, and had no control anywhere in
    /// the app — so every pill this project has ever shipped was in its signature
    /// colour whether or not that was wanted.
    ///
    /// A closed set rather than a colour well, and the previews above are why that
    /// is not a limitation: each of these is picked to hold up on near-black paper
    /// at Lock Screen brightness, and an arbitrary colour would let somebody make
    /// their own card unreadable.
    private func accentRow(_ style: NotchStyle) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            previewLabel("Colour")

            HStack(spacing: 10) {
                ForEach(NotchAccent.allCases) { option in
                    Button {
                        setAccent(option, for: style)
                    } label: {
                        accentChip(option, for: style)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.label)
                }
                Spacer(minLength: 0)
            }
        }
        .sensoryFeedback(.selection, trigger: accent(for: style))
    }

    private func accentChip(_ option: NotchAccent, for style: NotchStyle) -> some View {
        let isChosen = accent(for: style) == option
        return Circle()
            .fill(swatchColour(option, for: style))
            .frame(width: 26, height: 26)
            .overlay {
                Circle().stroke(Color.primary.opacity(0.16), lineWidth: 0.5)
            }
            .overlay {
                if isChosen {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .black))
                        .foregroundStyle(.white)
                        .shadow(radius: 1)
                }
            }
            .overlay {
                if isChosen {
                    Circle()
                        .stroke(Color.accentColor, lineWidth: 2)
                        .padding(-3)
                }
            }
    }

    /// What one accent looks like on this style, signature included.
    ///
    /// Signature has no colour of its own by design — it means "leave this style's
    /// palette alone" — so its chip borrows the style's own highlight rather than
    /// showing grey, which would suggest picking it turned the colour off.
    private func swatchColour(_ option: NotchAccent, for style: NotchStyle) -> Color {
        guard let tone = option.tone else { return style.swatches(.signature).first ?? .gray }
        return Color(red: Double((tone.base >> 16) & 0xFF) / 255,
                     green: Double((tone.base >> 8) & 0xFF) / 255,
                     blue: Double(tone.base & 0xFF) / 255)
    }

    /// Persists through the view model, which is what tells the widget and any pill
    /// already on the Lock Screen to look again.
    private func setAccent(_ option: NotchAccent, for style: NotchStyle) {
        guard accent(for: style) != option else { return }
        vm.notchPreferences = vm.notchPreferences.setting(option, for: style)
        // Choosing a colour for a style you are not using would otherwise appear to
        // do nothing at all, which reads as a broken control rather than a
        // deliberate one.
        if selection != style {
            vm.notchStyle = style
        }
    }

    private func styleHeader(_ style: NotchStyle) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                FlowLayout(spacing: 6, lineSpacing: 4) {
                    Text(style.displayName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)

                    if style == .signal {
                        tag("DEFAULT", tint: .secondary)
                    }
                    if style.usesBundledFace {
                        tag("REAL TYPE", tint: .secondary)
                    }
                }

                Text(style.tagline)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack(spacing: 4) {
                    ForEach(Array(style.swatches(accent(for: style)).enumerated()), id: \.offset) { swatch in
                        Circle()
                            .fill(swatch.element)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.primary.opacity(0.14), lineWidth: 0.5))
                    }
                }
                .padding(.top, 1)
            }

            Spacer(minLength: 0)

            Image(systemName: selection == style ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(selection == style ? Color.accentColor : Color.secondary.opacity(0.35))
        }
    }

    private func tag(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 8, weight: .heavy))
            .tracking(0.6)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(tint)
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background(tint.opacity(0.14), in: Capsule())
    }

    private func previewLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .heavy))
            .tracking(0.8)
            .foregroundStyle(.tertiary)
    }

    /// Setting this on the view model persists it, tells the app's own screens, and
    /// nudges any pill already on the Lock Screen to redraw.
    private func select(_ style: NotchStyle) {
        guard selection != style else { return }
        vm.notchStyle = style
    }

    // MARK: - Demo

    private var demoSection: some View {
        Section {
            Button {
                demo.show { message in
                    vm.log(message, level: .warning)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: demo.isShowing ? "platter.filled.bottom.iphone" : "platter.filled.top.iphone")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(demo.isShowing ? "Showing it on your phone…" : "Show me on my phone")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text("Raises a real \(selection.displayName) pill for about \(Int(NotchStyleDemoController.duration)) seconds, then clears it")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if demo.isShowing {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(demo.isShowing || vm.isRunning)

            if demo.isShowing {
                Button(role: .destructive) {
                    demo.stop()
                } label: {
                    Label("Clear it now", systemImage: "xmark.circle")
                }
            }
            NavigationLink {
                NotchStyleGalleryView()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "square.grid.3x3.square")
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Style Gallery")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text("Every one of the \(NotchCardFit.allCases.count) card looks, in each of the \(NotchStyle.allCases.count) styles, on all five surfaces")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
        } header: {
            Text("On your phone")
        } footer: {
            Text(vm.isRunning
                 ? "Not while a batch is running — the demo would sit on top of the pill that is reporting your real run."
                 : "The demo walks through a few beats so you can see the counts roll over and the moment a run lands. Swipe down from the top to watch it on the Lock Screen too. Starting a real run clears it.")
        }
    }

    // MARK: - What moves

    /// Says plainly what a Live Activity can and cannot do.
    ///
    /// Worth a section of its own: every one of these styles could have been sold
    /// with a sweeping scan line or a crawling ticker, and none of them can
    /// actually have one. Better to say so here than to ship a still pill and let
    /// it look broken.
    private var honestySection: some View {
        Section {
            movesRow(
                icon: "clock.arrow.circlepath",
                tint: .green,
                title: "Runs on its own",
                detail: "The clocks tick every second with nothing pushed to them — even if the app has been closed."
            )
            movesRow(
                icon: "arrow.up.arrow.down",
                tint: .green,
                title: "Moves when figures change",
                detail: "Counts roll over, panels invert, and the alarm glyph slides in from the edge."
            )
            movesRow(
                icon: "xmark.circle",
                tint: .orange,
                title: "Cannot loop",
                detail: "iOS does not run frame-by-frame animation in the notch, so there is no sweeping scanner, flicker or crawl in either style. Anything claiming otherwise is a still image."
            )
            movesRow(
                icon: "creditcard.fill",
                tint: .blue,
                title: "The copied card is shown in full, everywhere",
                detail: "Number, expiry and security code, on the Lock Screen as well as in the island — so it can be read and typed without unlocking the phone. It clears itself after five minutes."
            )
            movesRow(
                icon: "speaker.wave.2.fill",
                tint: .blue,
                title: "Read aloud too",
                detail: "VoiceOver says the number, expiry and security code in groups of four, so the card is as usable by ear as it is by eye."
            )

            // Names the faces rather than counting them. This warning was showing
            // truthfully for a long time — the files were not in the app at all —
            // and "did not load" was not enough to work out which ones or why.
            if !NotchTypeface.missingFaces.isEmpty {
                movesRow(
                    icon: "exclamationmark.triangle.fill",
                    tint: .red,
                    title: "Display faces did not load",
                    detail: "\(NotchTypeface.missingFaces.joined(separator: ", ")) could not be found, so \(missingFaceStyles) fall back to the system face. The previews above show what you would actually get."
                )
            }
        } header: {
            Text("What actually moves")
        }
    }

    /// The styles affected by a face that did not load, named rather than listed
    /// by hand so a fifth style cannot be left out of the warning.
    private var missingFaceStyles: String {
        let names = NotchStyle.allCases
            .filter { style in
                guard let face = style.bundledFace else { return false }
                return !NotchTypeface.isAvailable(face)
            }
            .map(\.displayName)
        guard !names.isEmpty else { return "some styles" }
        guard names.count > 1 else { return names[0] }
        return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }

    private func movesRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Sample data

    /// The look a preview of `style` is drawn in: that style, with every other
    /// setting exactly as the user has it. The same value the real pills are sent,
    /// which is what makes a preview here worth trusting.
    private func look(for style: NotchStyle) -> NotchLook {
        NotchLook(style: style, preferences: vm.notchPreferences)
    }

    @ViewBuilder
    private func pillView(_ style: NotchStyle, slot: NotchSlot) -> some View {
        let look = look(for: style)
        switch pill {
        case .run:
            RunPill(slot: slot, look: look, state: runState, startedAt: anchor, label: "Untested")
        case .check:
            ScreenCheckPill(slot: slot, look: look, state: checkState, startedAt: anchor)
        case .standby:
            StandbyPill(slot: slot, look: look, state: standbyState)
        case .copied:
            CopiedCardPill(slot: slot, look: look, state: copiedState)
        }
    }

    /// What the system paints behind the Lock Screen pill, for the state on show.
    ///
    /// Taken from the same call the widget makes, so an inverted Terminal panel is
    /// previewed with its backing inverted too rather than framed in black.
    private func lockScreenTint(_ style: NotchStyle) -> Color {
        let look = look(for: style)
        switch pill {
        case .run: return look.activityTint(forRun: runState)
        case .check: return look.activityTint(forCheck: checkState)
        case .standby: return look.activityBackgroundTint
        case .copied: return look.activityBackgroundTint
        }
    }

    private var runState: RunActivityAttributes.ContentState {
        switch moment {
        case .working:
            RunActivityAttributes.ContentState(
                completed: 14, total: 40, passed: 9, dead: 3, requeued: 2,
                phase: .running, settledAt: nil
            )
        case .held:
            RunActivityAttributes.ContentState(
                completed: 14, total: 40, passed: 9, dead: 3, requeued: 2,
                phase: .paused, settledAt: nil
            )
        case .landed:
            RunActivityAttributes.ContentState(
                completed: 40, total: 40, passed: 30, dead: 8, requeued: 2,
                phase: .finished, settledAt: anchor.addingTimeInterval(38)
            )
        case .wipeout:
            RunActivityAttributes.ContentState(
                completed: 40, total: 40, passed: 0, dead: 37, requeued: 3,
                phase: .finished, settledAt: anchor.addingTimeInterval(38)
            )
        }
    }

    private var checkState: ScreenCheckActivityAttributes.ContentState {
        switch moment {
        case .working:
            ScreenCheckActivityAttributes.ContentState(
                stage: .submitting, tier: .document,
                cardLabel: "VISA 4242424242424242", detail: "", settledAt: nil
            )
        case .held:
            ScreenCheckActivityAttributes.ContentState(
                stage: .parked, tier: .cloudVision,
                cardLabel: "VISA 4242424242424242", detail: "", settledAt: anchor.addingTimeInterval(30)
            )
        case .landed:
            ScreenCheckActivityAttributes.ContentState(
                stage: .passed, tier: .document,
                cardLabel: "VISA 4242424242424242", detail: "", settledAt: anchor.addingTimeInterval(38)
            )
        case .wipeout:
            ScreenCheckActivityAttributes.ContentState(
                stage: .failed, tier: .onDeviceModel,
                cardLabel: "VISA 4242424242424242", detail: "", settledAt: anchor.addingTimeInterval(38)
            )
        }
    }

    private var standbyState: StandbyActivityAttributes.ContentState {
        StandbyActivityAttributes.ContentState(
            workingCount: moment == .wipeout ? 1 : 7,
            newestLine: "4242424242424242|09|29|123",
            isLive: moment == .working || moment == .landed,
            updatedAt: anchor
        )
    }

    /// A plainly invented card, and deliberately a well-known test number.
    ///
    /// `4242 4242 4242 4242` is Stripe's public test card — it belongs to nobody
    /// and works nowhere. A preview screen that shows a card in full is the last
    /// place a real one should be pasted in as sample data, and the same number is
    /// already used by the standby preview above.
    ///
    /// Amex is the interesting case for this pill and worth being able to see: the
    /// 4-6-5 grouping and the four-digit code are the two things a layout built
    /// only against sixteen digits gets wrong.
    private var copiedState: CopiedCardActivityAttributes.ContentState {
        let isAmex = moment == .wipeout
        return CopiedCardActivityAttributes.ContentState(
            number: isAmex ? "378282246310005" : "4242424242424242",
            expiry: "09/29",
            code: isAmex ? "1234" : "123",
            brand: isAmex ? "AMEX" : "VISA",
            copiedAt: anchor,
            // Held at four and a half minutes out so the countdown in the preview
            // reads like one that has just gone up, whatever the anchor is.
            expiresAt: Date().addingTimeInterval(270)
        )
    }
}

// MARK: - Preview options

private enum PreviewPill: String, CaseIterable, Identifiable {
    case run
    case check
    case standby
    case copied

    var id: String { rawValue }

    var label: String {
        switch self {
        case .run: "Run"
        case .check: "Check"
        case .standby: "Standby"
        case .copied: "Copied"
        }
    }
}

/// The moments worth judging a style on.
///
/// Not just the happy ones: a style has to be chosen knowing how it looks on the
/// worst afternoon you will have with it, which is the one where nothing passed.
private enum PreviewMoment: String, CaseIterable, Identifiable {
    case working
    case held
    case landed
    case wipeout

    var id: String { rawValue }

    var label: String {
        switch self {
        case .working: "Working"
        case .held: "Held"
        case .landed: "Landed"
        case .wipeout: "Wipeout"
        }
    }

    var explanation: String {
        switch self {
        case .working:
            return "Mid-run, with figures still moving. Every style below is drawn with the same sample figures so they can be compared honestly."
        case .held:
            return "Paused, parked, or out of time — the states where a pill has to stop pretending it is still counting."
        case .landed:
            return "Finished with most cards through. Terminal inverts to green or amber here; Vitals settles the trace."
        case .wipeout:
            return "The bad one: nothing passed. Terminal inverts to red, Vitals goes to full alarm, the standby pill is parked with one card left, and the copied card switches to an Amex to show the 4-6-5 grouping and four-digit code."
        }
    }
}

// MARK: - Stages

/// The height the expanded Dynamic Island will not grow past.
///
/// Enforced here so the preview is capable of showing a layout being cut off. It
/// had no limit at all, which meant the one thing the preview could not warn about
/// was the one thing worth warning about.
private let expandedIslandMaxHeight: CGFloat = 160

/// A stand-in Lock Screen.
///
/// The pill's own background is a tint, not an opaque fill, so judging it against
/// a plain settings sheet would flatter it. A dim wallpaper stand-in behind it
/// shows what the tint actually does.
struct LockScreenStage<Content: View>: View {
    let tint: Color
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint)
            .clipShape(.rect(cornerRadius: 22, style: .continuous))
            .padding(9)
            .background {
                LinearGradient(
                    colors: [Color(white: 0.20), Color(white: 0.04)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
    }
}

/// The collapsed island: a black capsule with the sensor housing between the two
/// slivers, at roughly the width the system gives it.
struct CollapsedIslandStage<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            leading
                .frame(minWidth: 24, alignment: .leading)
            Spacer(minLength: 44)
            trailing
                .frame(minWidth: 24, alignment: .trailing)
        }
        .padding(.horizontal, 13)
        .frame(height: 37)
        .frame(maxWidth: 214)
        .background(Color.black, in: Capsule())
        .frame(maxWidth: .infinity)
    }
}

/// The expanded island: leading and trailing on the top row, the wide strip below,
/// inside the height the system actually allows.
struct ExpandedIslandStage<Leading: View, Trailing: View, Bottom: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var bottom: Bottom

    var body: some View {
        VStack(spacing: 11) {
            HStack(alignment: .top, spacing: 12) {
                leading
                Spacer(minLength: 8)
                trailing
            }
            bottom
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity)
        .frame(maxHeight: expandedIslandMaxHeight, alignment: .top)
        .background(Color.black, in: .rect(cornerRadius: 38, style: .continuous))
        // Clipped rather than allowed to overflow, so anything that does not fit is
        // cut off on this screen exactly as the system would cut it off.
        .clipShape(.rect(cornerRadius: 38, style: .continuous))
    }
}
