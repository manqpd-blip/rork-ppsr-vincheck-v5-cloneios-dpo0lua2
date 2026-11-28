import Foundation
import SwiftUI

/// Everything a pill needs in order to draw itself, carried inside the pill.
///
/// **Why this exists.** The pills are drawn by the widget extension, a separate
/// process. Until now that process was expected to open the App Group at draw
/// time and read the chosen style, accent, fit, effects, sizes and switches out
/// of it. When that read comes back empty — a missing or mismatched entitlement,
/// a container the extension cannot open, a device that has not been given the
/// key — nothing fails: every pill quietly draws in Signal with the default fit,
/// while the app's own Settings screen (which reads the same box from the side
/// that *can* open it) keeps showing the choice the user made. That is exactly
/// the symptom that was reported, on the simulator and on TestFlight alike.
///
/// So the look now travels inside the activity's own content state. ActivityKit
/// delivers that payload to the drawing process itself, with no shared storage
/// in between, and the pill draws what it was handed. A change to any setting
/// re-sends the look to every pill already up; a freshly raised pill is born
/// with it. Shared storage is kept only as the *fallback* for a pill raised
/// from a process that has nothing better — see `stored` — and for payloads
/// from an older build that carry no look at all.
///
/// Compiled into both targets, so it depends on nothing but SwiftUI and the
/// notch models that already live in both.
nonisolated struct NotchLook: Codable, Hashable, Sendable {
    /// Which visual language the pill is drawn in.
    var style: NotchStyle
    /// The signature colour for that style, already resolved for *this* style.
    var accent: NotchAccent
    /// How the copied card is fitted to the two slivers.
    var cardFit: NotchCardFit
    /// The effects layered on the fit and both size controls.
    var cardStyling: NotchCardStyling
    /// The self-driving clock on the run and screen-check pills.
    var showsElapsed: Bool
    /// The passed / dead / requeued counts on the run pill.
    var showsTallies: Bool
    /// The newest card row on the standby pill.
    var showsNewestLine: Bool
    /// How long a settled pill stays up. Never drawn; carried so the payload is
    /// a complete description of the user's notch rather than most of one.
    var linger: NotchLinger

    /// The look for one style, with everything else taken from the preferences.
    init(style: NotchStyle, preferences: NotchPreferences) {
        self.style = style
        self.accent = preferences.accent(for: style)
        self.cardFit = preferences.cardFit
        self.cardStyling = preferences.cardStyling
        self.showsElapsed = preferences.showsElapsed
        self.showsTallies = preferences.showsTallies
        self.showsNewestLine = preferences.showsNewestLine
        self.linger = preferences.linger
    }

    /// The look the user has actually chosen, read from shared storage.
    ///
    /// The right answer in the app process, which owns the storage. In the
    /// widget process it is the *best available* answer for a pill raised with
    /// the app closed — the Action Button and the Control Centre routes — and it
    /// may come back as the defaults; the app re-sends the true look the moment
    /// it is next in the foreground. Nothing that draws a pill should call this
    /// when the pill's own payload carries a look.
    static var stored: NotchLook {
        NotchLook(style: NotchStylePreference.current, preferences: NotchPreferencesStore.current)
    }

    /// The look every pill shipped with before any of this was configurable.
    static let fallback = NotchLook(style: .signal, preferences: .default)

    /// The palette to draw with: the style's own, recoloured by the accent.
    var palette: NotchPalette { style.palette(accent) }

    /// The lettering the size rule measures this look against.
    var face: NotchTypeface.Face { style.face }

    /// What the system paints behind the Lock Screen pill.
    var activityBackgroundTint: Color { style.activityBackgroundTint }

    /// One line naming the look, for logs and the Pill Health screen.
    var summary: String {
        var parts: [String] = [style.displayName]
        if accent != .signature { parts.append(accent.label) }
        parts.append(cardFit.label)
        let applied = cardStyling.applied(to: cardFit)
        if applied.activeCount > 0 { parts.append("+\(applied.activeCount)") }
        if cardStyling.isResized {
            parts.append("\(cardStyling.overscanPercent)% / \(cardStyling.panelOverscanPercent)%")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Tolerant coding

    private enum CodingKeys: String, CodingKey {
        case style, accent, cardFit, cardStyling
        case showsElapsed, showsTallies, showsNewestLine, linger
    }

    /// Decodes what is there and defaults what is not.
    ///
    /// A payload is written by one build and may be read by the next. A future
    /// field missing from an old pill must land on its default, not throw and
    /// take the whole content state — and the pill with it — down.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = NotchLook.fallback
        style = try container.decodeIfPresent(NotchStyle.self, forKey: .style) ?? fallback.style
        accent = try container.decodeIfPresent(NotchAccent.self, forKey: .accent) ?? fallback.accent
        cardFit = try container.decodeIfPresent(NotchCardFit.self, forKey: .cardFit) ?? fallback.cardFit
        cardStyling = try container.decodeIfPresent(NotchCardStyling.self, forKey: .cardStyling) ?? fallback.cardStyling
        showsElapsed = try container.decodeIfPresent(Bool.self, forKey: .showsElapsed) ?? fallback.showsElapsed
        showsTallies = try container.decodeIfPresent(Bool.self, forKey: .showsTallies) ?? fallback.showsTallies
        showsNewestLine = try container.decodeIfPresent(Bool.self, forKey: .showsNewestLine) ?? fallback.showsNewestLine
        linger = try container.decodeIfPresent(NotchLinger.self, forKey: .linger) ?? fallback.linger
    }
}

/// Proof that a pill was actually drawn, left behind by the process that drew it.
///
/// The one thing the app cannot see is what the widget extension does. It can
/// push a payload and hope; it cannot watch the render. So the extension leaves
/// a small note in shared storage every time it draws a pill — which style, which
/// pill, when, and whether the bundled faces resolved in *that* process — and the
/// Pill Health screen reads it back.
///
/// If the note never arrives, that is itself the diagnosis: the extension cannot
/// reach shared storage from its side, which is precisely why the pills used to
/// ignore every setting. It no longer matters for drawing — the look travels in
/// the payload — but it is worth being able to see.
nonisolated struct NotchDrawReport: Codable, Hashable, Sendable {
    /// The style the pill was drawn in.
    var style: NotchStyle
    /// Which pill: `run`, `check`, `standby`, `copied-card`.
    var pill: String
    /// When the draw happened, by the drawing process's clock.
    var drawnAt: Date
    /// True when the look came out of the payload rather than a fallback read.
    var carriedLook: Bool
    /// True when the style's bundled face resolved in the drawing process.
    var faceAvailable: Bool
}

nonisolated enum NotchDrawHeartbeat {
    private static let key = "notch_draw_heartbeat_v1"

    /// Writes are skipped while the last note is this fresh and says the same
    /// thing. A moving fit redraws every six-tenths of a second, and a diagnostic
    /// should not cost the pill it is diagnosing anything measurable.
    private static let quietPeriod: TimeInterval = 2

    private static var defaults: UserDefaults? {
        AppGroup.defaults
    }

    /// The most recent draw the extension managed to report, if any ever landed.
    static var last: NotchDrawReport? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(NotchDrawReport.self, from: data)
    }

    /// Leaves a note that a pill was just drawn in this look.
    ///
    /// Safe to call from a view body: it never throws, never blocks on anything
    /// but the defaults cache, and skips itself when the last note is recent.
    @discardableResult
    static func record(_ look: NotchLook, pill: String, carriedLook: Bool, now: Date = Date()) -> Bool {
        if let last, last.style == look.style, last.pill == pill,
           now.timeIntervalSince(last.drawnAt) < quietPeriod {
            return false
        }
        let faceAvailable = look.style.bundledFace.map(NotchTypeface.isAvailable) ?? true
        let report = NotchDrawReport(
            style: look.style,
            pill: pill,
            drawnAt: now,
            carriedLook: carriedLook,
            faceAvailable: faceAvailable
        )
        guard let data = try? JSONEncoder().encode(report) else { return false }
        defaults?.set(data, forKey: key)
        return true
    }

    /// Forgets the last note. Used by the Pill Health screen to re-test from nothing.
    static func clear() {
        defaults?.removeObject(forKey: key)
    }
}
