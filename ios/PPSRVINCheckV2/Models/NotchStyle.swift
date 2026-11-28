import SwiftUI

/// Which visual language the Dynamic Island and Lock Screen pills are drawn in.
///
/// Compiled into both the app and the widget extension, so — like the activity
/// attributes — it depends on nothing but SwiftUI. The app writes the choice, the
/// widget reads it, and both draw from the same palette so an in-app preview and
/// the real pill cannot drift apart.
nonisolated enum NotchStyle: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    /// Machined dark instrument: a segmented dial, hero numerals, lit rim.
    case signal
    /// Phosphor CRT console: pure black, DEC terminal lettering, block meters.
    case terminal
    /// Clinical patient monitor: mint trace over a measuring grid, dot-matrix counts.
    case vitals
    /// Split-flap departure board: tall condensed board lettering, flapping figures.
    case departures

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .signal: "Signal"
        case .terminal: "Terminal"
        case .vitals: "Vitals Monitor"
        case .departures: "Departures"
        }
    }

    /// One line, for the row under the name in the picker.
    var tagline: String {
        switch self {
        case .signal: "Machined dark glass, a segmented dial and hero numerals"
        case .terminal: "Phosphor green on black, DEC terminal lettering"
        case .vitals: "Heartbeat trace and dot-matrix readouts"
        case .departures: "Split-flap board lettering, the biggest card on the strip"
        }
    }

    /// The longer explanation, shown under the selected style's preview.
    var blurb: String {
        switch self {
        case .signal:
            return "A milled instrument face: layered dark glass with a lit rim, a segmented dial whose arcs sit at their true positions so the shape of the run reads without labels, and the completed count set large enough to be the only thing you need to look at."
        case .terminal:
            return "Console output on pure black, set in a genuine VT320 terminal face, with scanlines and a soft phosphor bloom. Progress is a bracketed meter of hard blocks. When a run lands the whole panel inverts."
        case .departures:
            return "A split-flap departure board — the one object built for the job this app keeps asking of a 50-point strip: fitting a long string into a narrow bay. Set in tall condensed board lettering whose figures are a fifth narrower than the system face at the same letter height, which is why this style puts more ink on the strip than any of the other three. Figures flap over as they change rather than fading."
        case .vitals:
            return "A heartbeat trace whose shape is built from your real tallies — a tall spike for every pass, a flat notch for every dead card, a small bump for every requeue. Counts are set in a dot-matrix display face and roll over as they change. Dead cards put the panel into alarm."
        }
    }

    /// The palette every view in this style draws from, before any accent.
    var palette: NotchPalette {
        switch self {
        case .signal: .signal
        case .terminal: .terminal
        case .vitals: .vitals
        case .departures: .departures
        }
    }

    /// The palette to actually draw with, once the chosen accent is applied.
    ///
    /// Where an accent lands differs by style, because the signature colour means
    /// something different in each. Terminal's phosphor *is* its lettering, so an
    /// amber Terminal has to be amber all the way through or it reads as a green
    /// screen with amber trim. Vitals' accent is the trace rather than the type, so
    /// its near-white lettering stays put. Signal's is a highlight over neutral ink.
    ///
    /// Outcome colours — danger and warning — are never recoloured. They mean dead
    /// and held, and letting an accent overwrite them would allow a user to paint
    /// passes and failures the same colour.
    func palette(_ accent: NotchAccent) -> NotchPalette {
        let base = palette
        guard let tone = accent.tone else { return base }
        switch self {
        case .terminal: return base.phosphor(tone)
        case .vitals: return base.trace(tone)
        case .signal: return base.signature(tone)
        // A departure board's bays are lit in one colour and its lettering is that
        // colour, so an accent has to carry the type with it — the same reasoning
        // as Terminal, for the same kind of object.
        case .departures: return base.phosphor(tone)
        }
    }

    /// The palette for this style with whatever accent the user has chosen.
    ///
    /// Reads the App Group, so the widget process and the app's own preview reach
    /// the same answer without either being told.
    var activePalette: NotchPalette {
        palette(NotchPreferencesStore.current.accent(for: self))
    }

    /// What sits behind the Lock Screen pill.
    ///
    /// Every style now commits to its own near-black paper rather than the system's
    /// translucent grey. Signal used to be the exception, letting the wallpaper
    /// through at 62% — which is a large part of why it read as a notification
    /// rather than an object, and why it looked dated beside the other two.
    var activityBackgroundTint: Color {
        palette.canvas
    }

    /// Ordered swatches for the picker's colour chips.
    func swatches(_ accent: NotchAccent = .signature) -> [Color] {
        let palette = self.palette(accent)
        switch self {
        case .signal: return [palette.canvas, palette.accent, palette.success, palette.danger]
        case .terminal: return [palette.canvas, palette.accent, palette.warning, palette.danger]
        case .vitals: return [palette.canvas, palette.accent, palette.highlight, palette.danger]
        case .departures: return [palette.canvas, palette.accent, palette.highlight, palette.danger]
        }
    }

    /// True when this style is set in a bundled display face rather than the
    /// system one. Drives the "real lettering" note in the picker.
    var usesBundledFace: Bool { bundledFace != nil }

    /// The bundled face this style is set in, if it is set in one.
    var bundledFace: NotchTypeface.Face? {
        switch self {
        case .signal: nil
        case .terminal: NotchTypeface.terminal
        case .vitals: NotchTypeface.dotMatrix
        case .departures: NotchTypeface.board
        }
    }

    /// The metrics the size rule measures this style's text against.
    ///
    /// Signal is set in the system face, which is described in the same terms so
    /// that every style measures through one type rather than one style measuring
    /// properly and the rest being estimated.
    var face: NotchTypeface.Face { bundledFace ?? NotchTypeface.system }
}

/// The fixed colours one notch style is built from.
///
/// Deliberately literal values rather than semantic system colours: these pills
/// are meant to look like specific objects, and a palette that shifts with
/// appearance settings would undo that.
nonisolated struct NotchPalette {
    /// The paper the whole pill sits on.
    let canvas: Color
    /// A slightly raised surface for inset panels and chips.
    let panel: Color
    /// Primary lettering.
    let ink: Color
    /// Secondary lettering and inactive marks.
    let inkDim: Color
    /// The style's signature colour.
    let accent: Color
    /// A brighter form of the accent, for the one thing that should draw the eye.
    let highlight: Color
    /// Held, parked and mixed outcomes.
    let warning: Color
    /// Dead cards and failures.
    let danger: Color
    /// Passes.
    let success: Color
    /// Rules, grids and empty meter cells.
    let grid: Color
    /// Work that is under way but has produced no answer yet.
    ///
    /// Its own slot rather than a reuse of `accent`, because the shared keyline
    /// function used to test `self == .signal` inside itself to keep Signal's
    /// indigo reading stage — one style's identity leaking into code that every
    /// style runs through. It belongs in the palette, which is where a style's
    /// colours are supposed to live.
    let process: Color

    static let signal = NotchPalette(
        canvas: Color(notchRGB: 0x080A0E),
        panel: Color(notchRGB: 0x161B23),
        ink: Color.white,
        inkDim: Color.white.opacity(0.55),
        accent: Color(notchRGB: 0x2FD4C4),
        highlight: Color(notchRGB: 0x6DF5E8),
        warning: Color(notchRGB: 0xFFA93A),
        danger: Color(notchRGB: 0xFF4D5E),
        success: Color(notchRGB: 0x3DDC84),
        grid: Color.white.opacity(0.13),
        process: Color(notchRGB: 0x7C6CFF)
    )

    static let terminal = NotchPalette(
        canvas: Color(notchRGB: 0x000000),
        panel: Color(notchRGB: 0x06120A),
        ink: Color(notchRGB: 0x33FF66),
        inkDim: Color(notchRGB: 0x1FA34A),
        accent: Color(notchRGB: 0x33FF66),
        highlight: Color(notchRGB: 0xB6FFCB),
        warning: Color(notchRGB: 0xFFB000),
        danger: Color(notchRGB: 0xFF4136),
        success: Color(notchRGB: 0x33FF66),
        grid: Color(notchRGB: 0x1FA34A).opacity(0.24),
        process: Color(notchRGB: 0x33FF66)
    )

    /// Amber split-flap board on near-black: the colour every departure board in
    /// the world is lit in, and a deliberate distance from the two green styles.
    static let departures = NotchPalette(
        canvas: Color(notchRGB: 0x0A0906),
        panel: Color(notchRGB: 0x17140D),
        ink: Color(notchRGB: 0xFFC24A),
        inkDim: Color(notchRGB: 0x8A6B27),
        accent: Color(notchRGB: 0xFFC24A),
        highlight: Color(notchRGB: 0xFFF1C9),
        warning: Color(notchRGB: 0xFF9A2E),
        danger: Color(notchRGB: 0xFF5340),
        success: Color(notchRGB: 0x6BE07A),
        grid: Color(notchRGB: 0x8A6B27).opacity(0.22),
        process: Color(notchRGB: 0xFFC24A)
    )

    static let vitals = NotchPalette(
        canvas: Color(notchRGB: 0x04070A),
        panel: Color(notchRGB: 0x0B1512),
        ink: Color(notchRGB: 0xD8F3E7),
        inkDim: Color(notchRGB: 0x6E8C82),
        accent: Color(notchRGB: 0x34E29B),
        highlight: Color(notchRGB: 0x0AFFC3),
        warning: Color(notchRGB: 0xFFC14D),
        danger: Color(notchRGB: 0xFF3B58),
        success: Color(notchRGB: 0x34E29B),
        grid: Color(notchRGB: 0x34E29B).opacity(0.16),
        process: Color(notchRGB: 0x34E29B)
    )

    // MARK: - Accent application

    /// Recolours the whole phosphor: lettering, accents and rules together.
    func phosphor(_ tone: NotchTone) -> NotchPalette {
        NotchPalette(
            canvas: canvas,
            panel: panel,
            ink: Color(notchRGB: tone.base),
            inkDim: Color(notchRGB: tone.dim),
            accent: Color(notchRGB: tone.base),
            highlight: Color(notchRGB: tone.bright),
            warning: warning,
            danger: danger,
            success: Color(notchRGB: tone.base),
            grid: Color(notchRGB: tone.dim).opacity(0.24),
            process: Color(notchRGB: tone.base)
        )
    }

    /// Recolours the trace and its grid, leaving the near-white lettering alone.
    func trace(_ tone: NotchTone) -> NotchPalette {
        NotchPalette(
            canvas: canvas,
            panel: panel,
            ink: ink,
            inkDim: inkDim,
            accent: Color(notchRGB: tone.base),
            highlight: Color(notchRGB: tone.bright),
            warning: warning,
            danger: danger,
            success: Color(notchRGB: tone.base),
            grid: Color(notchRGB: tone.base).opacity(0.16),
            process: Color(notchRGB: tone.base)
        )
    }

    /// Recolours the signature highlight only. Ink and outcomes stay neutral.
    func signature(_ tone: NotchTone) -> NotchPalette {
        NotchPalette(
            canvas: canvas,
            panel: panel,
            ink: ink,
            inkDim: inkDim,
            accent: Color(notchRGB: tone.base),
            highlight: Color(notchRGB: tone.bright),
            warning: warning,
            danger: danger,
            success: success,
            grid: grid,
            process: Color(notchRGB: tone.dim)
        )
    }
}

extension Color {
    /// A fixed sRGB colour from a `0xRRGGBB` literal.
    ///
    /// Named rather than a bare `init(hex:)` so it cannot collide with anything
    /// else in either target.
    ///
    /// Explicitly `nonisolated` because the project compiles with default main-actor
    /// isolation, which would otherwise pin this initialiser to the main actor and
    /// make every `static let` palette below — which is nonisolated — fail to build.
    nonisolated init(notchRGB value: UInt32) {
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0,
            opacity: 1.0
        )
    }
}
