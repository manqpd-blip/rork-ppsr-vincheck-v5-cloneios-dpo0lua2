import SwiftUI

/// Where the user builds the notch: a look, the effects layered on it, and a size.
///
/// Every option is drawn in a real collapsed-island stage at the real width, with
/// the real planner deciding what goes in each sliver. That is the entire point: a
/// list of names would tell nobody anything, because the only question that matters
/// here — *can I read that?* — can only be answered by looking at it at the size it
/// will actually be.
///
/// The screen is built top-down as a decision: the pill you are getting, the
/// combinations worth having, the switches to build your own, the size, and only
/// then the looks themselves. The preview at the top redraws as any of it changes,
/// which is what makes free layering safe to offer — an unreadable combination is
/// visibly unreadable before it is committed to.
///
/// Nothing here counts the looks in prose. Every figure the screen quotes comes
/// from `NotchCardFit.allCases`, because a number typed into a sentence is a number
/// that is wrong the day a look is added — which is exactly what happened to the
/// eighteen this screen used to promise.
struct NotchCardFitPickerView: View {
    @Binding var preferences: NotchPreferences

    /// Drives the previews of everything that moves.
    @State private var frame: Int = 0
    /// Amex or Visa, so the awkward case can be checked before it is chosen.
    @State private var showsAmex: Bool = false

    private var number: String { showsAmex ? "378282246310005" : "4242424242424242" }
    private var code: String { showsAmex ? "1234" : "123" }
    private let expiry: String = "09/29"

    private var fit: NotchCardFit { preferences.cardFit }
    private var styling: NotchCardStyling { preferences.cardStyling }
    /// The combination with anything the chosen look cannot do already removed.
    private var applied: NotchCardStyling { styling.applied(to: fit) }

    /// Six invented cards, so the two micro looks can be previewed truthfully.
    ///
    /// The picker cannot read the real book: it is written from the card library on
    /// save, and a user may be standing here before anything has passed. These are
    /// deliberately awkward — a long bank name, a two-word street, a name that will
    /// not fit on one line — because a preview built from tidy data is a preview that
    /// lies about the look you are choosing.
    private static let sampleBook: [NotchCardNote] = [
        NotchCardNote(
            number: "4242424242424242",
            expiry: "09/29",
            code: "123",
            brand: "Visa",
            name: "SARAH MCALLISTER",
            bank: "ING BANK (AUSTRALIA), LTD.",
            addressLine: "1247 Beaumont Crescent",
            locality: "Brunswick VIC  3056",
            country: "Australia",
            // Two of the six have passed, so Two cards can be previewed truthfully:
            // a sample book where everything works would hide the fallback the look
            // actually relies on.
            isWorking: true
        ),
        NotchCardNote(
            number: "5412751234567890",
            expiry: "04/28",
            code: "455",
            brand: "Mastercard",
            isWorking: true
        ),
        NotchCardNote(number: "4111111111111111", expiry: "11/27", code: "091", brand: "Visa"),
        NotchCardNote(number: "6011000990139424", expiry: "02/30", code: "318", brand: "Discover"),
        NotchCardNote(number: "5555555555554444", expiry: "07/26", code: "720", brand: "Mastercard"),
        NotchCardNote(number: "3566002020360505", expiry: "12/29", code: "884", brand: "JCB"),
    ]

    /// The book the previews draw from, with the sample card pinned to the front.
    ///
    /// Amex takes the pinned slot when the Amex sample is showing, so the fifteen-digit
    /// case is visible in the dense looks too rather than only in the roomy ones.
    private var previewBook: [NotchCardNote] {
        guard fit.readsCardBook else { return [] }
        guard showsAmex else { return Self.sampleBook }
        let amex = NotchCardNote(
            number: number,
            expiry: expiry,
            code: code,
            brand: "Amex",
            name: "SARAH MCALLISTER",
            bank: "AMERICAN EXPRESS",
            addressLine: "1247 Beaumont Crescent",
            locality: "Brunswick VIC  3056",
            country: "Australia"
        )
        return [amex] + Self.sampleBook.dropFirst()
    }

    var body: some View {
        List {
            previewSection
            comboSection
            effectSection
            sizeSection
            sampleSection

            ForEach(NotchCardFit.allCases) { option in
                fitSection(option)
            }

            honestySection
        }
        .listSectionSpacing(.compact)
        .listStyle(.insetGrouped)
        .navigationTitle("Fit To The Notch")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: fit)
        // One timer for the whole screen rather than one per preview: several moving
        // fits each running their own clock would drift apart and make the screen
        // look busier than any of them actually are. Each preview then steps at its
        // own real cadence off this one tick, so a combination that changes every
        // 2.2 seconds on the phone changes every 2.2 seconds here too.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.tick))
                frame &+= 1
            }
        }
    }

    /// The screen's single clock, in seconds. The shortest cadence anything uses.
    private static let tick: TimeInterval = 0.6

    /// The frame a fit should be showing, given its own cadence.
    private func frame(for option: NotchCardFit, styling: NotchCardStyling) -> Int {
        let interval = NotchCardFitPlanner.frameInterval(fit: option, styling: styling)
        guard interval > 0 else { return 0 }
        let every = max(1, Int((interval / Self.tick).rounded()))
        return frame / every
    }

    // MARK: - Live preview

    /// What you are actually getting, redrawn as anything above it changes.
    ///
    /// Both surfaces, always. The opened island used to appear here only when
    /// auto-open was switched on, which made the second size slider invisible in the
    /// one place it could be judged — and holding the island open works on every
    /// look, so a preview that hid it was hiding something the user already has.
    private var previewSection: some View {
        Section {
            VStack(spacing: 12) {
                FitIslandStage(plan: livePlan, isMoving: isMoving)

                FitExpandedStage(
                    number: number,
                    expiry: expiry,
                    code: code,
                    styling: styling
                )

                if overflows {
                    overflowNotice
                }

                if panelOverflows {
                    panelOverflowNotice
                }

                if fit.readsCardBook {
                    microNotice
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Your notch")
        } footer: {
            Text(summary)
        }
    }

    private var livePlan: NotchSliverPlan {
        NotchCardFitPlanner.plan(
            fit: fit,
            number: number,
            expiry: expiry,
            code: code,
            frame: frame(for: fit, styling: styling),
            styling: styling,
            book: previewBook
        )
    }

    private var isMoving: Bool {
        NotchCardFitPlanner.frameInterval(fit: fit, styling: styling) > 0
    }

    private var overflows: Bool {
        NotchCardFitPlanner.overflows(livePlan)
    }

    /// One sentence naming the whole combination.
    private var summary: String {
        var parts: [String] = [fit.label]
        if applied.labels { parts.append("labelled") }
        if applied.motion { parts.append("cycling") }
        if applied.markers { parts.append("with markers") }
        if applied.autoOpen { parts.append("opening itself") }
        var sizeNotes: [String] = []
        if abs(styling.clampedScale - 1) > 0.001 {
            sizeNotes.append("slivers at \(Int(styling.clampedScale * 100))%")
        }
        if abs(styling.clampedPanelScale - 1) > 0.001 {
            sizeNotes.append("big surfaces at \(Int(styling.clampedPanelScale * 100))%")
        }
        let sizeNote = sizeNotes.isEmpty
            ? "at the sizes it works out for itself"
            : sizeNotes.joined(separator: " and ")
        return parts.joined(separator: ", ") + ", " + sizeNote + "."
    }

    /// True when the card on the opened island has to shrink itself to stay on a line.
    ///
    /// A different failure from a clipped sliver and worth saying differently: the
    /// island does not cut the number off, it quietly sets it smaller than asked — so
    /// dragging the slider further right past this point makes the number *smaller*,
    /// which is the opposite of what anybody dragging it intends.
    private var panelOverflows: Bool {
        let width = CGFloat(CardDigits.grouped(number).count)
            * panelNumberPoint
            * NotchCardFitPlanner.digitAdvance
        return width > FitExpandedStage.usableWidth
    }

    /// The size the number is drawn at on the opened island, measured not guessed.
    ///
    /// The same call the stage and the pill both make, so the overflow warning is
    /// measured against what is actually drawn.
    private var panelNumberPoint: CGFloat {
        styling.panelPoint(
            forCharacters: CardDigits.grouped(number).count,
            width: FitExpandedStage.usableWidth
        )
    }

    /// The read-it-up-close warning the two dense looks are owed.
    private var microNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Read this one up close", systemImage: "eye.trianglebadge.exclamationmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.indigo)
            Text(fit == .microList
                 ? "Six cards in two 46-point strips works out around four and a half points — below the floor every other look here obeys, and the colours are what make it readable at all. The preview above is at its true size: hold the phone where you normally would before you settle on it."
                 : "A whole billing address in one 46-point strip lands near four points. The preview above is at its true size. It is the only look that shows an address at all, which is the trade it is making.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("Both micro looks are the one place the number is drawn ungrouped: the three spaces grouping costs are the difference between six cards fitting and not fitting.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.indigo.opacity(0.08), in: .rect(cornerRadius: 12))
    }

    /// Said out loud rather than drawn quietly smaller.
    private var panelOverflowNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                "The opened island is overscanning by \(styling.panelOverscanPercent)%",
                systemImage: "arrow.down.right.and.arrow.up.left"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.orange)
            Text("Past the edge the number is wider than the island, so iPhone sets it smaller again to keep it on one line — dragging further right from here makes it smaller, not larger. The card is still whole; it is just no longer growing.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Button {
                preferences.cardStyling.panelScale = largestFittingPanelScale
            } label: {
                Text("Back to edge-touching")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.orange)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.orange.opacity(0.08), in: .rect(cornerRadius: 12))
    }

    /// The largest big-surface size at which the number still sets on one line.
    ///
    /// Walked down in twentieths for the same reason as the sliver version: the sizes
    /// round to the half point on the way through, and a closed form would disagree
    /// with what is actually drawn.
    private var largestFittingPanelScale: Double {
        var attempt = styling.clampedPanelScale
        var trial = styling
        let characters = CardDigits.grouped(number).count
        while attempt >= NotchCardStyling.panelScaleRange.lowerBound {
            trial.panelScale = attempt
            let point = trial.panelPoint(
                forCharacters: characters,
                width: FitExpandedStage.usableWidth
            )
            let width = CGFloat(characters) * point * NotchCardFitPlanner.digitAdvance
            if width <= FitExpandedStage.usableWidth { return attempt }
            attempt -= 0.05
        }
        return NotchCardStyling.panelScaleRange.lowerBound
    }

    /// Said out loud rather than drawn clipped.
    ///
    /// The system does not warn when content overflows a sliver — it simply does
    /// not draw the end of it, which on a card number is the difference between a
    /// usable pill and a wrong one.
    private var overflowNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                "Overscanning by \(styling.overscanPercent)%",
                systemImage: "arrow.left.and.right"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.orange)
            Text("You have asked for type past the edge of the sliver, so iPhone draws as much of it as fits and silently drops the rest. That is what the control above 100% is for — this is only here so it is your decision rather than a surprise.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button {
                    preferences.cardStyling.scale = NotchCardFitPlanner.largestFittingScale(
                        fit: fit,
                        number: number,
                        expiry: expiry,
                        code: code,
                        frame: frame(for: fit, styling: styling),
                        styling: styling
                    )
                } label: {
                    Text("Back to edge-touching")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)

                if applied.labels, !fit.forcesLabels {
                    Button {
                        preferences.cardStyling.labels = false
                    } label: {
                        Text("Drop the labels")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(.orange)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.orange.opacity(0.08), in: .rect(cornerRadius: 12))
    }

    // MARK: - Ready-made combinations

    /// One combination worth having, named.
    private struct Combo: Identifiable {
        let id: String
        let label: String
        let icon: String
        let styling: NotchCardStyling
    }

    private static let combos: [Combo] = [
        Combo(id: "plain", label: "As it comes", icon: "circle", styling: .plain),
        Combo(
            id: "named",
            label: "Named parts",
            icon: "text.badge.checkmark",
            styling: NotchCardStyling(
                labels: true,
                motion: false,
                markers: false,
                autoOpen: false,
                scale: 1,
                panelScale: 1
            )
        ),
        Combo(
            id: "large",
            label: "As large as it goes",
            icon: "textformat.size.larger",
            styling: NotchCardStyling(
                labels: false,
                motion: false,
                markers: false,
                autoOpen: false,
                scale: 1.35,
                // Both surfaces, since this is the one combination whose entire
                // point is size. The big one stops short of the top of its range:
                // past about there the island shrinks the number to keep it on one
                // line, so asking for more would hand back less.
                panelScale: 1.2
            )
        ),
        Combo(
            id: "cycle",
            label: "Cycle the card",
            icon: "arrow.trianglehead.2.clockwise",
            styling: NotchCardStyling(
                labels: false,
                motion: true,
                markers: true,
                autoOpen: false,
                scale: 1,
                panelScale: 1
            )
        ),
        Combo(
            id: "pop",
            label: "Pop then settle",
            icon: "arrow.up.left.and.arrow.down.right",
            styling: NotchCardStyling(
                labels: false,
                motion: false,
                markers: false,
                autoOpen: true,
                scale: 1,
                panelScale: 1
            )
        ),
        Combo(
            id: "everything",
            label: "Everything on",
            icon: "sparkles",
            styling: NotchCardStyling(
                labels: true,
                motion: true,
                markers: true,
                autoOpen: true,
                scale: 1,
                panelScale: 1.1
            )
        ),
    ]

    private var comboSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.combos) { combo in
                        Button {
                            preferences.cardStyling = combo.styling
                        } label: {
                            comboChip(combo)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
            .contentMargins(.horizontal, 4)
        } header: {
            Text("Start from one of these")
        } footer: {
            Text("A starting point, not a limit — everything below stays free to change afterwards.")
        }
    }

    private func comboChip(_ combo: Combo) -> some View {
        let isCurrent = combo.styling == styling
        return HStack(spacing: 5) {
            Image(systemName: combo.icon)
                .font(.system(size: 11, weight: .semibold))
            Text(combo.label)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(isCurrent ? Color.black : Color.primary)
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(isCurrent ? Color.teal : Color.secondary.opacity(0.14), in: Capsule())
    }

    // MARK: - Effects

    private var effectSection: some View {
        Section {
            effectToggle(
                title: "Open Itself",
                detail: "Pops the island open at full size, then settles onto the look",
                icon: "arrow.up.left.and.arrow.down.right",
                isOn: $preferences.cardStyling.autoOpen,
                supported: !fit.opensItself,
                unsupportedNote: "\(fit.label) already does this"
            )
            effectToggle(
                title: "Labels",
                detail: "Names each part, so the security code is obvious",
                icon: "text.badge.plus",
                isOn: $preferences.cardStyling.labels,
                supported: fit.supportsLabels && !fit.forcesLabels,
                unsupportedNote: fit.labelsUnavailableReason
            )
            effectToggle(
                title: "Motion",
                detail: "Cycles through the parts of the card the look leaves out",
                icon: "arrow.trianglehead.2.clockwise",
                isOn: $preferences.cardStyling.motion,
                supported: fit.supportsMotion,
                unsupportedNote: fit.isAnimated
                    ? "\(fit.label) already moves"
                    : "\(fit.label) already shows the whole card"
            )
            effectToggle(
                title: "Progress Markers",
                detail: "Dots showing how far through a cycle the pill has got",
                icon: "ellipsis.circle",
                isOn: $preferences.cardStyling.markers,
                supported: fit.supportsMarkers && !fit.marksItsOwnCycle,
                unsupportedNote: fit.marksItsOwnCycle
                    ? "\(fit.label) draws its own marker"
                    : "Nothing cycles yet — switch Motion on first"
            )
        } header: {
            Text("Layer these on top")
        } footer: {
            Text("Effects combine. Anything the chosen look cannot do is greyed out with the reason, rather than switched on and silently ignored.")
        }
    }

    private func effectToggle(
        title: String,
        detail: String,
        icon: String,
        isOn: Binding<Bool>,
        supported: Bool,
        unsupportedNote: String
    ) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(supported ? Color.teal : Color.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                    Text(supported ? detail : unsupportedNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .tint(.teal)
        .disabled(!supported)
        .sensoryFeedback(.selection, trigger: isOn.wrappedValue)
    }

    // MARK: - Size

    private var sizeSection: some View {
        Section {
            sizeSlider(
                title: "Beside the camera",
                detail: "The two slivers of the closed island",
                icon: "rectangle.split.2x1",
                value: $preferences.cardStyling.scale,
                range: NotchCardStyling.scaleRange,
                percent: Int(styling.clampedScale * 100),
                isMoved: abs(styling.clampedScale - 1) > 0.001,
                reset: { preferences.cardStyling.scale = 1 }
            )

            sizeSlider(
                title: "Opened island and Lock Screen",
                detail: "The big card, and the circle beside the island",
                icon: "rectangle.on.rectangle",
                value: $preferences.cardStyling.panelScale,
                range: NotchCardStyling.panelScaleRange,
                percent: Int(styling.clampedPanelScale * 100),
                isMoved: abs(styling.clampedPanelScale - 1) > 0.001,
                reset: { preferences.cardStyling.panelScale = 1 }
            )
        } header: {
            Text("Text size")
        } footer: {
            Text("100% is edge-touching: every look is already drawn as large as its space physically allows, with the longest line against the edge. That is the floor, which is why neither control goes below it. Everything above is overscan — at 160% the ends of the longest line genuinely run off the strip, and the preview shows exactly how far. Two controls because they are two different surfaces: the first is the 46-point slivers, the second is the opened island, the Lock Screen card and the circle.")
        }
    }

    private func sizeSlider(
        title: String,
        detail: String,
        icon: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        percent: Int,
        isMoved: Bool,
        reset: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(.teal)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text("\(percent)%")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(isMoved ? Color.teal : .secondary)
            }

            HStack {
                Image(systemName: "arrow.left.and.right.square")
                    .foregroundStyle(.secondary)
                Slider(value: value, in: range, step: 0.05)
                    .tint(.teal)
                Image(systemName: "textformat.size.larger")
                    .foregroundStyle(.secondary)
            }

            if isMoved {
                Button("Back to edge-touching", action: reset)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.teal)
            } else {
                Text("Edge-touching — the longest line is against the edge")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .sensoryFeedback(.selection, trigger: percent)
    }

    // MARK: - Sample

    private var sampleSection: some View {
        Section {
            Picker("Sample", selection: $showsAmex) {
                Text("Visa · 16 digits").tag(false)
                Text("Amex · 15 digits").tag(true)
            }
            .pickerStyle(.segmented)
        } footer: {
            Text(showsAmex
                 ? "Amex is the awkward one: fifteen digits and a four-digit code, so it is worth seeing before you settle on a combination. It groups as 4-4-4-3 here, the same as everywhere else in the app — and the halved looks now split it between groups rather than through the middle of one."
                 : "A well-known test number that belongs to nobody. Your own cards are drawn exactly the same way.")
        }
    }

    // MARK: - One fit

    private func fitSection(_ option: NotchCardFit) -> some View {
        Section {
            Button {
                preferences.cardFit = option
            } label: {
                header(option)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 10) {
                FitIslandStage(
                    plan: plan(for: option),
                    isMoving: NotchCardFitPlanner.frameInterval(fit: option, styling: styling) > 0
                )

                if option == .expand || option == .settle {
                    // The two fits whose behaviour starts with the *expanded*
                    // island, so showing only the collapsed strip would
                    // misrepresent them.
                    FitExpandedStage(
                        number: number,
                        expiry: expiry,
                        code: code,
                        styling: styling
                    )
                }

                Text(option.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }

    private func header(_ option: NotchCardFit) -> some View {
        HStack(spacing: 12) {
            Image(systemName: option.icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(fit == option ? Color.teal : Color.secondary)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 3) {
                FlowLayout(spacing: 6, lineSpacing: 4) {
                    Text(option.label)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)

                    if option == NotchPreferences.default.cardFit {
                        tag("DEFAULT", tint: .secondary)
                    }
                    if option.isAnimated {
                        tag("MOVES", tint: .orange)
                    }
                    if option.showsWholeCard {
                        tag("WHOLE CARD", tint: .green)
                    }
                    if option.isStacked {
                        tag("FULL HEIGHT", tint: .blue)
                    }
                }
            }

            Spacer(minLength: 0)

            Image(systemName: fit == option ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(fit == option ? Color.teal : Color.secondary.opacity(0.35))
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

    /// Each look drawn with the combination currently switched on.
    ///
    /// Deliberately not drawn plain: the effects are the point of the screen, so a
    /// row that ignored them would be showing something the user cannot get.
    private func plan(for option: NotchCardFit) -> NotchSliverPlan {
        NotchCardFitPlanner.plan(
            fit: option,
            number: number,
            expiry: expiry,
            code: code,
            frame: frame(for: option, styling: styling),
            styling: styling,
            // Every row gets the sample book, not just the chosen look: the two micro
            // rows are unreadable as a single repeated card, and a row that shows one
            // card six times is not showing the look it is offering.
            book: option.readsCardBook ? Self.sampleBook : []
        )
    }

    // MARK: - Honesty

    private var honestySection: some View {
        Section {
            row(
                icon: "square.stack.3d.up",
                tint: .teal,
                title: "The effects are separate from the look",
                detail: "Eighteen looks and four switches is not a list anybody could pick from, so the two are kept apart: choose the shape, then decide what runs on top of it. The preview at the top of this screen is always the combination you are actually getting."
            )
            row(
                icon: "checkmark.circle.fill",
                tint: .green,
                title: "\(stillCount) of these looks never change by themselves",
                detail: "They look the same whether the app is open or closed. Switching Motion on changes that, for the ones that have something left to show."
            )
            row(
                icon: "exclamationmark.triangle.fill",
                tint: .orange,
                title: "Anything that moves only moves while the app is open",
                detail: "\(movingNames) are animating on this screen because the app is running, and so is anything you switch Motion on for. iPhone will not animate a notch pill for an app that is closed — with the app shut they hold on one readable frame instead of looping."
            )
            row(
                icon: "rectangle.grid.1x2",
                tint: .blue,
                title: "The big ones use the height, not the width",
                detail: "A sliver is only about 50 points across but 37 tall. The looks marked FULL HEIGHT stack two or three lines up it instead of setting one line and wasting the rest — which is the only reason a whole card can be read there at all."
            )
            row(
                icon: "ruler",
                tint: .indigo,
                title: "Nothing here is guesswork",
                detail: "Fifty points across, thirty-three usable down, a monospaced digit at roughly 0.6 of its type size and a line at 1.16. Every size is that arithmetic rather than taste — the size sliders multiply it, and the preview tells you when the result no longer fits."
            )
            row(
                icon: "number",
                tint: .green,
                title: "The number is grouped in fours in every look, with no exceptions",
                detail: "Every look here cuts the number from its grouped form and splits between groups rather than through the middle of one — including Amex, which is grouped 4-4-4-3 and used to be halved eight and seven. The two micro looks used to be the exception, on the grounds that the three spaces were what made them fit; they are grouped now too, and pay for it with half a point of type rather than with the shape of the number."
            )
            row(
                icon: "hand.tap.fill",
                tint: .teal,
                title: "Holding the island always works",
                detail: "Whatever you pick, pressing and holding the island opens it and shows the whole card at full size. All of this is about what you get without doing that."
            )
        } header: {
            Text("What actually moves")
        }
    }

    private var movingFits: [NotchCardFit] { NotchCardFit.allCases.filter(\.isAnimated) }
    private var stillCount: Int { NotchCardFit.allCases.count - movingFits.count }

    private var movingNames: String {
        let names = movingFits.map(\.label)
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    private func row(icon: String, tint: Color, title: String, detail: String) -> some View {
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
}

// MARK: - Stages

/// The collapsed island at the width the system gives it, with one plan in it.
///
/// The width and height are `NotchMetrics`' own figures rather than round numbers
/// picked to look right, so a plan that overflows here overflows on the phone.
private struct FitIslandStage: View {
    let plan: NotchSliverPlan
    /// Whether this plan advances by itself, which decides the text transition.
    let isMoving: Bool

    var body: some View {
        HStack(spacing: 0) {
            piece(plan.leading)
                .frame(width: NotchMetrics.compactSliverWidth, alignment: .center)

            Spacer(minLength: 0)
                .frame(width: NotchMetrics.cutoutWidth)

            piece(plan.trailing)
                .frame(width: NotchMetrics.compactSliverWidth, alignment: .center)
        }
        .frame(height: NotchMetrics.compactHeight)
        .frame(width: NotchMetrics.collapsedWidth)
        .background(Color.black, in: Capsule())
        .frame(maxWidth: .infinity)
        .animation(.snappy(duration: 0.28), value: plan)
    }

    @ViewBuilder
    private func piece(_ piece: NotchSliverPiece) -> some View {
        switch piece {
        case .glyph:
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.teal)
        case .text(let value):
            Text(value)
                .font(.system(size: plan.fontSize, weight: .heavy, design: .monospaced))
                .tracking(plan.tracking)
                .foregroundStyle(.teal)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(isMoving ? .numericText() : .identity)
        case .stack(let lines):
            NotchSliverStack(lines: lines) { line in
                Text(line.text)
                    .font(.system(size: line.size, weight: .heavy, design: .monospaced))
                    .tracking(line.tracking)
                    // The preview has to separate the cards the same way the pill
                    // does, or the micro list is being judged on a look nobody gets.
                    .foregroundStyle(Self.tint(for: line))
                    .contentTransition(isMoving ? .numericText() : .identity)
            }
        case .brickPair(let digits, let codes):
            NotchBrickPair(digits: digits, codes: codes) { line in
                Text(line.text)
                    .font(.system(size: line.size, weight: .heavy, design: .monospaced))
                    .tracking(line.tracking)
                    .foregroundStyle(Self.tint(for: line))
            }
        case .countdown:
            Text("4:31")
                .font(.system(size: plan.fontSize, weight: .heavy, design: .monospaced))
                .foregroundStyle(.teal)
        case .none:
            Color.clear
        }
    }

    /// The preview's own card wheel, matching what the pills draw.
    ///
    /// The three styles pick these out of their own palettes; the preview has no
    /// palette, so it keeps a wheel of the same length in the same order. Six colours
    /// because six is what the micro list holds.
    private static func tint(for line: NotchSliverLine) -> Color {
        guard let index = line.tintIndex else {
            return line.isKey ? Color.teal : .white
        }
        let wheel: [Color] = [.teal, .green, .cyan, .orange, .mint, .pink]
        return wheel[((index % wheel.count) + wheel.count) % wheel.count]
    }
}

/// The island opened, which is what the second size slider drives.
///
/// Shown for every look rather than only for auto-open: holding the island open
/// works whatever is chosen, and the big-surface slider cannot be judged without it.
private struct FitExpandedStage: View {
    let number: String
    let expiry: String
    let code: String
    /// Carried in so the size slider is visible as it is dragged.
    let styling: NotchCardStyling

    /// Points of card the opened island can hold on one line.
    ///
    /// `NotchMetrics.expandedWidth` less the 18 points of padding either side, less a
    /// little for the trailing edge. What the overflow warning is measured against.
    static let usableWidth: CGFloat = NotchMetrics.expandedWidth - 40

    /// The size the number is drawn at here, measured rather than guessed.
    ///
    /// The same call the pill itself makes, against this stage's own width, so a
    /// number touching the edge in the preview touches the edge on the phone. It
    /// used to be a flat nineteen points in both places, which meant the preview
    /// agreed with the pill only because the two were wrong in the same way.
    private var numberPoint: CGFloat {
        styling.panelPoint(
            forCharacters: CardDigits.grouped(number).count,
            width: Self.usableWidth
        )
    }

    /// The size the two code chips are drawn at beside it.
    private var fieldPoint: CGFloat {
        styling.panelPoint(
            forCharacters: max(expiry.count, code.count, 1),
            width: NotchMetrics.cardFieldWidth
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CardDigits.grouped(number))
                .font(.system(size: numberPoint, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            HStack(spacing: 18) {
                field("EXP", expiry)
                field("CVV", code)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black, in: .rect(cornerRadius: 34, style: .continuous))
        .animation(.snappy(duration: 0.2), value: styling.clampedPanelScale)
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 8, weight: .bold, design: .rounded))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.5))
            Text(value)
                .font(.system(size: fieldPoint, weight: .semibold, design: .monospaced))
                .foregroundStyle(.teal)
        }
    }
}
