import Foundation

/// The signature colour a style is drawn in.
///
/// A closed set rather than a colour well. Every one of these is picked to sit on
/// near-black paper at Lock Screen brightness; an arbitrary colour would let the
/// user make their own pill unreadable, which is not a freedom worth shipping.
nonisolated enum NotchAccent: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Whatever the style was designed around. Default for every style.
    case signature
    case amber
    case ice
    case rose
    case violet
    case lime

    var id: String { rawValue }

    var label: String {
        switch self {
        case .signature: "Signature"
        case .amber: "Amber"
        case .ice: "Ice"
        case .rose: "Rose"
        case .violet: "Violet"
        case .lime: "Lime"
        }
    }

    /// `nil` means "leave the style's own palette alone".
    var tone: NotchTone? {
        switch self {
        case .signature: nil
        case .amber: NotchTone(base: 0xFFB000, bright: 0xFFD98A, dim: 0xA8730A)
        case .ice: NotchTone(base: 0x5AC8FA, bright: 0xBFE9FF, dim: 0x2E7FA6)
        case .rose: NotchTone(base: 0xFF4E7E, bright: 0xFFA3BE, dim: 0xA82F52)
        case .violet: NotchTone(base: 0xA07CFF, bright: 0xD6C6FF, dim: 0x6A4FB0)
        case .lime: NotchTone(base: 0xB4F02A, bright: 0xDFFB9A, dim: 0x74991B)
        }
    }
}

/// One accent's three working values.
nonisolated struct NotchTone: Sendable {
    let base: UInt32
    let bright: UInt32
    let dim: UInt32
}

/// How long a settled pill stays on screen before it clears itself.
///
/// A batch run and a screen check get different numbers from the same choice on
/// purpose: a run finishes while the user is in the app looking at it, whereas a
/// screen check lands while they are on somebody else's page and may not look at
/// the phone for a minute.
nonisolated enum NotchLinger: String, Codable, CaseIterable, Sendable, Identifiable {
    case brief
    case standard
    case long
    case untilDismissed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .brief: "Clears quickly"
        case .standard: "Standard"
        case .long: "Stays a while"
        case .untilDismissed: "Until I swipe it away"
        }
    }

    var detail: String {
        switch self {
        case .brief: "A few seconds, then gone."
        case .standard: "Long enough to read a verdict you missed."
        case .long: "Several minutes, for when the phone is in a pocket."
        case .untilDismissed: "Stays until you swipe it off, or iOS clears it."
        }
    }

    /// Seconds a finished batch run lingers. `nil` means leave it to the system.
    var runSeconds: TimeInterval? {
        switch self {
        case .brief: 5
        case .standard: 10
        case .long: 300
        case .untilDismissed: nil
        }
    }

    /// Seconds a pass or fail verdict lingers.
    var verdictSeconds: TimeInterval? {
        switch self {
        case .brief: 30
        case .standard: 90
        case .long: 600
        case .untilDismissed: nil
        }
    }

    /// Seconds a non-verdict outcome lingers — no card here, stopped, parked.
    var plainSeconds: TimeInterval? {
        switch self {
        case .brief: 8
        case .standard: 20
        case .long: 120
        case .untilDismissed: nil
        }
    }
}

/// Everything the user can change about the notch.
///
/// Lives in the App Group rather than `UserDefaults.standard` because the widget
/// extension is a separate process that draws the pills and has to read the same
/// answers. Decoding is written by hand and tolerant of missing keys, so a payload
/// saved by an older build never fails outright and lands the user back on
/// defaults they did not choose.
nonisolated struct NotchPreferences: Codable, Hashable, Sendable {
    // Which pills may be raised at all.
    var runPillEnabled: Bool
    var screenCheckPillEnabled: Bool
    var standbyPillEnabled: Bool

    /// Whether copying a single card puts it on the notch.
    ///
    /// A switch about whether a pill exists at all. There used to be a second
    /// setting beside it asking how much of the card to hide; it is gone, along
    /// with every other way this app had of withholding a card from its owner.
    var copiedCardPillEnabled: Bool

    /// How a whole card is squeezed into the two slivers of the collapsed island.
    ///
    /// The one card setting left, and it is a question of physics rather than
    /// privacy: twenty-six characters do not fit in fourteen, so the user picks
    /// which trade they want. See `NotchCardFit`.
    var cardFit: NotchCardFit

    /// The effects layered on top of `cardFit`, and the type size.
    ///
    /// Held as one value rather than four loose flags because the planner takes it
    /// as one thing, and because "which combination am I on" is a question worth
    /// being able to ask in a single read.
    var cardStyling: NotchCardStyling

    /// Accent per style, keyed by `NotchStyle.rawValue`. Absent means signature.
    var accents: [String: NotchAccent]

    /// How long a settled pill stays up.
    var linger: NotchLinger

    // What each pill shows.
    /// The self-driving elapsed clock on the run and screen-check pills.
    var showsElapsed: Bool
    /// The passed / dead / requeued counts on the run pill.
    var showsTallies: Bool
    /// The newest card row on the standby pill.
    var showsNewestLine: Bool

    static let `default` = NotchPreferences(
        runPillEnabled: true,
        screenCheckPillEnabled: true,
        standbyPillEnabled: true,
        copiedCardPillEnabled: true,
        cardFit: .settle,
        cardStyling: .plain,
        accents: [:],
        linger: .standard,
        showsElapsed: true,
        showsTallies: true,
        showsNewestLine: true
    )

    /// The accent chosen for one style.
    func accent(for style: NotchStyle) -> NotchAccent {
        accents[style.rawValue] ?? .signature
    }

    func setting(_ accent: NotchAccent, for style: NotchStyle) -> NotchPreferences {
        var copy = self
        if accent == .signature {
            copy.accents.removeValue(forKey: style.rawValue)
        } else {
            copy.accents[style.rawValue] = accent
        }
        return copy
    }

    /// True when nothing this app draws may go on the Lock Screen.
    var allPillsOff: Bool {
        !runPillEnabled && !screenCheckPillEnabled && !standbyPillEnabled && !copiedCardPillEnabled
    }

    // MARK: - Tolerant coding

    private enum CodingKeys: String, CodingKey {
        case runPillEnabled, screenCheckPillEnabled, standbyPillEnabled
        case copiedCardPillEnabled
        case cardFit, cardStyling, accents, linger
        case showsElapsed, showsTallies, showsNewestLine
    }

    init(
        runPillEnabled: Bool,
        screenCheckPillEnabled: Bool,
        standbyPillEnabled: Bool,
        copiedCardPillEnabled: Bool,
        cardFit: NotchCardFit,
        cardStyling: NotchCardStyling,
        accents: [String: NotchAccent],
        linger: NotchLinger,
        showsElapsed: Bool,
        showsTallies: Bool,
        showsNewestLine: Bool
    ) {
        self.runPillEnabled = runPillEnabled
        self.screenCheckPillEnabled = screenCheckPillEnabled
        self.standbyPillEnabled = standbyPillEnabled
        self.copiedCardPillEnabled = copiedCardPillEnabled
        self.cardFit = cardFit
        self.cardStyling = cardStyling
        self.accents = accents
        self.linger = linger
        self.showsElapsed = showsElapsed
        self.showsTallies = showsTallies
        self.showsNewestLine = showsNewestLine
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = NotchPreferences.default
        runPillEnabled = try container.decodeIfPresent(Bool.self, forKey: .runPillEnabled) ?? fallback.runPillEnabled
        screenCheckPillEnabled = try container.decodeIfPresent(Bool.self, forKey: .screenCheckPillEnabled) ?? fallback.screenCheckPillEnabled
        standbyPillEnabled = try container.decodeIfPresent(Bool.self, forKey: .standbyPillEnabled) ?? fallback.standbyPillEnabled
        copiedCardPillEnabled = try container.decodeIfPresent(Bool.self, forKey: .copiedCardPillEnabled) ?? fallback.copiedCardPillEnabled
        cardFit = try container.decodeIfPresent(NotchCardFit.self, forKey: .cardFit) ?? fallback.cardFit
        cardStyling = try container.decodeIfPresent(NotchCardStyling.self, forKey: .cardStyling) ?? fallback.cardStyling
        accents = try container.decodeIfPresent([String: NotchAccent].self, forKey: .accents) ?? fallback.accents
        linger = try container.decodeIfPresent(NotchLinger.self, forKey: .linger) ?? fallback.linger
        showsElapsed = try container.decodeIfPresent(Bool.self, forKey: .showsElapsed) ?? fallback.showsElapsed
        showsTallies = try container.decodeIfPresent(Bool.self, forKey: .showsTallies) ?? fallback.showsTallies
        showsNewestLine = try container.decodeIfPresent(Bool.self, forKey: .showsNewestLine) ?? fallback.showsNewestLine
    }
}

/// Where the notch preferences live, and how the widget gets told about them.
///
/// Same App Group and same reasoning as `NotchStylePreference`: the extension that
/// draws the pills is a different process, so `UserDefaults.standard` would read
/// as empty from its side and every pill would silently fall back to defaults.
nonisolated enum NotchPreferencesStore {
    static let suiteName = AppGroup.identifier
    private static let key = "notch_prefs_v1"

    private static var defaults: UserDefaults? {
        AppGroup.defaults
    }

    /// The preferences to draw with right now.
    ///
    /// Falls back to defaults rather than throwing: a pill that cannot read the
    /// settings must still render.
    static var current: NotchPreferences {
        guard let data = defaults?.data(forKey: key),
              let decoded = try? JSONDecoder().decode(NotchPreferences.self, from: data) else {
            return .default
        }
        return decoded
    }

    static func set(_ preferences: NotchPreferences) {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults?.set(data, forKey: key)
    }
}

/// A number that changes whenever the look of a pill changes.
///
/// ActivityKit will not re-render an activity that is handed a content state equal
/// to the one it already has, and re-sending identical figures is exactly what the
/// previous style-refresh did — so a pill already on the Lock Screen kept its old
/// look, and a finished run's pill kept it for good. Every content state carries
/// this token; bumping it makes the next update genuinely different, which is the
/// only thing the system will act on.
///
/// It is never drawn. Nothing reads it but the equality check inside ActivityKit.
nonisolated enum NotchRedraw {
    private static let key = "notch_redraw_token_v1"

    private static var defaults: UserDefaults? {
        AppGroup.defaults
    }

    static var token: Int {
        defaults?.integer(forKey: key) ?? 0
    }

    /// Moves the token on and returns the new value.
    @discardableResult
    static func bump() -> Int {
        let next = token &+ 1
        defaults?.set(next, forKey: key)
        return next
    }
}
