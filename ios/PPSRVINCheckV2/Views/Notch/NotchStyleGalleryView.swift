import SwiftUI

/// Every look, in every style, on every surface it is actually drawn on.
///
/// The style picker shows one look at a time and the fit picker shows one style
/// at a time, so the one question neither could answer was the obvious one: does
/// this look hold up in the skin I have chosen? Four styles times the whole fit
/// list is too many combinations to check by opening two pickers repeatedly, and
/// combinations nobody looks at are exactly where a style quietly stops working.
///
/// Everything here is drawn through the real pill views with a real content state,
/// not through a second rendering path. A gallery that draws its own approximation
/// of a look can agree with itself while disagreeing with the notch.
struct NotchStyleGalleryView: View {
    /// The style being shown. Starts on whatever is actually in use.
    @State private var style: NotchStyle = NotchStylePreference.current
    /// Set once the sample card has been built, so it is built once rather than
    /// on every scroll tick.
    @State private var anchor: Date = .now

    /// The look every preview here is drawn in: the style being browsed, with the
    /// user's own accent, effects and sizes. Built the same way the real pills'
    /// payloads are, so the gallery cannot agree with itself while disagreeing
    /// with the notch.
    private var look: NotchLook {
        NotchLook(style: style, preferences: NotchPreferencesStore.current)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                styleChooser

                ForEach(NotchCardFit.allCases) { fit in
                    lookCard(fit)
                }

                footer
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Style Gallery")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Choosing a style

    private var styleChooser: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(NotchCardFit.allCases.count) looks × \(NotchStyle.allCases.count) styles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(NotchStyle.allCases) { candidate in
                        Button {
                            style = candidate
                        } label: {
                            styleChip(candidate)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .contentMargins(.horizontal, 0)

            // Looking at a style here does not switch to it. The gallery is for
            // comparing, and a screen that silently restyled the Lock Screen every
            // time you scrolled past a swatch would be a trap.
            if style != NotchStylePreference.current {
                Text("Previewing only — your notch is still set to \(NotchStylePreference.current.displayName).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func styleChip(_ candidate: NotchStyle) -> some View {
        let palette = candidate.activePalette
        let isChosen = candidate == style
        return HStack(spacing: 7) {
            Circle()
                .fill(palette.accent)
                .frame(width: 9, height: 9)
            Text(candidate.displayName)
                .font(.subheadline.weight(isChosen ? .semibold : .regular))
        }
        .foregroundStyle(isChosen ? Color.primary : Color.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Capsule().fill(isChosen ? Color.primary.opacity(0.10) : Color.primary.opacity(0.04))
        )
        .overlay(
            Capsule().stroke(isChosen ? palette.accent.opacity(0.7) : .clear, lineWidth: 1.5)
        )
    }

    // MARK: - One look

    private func lookCard(_ fit: NotchCardFit) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(fit.label)
                    .font(.headline)
                Spacer(minLength: 0)
                Text(sizeNote(fit))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            surface("Closed island") {
                CollapsedIslandStage {
                    CopiedCardPill(slot: .compactLeading, look: look, state: card, fit: fit)
                } trailing: {
                    CopiedCardPill(slot: .compactTrailing, look: look, state: card, fit: fit)
                }
            }

            surface("Opened island") {
                ExpandedIslandStage {
                    CopiedCardPill(slot: .expandedLeading, look: look, state: card, fit: fit)
                } trailing: {
                    CopiedCardPill(slot: .expandedTrailing, look: look, state: card, fit: fit)
                } bottom: {
                    CopiedCardPill(slot: .expandedBottom, look: look, state: card, fit: fit)
                }
            }

            surface("Circle") {
                HStack {
                    CopiedCardPill(slot: .minimal, look: look, state: card, fit: fit)
                        .padding(5)
                        .background(Circle().fill(Color.black))
                    Spacer(minLength: 0)
                }
            }

            surface("Lock Screen") {
                LockScreenStage(tint: look.activityBackgroundTint) {
                    CopiedCardPill(slot: .lockScreen, look: look, state: card, fit: fit)
                }
            }

            ForEach(notes(fit), id: \.self) { note in
                Label(note, systemImage: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16, style: .continuous))
    }

    private func surface<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name.uppercased())
                .font(.system(size: 9, weight: .heavy))
                .tracking(0.8)
                .foregroundStyle(.tertiary)
            content()
        }
    }

    // MARK: - What the phone will not honour

    /// Honest notes about a combination, rather than letting a system limit look
    /// like a broken look.
    private func notes(_ fit: NotchCardFit) -> [String] {
        var notes: [String] = []
        let plan = card.sliverPlan(look: look, fit: fit)

        if NotchCardFitPlanner.overflows(plan, face: look.face) {
            notes.append("Asks for more room than a sliver has, so the system will clip it. Try a shorter look or a smaller type size.")
        }

        switch fit {
        case .settle, .expand:
            notes.append("Needs the island to open itself. iOS does not let an app force that, so this look only reaches full size when you press and hold.")
        default:
            break
        }

        if fit.readsCardBook && NotchCardBook.current.isEmpty {
            notes.append("Shows several saved cards. Your list is empty here, so it is drawing the copied card alone.")
        }

        if let face = style.bundledFace, !NotchTypeface.isAvailable(face) {
            notes.append("\(face.postScriptName) did not load, so this is falling back to the system face.")
        }

        return notes
    }

    /// The size this look actually reaches on this style, which is the whole
    /// reason the gallery is per style rather than per look.
    private func sizeNote(_ fit: NotchCardFit) -> String {
        let plan = card.sliverPlan(look: look, fit: fit)
        let sizes = [plan.leading, plan.trailing].flatMap { piece -> [CGFloat] in
            switch piece {
            case .stack(let lines): return lines.map(\.size)
            case .brickPair(let digits, let codes): return (digits + codes).map(\.size)
            case .text, .glyph, .countdown: return [plan.fontSize]
            case .none: return []
            }
        }
        guard let largest = sizes.max() else { return "" }
        return String(format: "%.1fpt", Double(largest))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("The circle only appears when another Live Activity is sharing the island. That is the system's rule, not a setting — it is shown here because it is a real surface your card can land on.")
            Text("Sizes are what each look reaches in this style. They differ between styles because each face has its own letter widths, and every look is drawn as large as its face physically allows.")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.top, 4)
    }

    // MARK: - Sample card

    /// A plainly invented card, and deliberately a well-known test number.
    ///
    /// `4242 4242 4242 4242` is Stripe's public test card: it belongs to nobody and
    /// works nowhere, which is the only kind of number that belongs on a screen
    /// whose entire job is showing a card in full.
    private var card: CopiedCardActivityAttributes.ContentState {
        CopiedCardActivityAttributes.ContentState(
            number: "4242424242424242",
            expiry: "09/29",
            code: "123",
            brand: "VISA",
            copiedAt: anchor,
            expiresAt: anchor.addingTimeInterval(300),
            frame: 0,
            look: look,
            // The real book, read here in the app where it can be, and carried the
            // way a real pill carries it — so the dense looks preview with the
            // cards they would actually draw.
            book: NotchCardBook.current
        )
    }
}
