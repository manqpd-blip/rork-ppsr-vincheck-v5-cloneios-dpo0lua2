import Foundation

/// How a whole card is made to fit the two slivers of the collapsed island.
///
/// The problem this exists to solve is physical, not stylistic. A collapsed
/// Dynamic Island gives an app two strips of roughly 50 points either side of the
/// camera — about seven characters each at a size anyone can read. A card is
/// sixteen digits, an expiry and a security code: twenty-six characters. There is
/// no setting, no font and no cleverness that makes twenty-six characters fit into
/// fourteen. Every option below is therefore a different *trade*, and each one is
/// named after what it gives up.
///
/// The expanded island is a different matter entirely — 371 points across the
/// bottom strip — which is why `expand` is the default and the only one that
/// shows the whole card at a comfortable size.
///
/// Compiled into the widget extension, so it depends on Foundation alone.
nonisolated enum NotchCardFit: String, Codable, CaseIterable, Sendable, Identifiable {
    /// The island pops itself open, then settles onto the whole card.
    case settle
    /// Two lines a side: eight digits over eight, expiry over code.
    case stacked
    /// Two lines a side, four digits each. The number as large as it goes.
    case grouped
    /// Three lines a side: the number in fours, plus expiry and code.
    case ladder
    /// The number small on top, expiry and security code large underneath.
    case twoUp
    /// Both slivers scrolling the whole card, half a lap apart.
    case twinScroll
    /// One group of four as large as the notch allows, with a dot marker.
    case focus
    /// Let the island open itself and show everything at full size.
    case expand
    /// One continuous line of the card read straight across the camera.
    case crawl
    /// The number, then the expiry and code, each at a size worth reading.
    case swap
    /// Four labelled lines a side: the whole card, and what each part is.
    case brick
    /// Six cards at once, three a side, two lines each, colour-coded.
    case microList
    /// One card's details left of the camera, its billing address right.
    case microDossier
    /// One card as a block of digits with its codes beside it, address opposite.
    case cardDetail
    /// Two cards at once, one either side, each a block of digits and its codes.
    case twoCards
    /// The number halved: first eight left of the camera, last eight right.
    case split
    /// Expiry and security code, the two pieces that genuinely fit.
    case codes
    /// The whole line scrolling through the right sliver.
    case ticker
    /// Four digits at a time, then expiry, then code, looping.
    case flip
    /// One group of four, large, with a marker saying which quarter it is.
    case quads
    /// Two digits a side at a time: the largest type the island can hold.
    case pairs
    /// Half the number a step, four digits a side, then the two short fields.
    case eights
    /// The number in fours, thrown from one side of the camera to the other.
    case pingPong
    /// Brand, last four and the countdown. What this pill shipped with.
    case lastFour

    var id: String { rawValue }

    var label: String {
        switch self {
        case .settle: "Open then settle"
        case .stacked: "Stacked"
        case .grouped: "Grouped"
        case .ladder: "Ladder"
        case .twoUp: "Two-up"
        case .twinScroll: "Twin scroll"
        case .focus: "Focus"
        case .expand: "Expand"
        case .crawl: "Crawl"
        case .swap: "Swap"
        case .brick: "Brick"
        case .microList: "Micro list"
        case .microDossier: "Micro dossier"
        case .cardDetail: "One card in detail"
        case .twoCards: "Two cards"
        case .split: "Split"
        case .codes: "Codes"
        case .ticker: "Ticker"
        case .flip: "Flip"
        case .quads: "Quads"
        case .pairs: "Pairs"
        case .eights: "Eights"
        case .pingPong: "Ping-pong"
        case .lastFour: "Last four"
        }
    }

    /// One sentence saying what this option trades away. Shown under each preview.
    var detail: String {
        switch self {
        case .settle:
            "Copying pops the island open at full size, then settles onto the whole card instead of the last four. The number reads straight across the camera the way it is printed, with expiry and code underneath."
        case .stacked:
            "Eight digits above eight digits on the left, expiry above the code on the right. Everything visible, nothing moving, read top to bottom."
        case .grouped:
            "Four digits a line, two lines a side — the whole number at half again the size of Stacked. Expiry and code need the island opened."
        case .ladder:
            "Three lines a side: the number in fours, then expiry and code. Everything on the card, in the shape it is printed in."
        case .twoUp:
            "The number small across the top of both sides, expiry and security code large underneath. The two you squint at most are the big ones."
        case .twinScroll:
            "Both sides scroll the whole card, half a lap apart, so it reads through twice as fast as one scroller. Whichever side you look at, the other is ahead."
        case .focus:
            "One group of four as large as the notch allows, with four dots showing which quarter you are on. The largest type here by some distance."
        case .expand:
            "Copying a card opens the island by itself and shows the whole thing at full size. Once it closes, the slivers fall back to the brand and the last four."
        case .crawl:
            "The card crawls through both slivers as one continuous line, so the fourteen characters either side of the camera read straight across it rather than as two separate scrollers. The most natural to read of the moving fits; you still wait for the part you need."
        case .swap:
            "Alternates between the number, halved across the camera, and the expiry and code at full size. Nothing is set small and nothing is cut — the cost is that half the card is off screen at any moment."
        case .brick:
            "Four lines a side, and the only fit that labels what you are looking at: the number in fours, then EXP and CVV above their values. Everything on the card, named, at the price of the smallest stacked type here."
        case .microList:
            "Six cards at once — three a side, two lines each: the whole number, then its expiry and code. Every card is tinted its own colour so one does not run into the next. About four and a half points: a read-it-up-close look, and the densest thing here by a distance."
        case .microDossier:
            "One card spread across both sides. Number, expiry, code, name and bank on the left; that card's billing address on the right — the half you otherwise have to open the app for. Four points or so, and the only fit that shows an address at all."
        case .cardDetail:
            "The number as a block — four rows of four — with the expiry and security code standing beside it in the skin's own colour, each as tall as two rows of digits. Right of the camera, four lines packed with as much of the billing address as will fit. The only fit that shows the number as it is printed and the address at the same time."
        case .twoCards:
            "Two cards at once, one either side of the camera, each drawn as the same block of digits with its codes beside it. The card you just copied takes the left and the newest working card the right; with nothing copied, the last two that passed. No address on either — that room goes to the second card."
        case .split:
            "The number only, halved around the camera at a comfortable size. Expiry and code need the island opened."
        case .codes:
            "Expiry left, security code right, both at full size. The number needs the island opened."
        case .ticker:
            "The whole line scrolls past at a readable size. You wait for the part you need."
        case .flip:
            "Four digits at a time, then expiry, then code. Readable, but you read it in pieces."
        case .quads:
            "One group of four, large, with a marker showing which quarter you are on. Easy to read; slow to finish."
        case .pairs:
            "Two digits a side at a time, stepping across the camera four digits at a go. Nothing here is larger \u{2014} two characters have a whole sliver each, which is roughly double the type of any fit that shows four. For reading a number out, or off a phone lying on the desk. The expiry and code arrive together at the end, and are smaller, because five characters in a sliver cannot be what two characters are."
        case .eights:
            "Half the number a step: four digits either side of the camera, so eight digits read straight across it the way they are printed. Then the second half, then the expiry and code. Three steps, no window sliding past, nothing cut in the middle of a group."
        case .pingPong:
            "The card thrown from one side of the camera to the other \u{2014} first group left, second group right, and on through the expiry and the code. The eye moves the way it reads instead of staring at one sliver, and the side that is not holding digits holds the marker saying how far through you are."
        case .lastFour:
            "Brand, last four and the countdown. Recognise the card at a glance, open the island to use it."
        }
    }

    var icon: String {
        switch self {
        case .settle: "arrow.down.right.and.arrow.up.left"
        case .stacked: "rectangle.grid.1x2"
        case .grouped: "square.grid.2x2.fill"
        case .ladder: "rectangle.grid.2x2"
        case .twoUp: "textformat.size"
        case .twinScroll: "arrow.left.arrow.right"
        case .focus: "viewfinder"
        case .expand: "arrow.up.left.and.arrow.down.right"
        case .crawl: "arrow.right.to.line"
        case .swap: "arrow.triangle.swap"
        case .brick: "tablecells.fill"
        case .microList: "list.number"
        case .microDossier: "person.text.rectangle"
        case .cardDetail: "rectangle.split.2x2.fill"
        case .twoCards: "rectangle.on.rectangle.angled"
        case .split: "rectangle.split.2x1"
        case .codes: "calendar.badge.clock"
        case .ticker: "text.line.first.and.arrowtriangle.forward"
        case .flip: "rectangle.on.rectangle"
        case .quads: "square.grid.2x2"
        case .pairs: "textformat.size.larger"
        case .eights: "rectangle.split.2x1.fill"
        case .pingPong: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .lastFour: "creditcard"
        }
    }

    /// True for the fits that need a moving frame to say everything they say.
    ///
    /// Worth being blunt about in the picker: iOS will not animate a Live Activity
    /// for an app that is not running. These move while the app is open and hold on
    /// one readable frame the rest of the time — which is still useful, just not the
    /// loop you saw in the preview.
    var isAnimated: Bool {
        switch self {
        case .ticker, .flip, .quads, .twinScroll, .focus, .crawl, .swap,
             .pairs, .eights, .pingPong: true
        case .settle, .stacked, .grouped, .ladder, .twoUp, .expand, .microList,
             .microDossier, .cardDetail, .twoCards, .brick, .split, .codes,
             .lastFour: false
        }
    }

    /// True when the whole card — number, expiry and code — is legible collapsed.
    var showsWholeCard: Bool {
        switch self {
        case .settle, .stacked, .ladder, .twoUp, .microList, .microDossier,
             .cardDetail, .twoCards, .ticker, .flip, .twinScroll, .crawl, .swap,
             .brick, .pairs, .eights, .pingPong: true
        case .grouped, .focus, .quads, .expand, .split, .codes, .lastFour: false
        }
    }

    /// True for the fits that use the sliver's full height rather than one line.
    ///
    /// The whole reason the new fits are larger than the old ones: a sliver is only
    /// 50 points wide but 37 tall, and one line of type throws away two thirds of it.
    var isStacked: Bool {
        switch self {
        case .settle, .stacked, .grouped, .ladder, .twoUp, .focus, .brick,
             .microList, .microDossier, .cardDetail, .twoCards, .pingPong: true
        case .twinScroll, .expand, .split, .codes, .ticker, .flip, .quads,
             .crawl, .swap, .pairs, .eights, .lastFour: false
        }
    }

    /// True for the two looks built out of more than the one card being copied.
    ///
    /// They read the little book of cards the app leaves in shared storage. A pill
    /// drawn with an empty book falls back to the copied card alone rather than
    /// showing blank rows, so this is about *what to fetch*, never about whether the
    /// look can be drawn at all.
    /// Four looks now, not two: One card in detail needs the billing address, and
    /// Two cards needs a second card. Written as a switch rather than a chain of
    /// `==` so adding a fifth is one edit rather than a condition somebody has to
    /// notice.
    var readsCardBook: Bool {
        switch self {
        case .microList, .microDossier, .cardDetail, .twoCards: true
        default: false
        }
    }

    /// True for the looks built from a block of digits with the codes beside it.
    var isBrickPair: Bool {
        self == .cardDetail || self == .twoCards
    }

    /// The smallest type this look may be set at.
    ///
    /// Five points is the floor everywhere else — the size at which monospaced
    /// digits stop being readable at arm's length. The looks that read the card book
    /// are the deliberate exception: they exist to put six cards, or a whole billing
    /// address, in a space that cannot hold either at five points, and they are
    /// labelled in the picker as things you hold the phone close to read. A floor
    /// that applied to them too would simply mean they got clipped instead.
    ///
    /// It only ever *permits* going smaller. The two brick-pair looks set their
    /// digits at seven points and their codes at nine of their own accord; this is
    /// the floor they reach only if the size slider is dragged all the way down.
    var smallestPoint: CGFloat {
        readsCardBook ? 4 : NotchCardStyling.smallestPoint
    }

    /// How often the moving fits advance, in seconds.
    var frameInterval: TimeInterval {
        switch self {
        case .ticker, .twinScroll, .crawl: 0.6
        case .flip: 1.4
        case .quads, .focus: 1.6
        // Four digits a step and six steps to a card: quick enough that a lap does
        // not outlast the reader's patience, slow enough to take two digits in.
        case .pairs, .pingPong: 1.5
        // Eight digits a step is a whole line to take in, so it holds longer.
        case .eights: 2.0
        // Slower than the rest on purpose: this one swaps between two complete
        // readings rather than nudging a window along, and a reading you have to
        // catch inside a second is a reading you end up waiting a whole cycle for.
        case .swap: 2.0
        case .settle, .stacked, .grouped, .ladder, .twoUp, .expand, .microList,
             .microDossier, .cardDetail, .twoCards, .brick, .split, .codes,
             .lastFour: 0
        }
    }

    // MARK: - Tolerant coding

    /// Decodes the stored name, carrying the retired `micro` forward.
    ///
    /// Micro was one look and is now two. Without this, a device that had chosen it
    /// would hit an unknown case, fail to decode `NotchPreferences` as a whole, and
    /// land back on defaults it never picked — losing the accent, the linger and
    /// every pill switch along with the fit. It resolves to Micro list, which is the
    /// closer of the two to what Micro actually was.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if let known = NotchCardFit(rawValue: raw) {
            self = known
            return
        }
        switch raw {
        case "micro": self = .microList
        default: self = NotchPreferences.default.cardFit
        }
    }
}

// MARK: - Effects

/// The effects layered on top of whichever fit was chosen, plus the type size.
///
/// Separate from `NotchCardFit` on purpose. A fit is a *layout* — a decision about
/// which of twenty-six characters go where. These are decisions about that layout,
/// and they combine: labels on a stacked fit, motion on a still one, a marker on
/// anything that cycles, and a size the user sets by hand rather than one the app
/// derives. Eighteen fits times sixteen combinations is not a list anyone could
/// pick from, which is why this is a set of switches rather than more cases.
nonisolated struct NotchCardStyling: Sendable, Hashable, Codable {
    /// Names each part, so the security code is identifiable without prior knowledge.
    var labels: Bool
    /// Makes a still fit cycle through the parts of the card it does not show.
    var motion: Bool
    /// Shows how far through a cycle the pill has reached.
    var markers: Bool
    /// Pops the island open at full size before it settles onto the fit.
    var autoOpen: Bool
    /// Multiplier on every size the fit works out for itself.
    ///
    /// The two slivers of the collapsed island only. That was always true and was
    /// never said: the opened island and the Lock Screen card set their own fixed
    /// sizes and this never reached them, so a user dragging it and then holding the
    /// island saw nothing change. `panelScale` is the other half.
    var scale: Double
    /// Multiplier on the big surfaces: the opened island, the Lock Screen card and
    /// the circle beside the island.
    ///
    /// Kept apart from `scale` rather than folded into it because the constraints
    /// have nothing in common. A sliver is 46 points across and every half point
    /// matters; the opened island is 371 and the question there is comfort, not fit.
    /// One control over both would mean sizing the roomy surface to please the tight
    /// one.
    var panelScale: Double

    static let plain = NotchCardStyling(
        labels: false,
        motion: false,
        markers: false,
        autoOpen: false,
        scale: 1,
        panelScale: 1
    )

    /// How far the sliver size control travels.
    ///
    /// **One is edge-touching, and one is the floor.** Every size drawn on the
    /// island is maximised first — see `NotchCardFitPlanner.maximised` — so a scale
    /// of 1 already has the longest line against the edge of its strip. There is
    /// deliberately nothing below it: a control that can set type smaller than the
    /// space allows is a control for making a card harder to read.
    ///
    /// The top is overscan, and it is meant literally. At 1.6 the text is drawn
    /// half again past the edge and the ends genuinely go off it. That is the
    /// user's call to make, and `overflows` is how the app says so.
    static let scaleRange: ClosedRange<Double> = 1.0...1.6

    /// How far the big-surface control travels.
    ///
    /// The same rule and the same reason as `scaleRange`: the opened island, the
    /// Lock Screen card and the circle are each sized against their own measured
    /// width before this multiplies them, so 1 is edge-touching there too.
    static let panelScaleRange: ClosedRange<Double> = 1.0...1.6

    /// Absolute floor and ceiling in points, whatever the scale asks for.
    ///
    /// `NotchCardFit.smallestPoint` overrides the floor for the two micro looks,
    /// which exist precisely to go below it. Neither floor is reachable by the size
    /// control any more, which starts at edge-touching; they are a backstop for the
    /// looks that set their own proportions.
    ///
    /// The ceiling is the width of a sliver. It used to be 20, which is *under* the
    /// maximised size of a two-character line — so the fit whose entire purpose is
    /// drawing two characters as large as they go would have been clamped to two
    /// thirds of what the arithmetic asked for, and the rule would have been broken
    /// by the constant meant to protect it.
    static let smallestPoint: CGFloat = 5
    static let largestPoint: CGFloat = 46

    /// Floor and ceiling for the big surfaces, which start far larger.
    static let smallestPanelPoint: CGFloat = 7
    static let largestPanelPoint: CGFloat = 64

    var clampedScale: Double {
        min(max(scale, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
    }

    var clampedPanelScale: Double {
        min(max(panelScale, Self.panelScaleRange.lowerBound), Self.panelScaleRange.upperBound)
    }

    /// A fixed size on a big surface, moved by the second slider.
    ///
    /// Rounded to the half point like everything else here, so the preview in the
    /// app and the pill on the phone are working from the same number rather than
    /// two roundings of it.
    ///
    /// Kept for the things on a big surface that are genuinely fixed — a caption, a
    /// countdown chip. Anything that is *the content* should be going through
    /// `panelPoint(forCharacters:width:)` instead, which measures rather than
    /// assumes.
    func panelPoint(_ size: CGFloat) -> CGFloat {
        let raised = size * CGFloat(clampedPanelScale)
        let clamped = min(max(raised, Self.smallestPanelPoint), Self.largestPanelPoint)
        return (clamped * 2).rounded(.down) / 2
    }

    /// A size on a big surface, maximised against the room it actually has.
    ///
    /// The same rule as the slivers, applied to the three surfaces that used to set
    /// their sizes by hand: `count` characters are laid across `width` points, the
    /// answer is the size at which the last one lands on the edge, and the slider
    /// then overscans from there.
    ///
    /// Nineteen points was the old constant for a card number. Nineteen grouped
    /// digits across the Lock Screen's usable width comes out near thirty — so the
    /// surface built for reading a card off without unlocking the phone was drawing
    /// it at about two thirds of the size it had room for.
    /// - Parameter face: The lettering the characters are measured in. `nil` means
    ///   the face of whatever style shared storage currently names.
    func panelPoint(forCharacters count: Int, width: CGFloat, face: NotchTypeface.Face? = nil) -> CGFloat {
        let fitted = NotchCardFitPlanner.panelSize(forCharacters: count, width: width, face: face)
        let raised = fitted * CGFloat(clampedPanelScale)
        let clamped = min(max(raised, Self.smallestPanelPoint), Self.largestPanelPoint)
        return (clamped * 2).rounded(.down) / 2
    }

    /// True when nothing has been layered on and both sizes are the fit's own.
    var isPlain: Bool {
        !labels && !motion && !markers && !autoOpen
            && abs(scale - 1) < 0.001
            && abs(panelScale - 1) < 0.001
    }

    /// True when either size control has been pushed past edge-touching.
    var isResized: Bool {
        abs(clampedScale - 1) > 0.001 || abs(clampedPanelScale - 1) > 0.001
    }

    /// How far past the edge the slivers have been pushed, as a percentage.
    ///
    /// Zero at edge-touching. What the picker puts in front of the user instead of
    /// a bare multiplier, because "60% past the edge" says what is going to happen
    /// and "1.6×" does not.
    var overscanPercent: Int {
        Int(((clampedScale - 1) * 100).rounded())
    }

    /// The same, for the opened island, the Lock Screen card and the circle.
    var panelOverscanPercent: Int {
        Int(((clampedPanelScale - 1) * 100).rounded())
    }

    /// How many effects are switched on, for the summary line in the picker.
    var activeCount: Int {
        [labels, motion, markers, autoOpen].filter { $0 }.count
    }

    /// This styling with anything the fit cannot do removed.
    ///
    /// Asked for before drawing rather than enforced in the picker, so a
    /// combination saved against one fit cannot quietly misdraw another. Labels on
    /// a one-line fit and motion on a fit that already shows the whole card are
    /// both requests with nothing to grant.
    func applied(to fit: NotchCardFit) -> NotchCardStyling {
        var copy = self
        copy.labels = (labels && fit.supportsLabels) || fit.forcesLabels
        copy.motion = motion && fit.supportsMotion
        copy.markers = markers
            && fit.supportsMarkers
            && !fit.marksItsOwnCycle
            && (copy.motion || fit.isAnimated)
        copy.autoOpen = autoOpen || fit.opensItself
        return copy
    }

    // MARK: - Tolerant coding

    private enum CodingKeys: String, CodingKey {
        case labels, motion, markers, autoOpen, scale, panelScale
    }

    init(labels: Bool, motion: Bool, markers: Bool, autoOpen: Bool, scale: Double, panelScale: Double) {
        self.labels = labels
        self.motion = motion
        self.markers = markers
        self.autoOpen = autoOpen
        self.scale = scale
        self.panelScale = panelScale
    }

    /// Decodes what is there and defaults what is not.
    ///
    /// `panelScale` is new, so every combination already saved on a device lacks it.
    /// The synthesised decoder would have thrown on the missing key, failed the whole
    /// of `NotchPreferences` with it, and quietly reset every notch setting the user
    /// had — for the sake of one number whose right default is 1.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        labels = try container.decodeIfPresent(Bool.self, forKey: .labels) ?? false
        motion = try container.decodeIfPresent(Bool.self, forKey: .motion) ?? false
        markers = try container.decodeIfPresent(Bool.self, forKey: .markers) ?? false
        autoOpen = try container.decodeIfPresent(Bool.self, forKey: .autoOpen) ?? false
        scale = try container.decodeIfPresent(Double.self, forKey: .scale) ?? 1
        panelScale = try container.decodeIfPresent(Double.self, forKey: .panelScale) ?? 1
    }
}

extension NotchCardFit {
    /// True when this fit puts a nameable field on a line of its own.
    ///
    /// Narrower than "is stacked", and the difference matters: Grouped stacks four
    /// rows of digits and has nothing to name, and Two-up stacks two rows but spends
    /// its height on making the expiry and code large — a name line would take those
    /// points straight back. Offering the switch on either would be a switch that
    /// appears to work and changes nothing.
    var supportsLabels: Bool {
        switch self {
        case .settle, .stacked, .ladder, .brick: true
        case .grouped, .twoUp, .focus, .twinScroll, .expand, .crawl, .swap,
             .microList, .microDossier, .cardDetail, .twoCards, .split, .codes,
             .ticker, .flip, .quads, .pairs, .eights, .pingPong, .lastFour: false
        }
    }

    /// Why Labels is unavailable, for the row in the picker.
    var labelsUnavailableReason: String {
        if forcesLabels { return "\(label) is labelled by definition" }
        switch self {
        case .grouped: return "Grouped shows digits only — there is nothing to name"
        case .twoUp: return "Two-up spends its height on size rather than names"
        case .focus: return "Focus shows one group at a time, already marked"
        case .microList: return "Micro list has no line to spare — the colours name the cards instead"
        case .microDossier: return "Micro dossier already labels its own two short fields"
        case .cardDetail: return "One card in detail names its codes by colour and position instead"
        case .twoCards: return "Two cards spends every line on the two cards themselves"
        default: return "\(label) sets one line a side — no room for a name"
        }
    }

    /// True when there is something left for motion to reveal.
    ///
    /// A fit that already shows the whole card has nothing to cycle to, and a fit
    /// that is already moving cannot be made to move differently.
    var supportsMotion: Bool { !isAnimated && !showsWholeCard }

    /// True when a marker would tell the user something they cannot already see.
    var supportsMarkers: Bool { supportsMotion || self == .flip || self == .swap }

    /// True for the two fits that draw their own progress marker already.
    var marksItsOwnCycle: Bool { self == .focus || self == .quads }

    /// True for the fit that is a labelled Ladder by definition.
    var forcesLabels: Bool { self == .brick }

    /// True for the fits whose behaviour starts with the island opening itself.
    var opensItself: Bool { self == .settle || self == .expand }
}

/// What one sliver of the collapsed island draws.
///
/// A value rather than a view so the three style files can each render it in their
/// own type and the *decision* about what goes where is made once. Three styles
/// times two slivers times fifteen fits is ninety places to get it wrong
/// otherwise.
nonisolated enum NotchSliverPiece: Sendable, Hashable {
    /// The brand mark glyph.
    case glyph
    /// Literal text, already cut to fit.
    case text(String)
    /// Several lines stacked up the full height of the sliver.
    ///
    /// Each line carries its own size because the stacked fits are not all set at
    /// one size — Two-up deliberately sets the number small so the expiry and the
    /// code can be large. A single `fontSize` on the plan could not express that.
    case stack([NotchSliverLine])
    /// A block of digits with a second, taller column of fields beside it.
    ///
    /// The one arrangement `stack` cannot express: everything else here divides a
    /// sliver by *rows*, and this divides it by columns first. Four rows of four
    /// digits down the left of the strip, and beside them two fields each standing
    /// as tall as two of those rows — which is the shape a card is actually printed
    /// in, and the reason a block of digits reads faster than a line of sixteen.
    ///
    /// The two columns are sized against each other rather than independently:
    /// 46 points has to hold both, so making one larger genuinely makes the other
    /// smaller. `brickSizes` is that arithmetic.
    case brickPair(digits: [NotchSliverLine], codes: [NotchSliverLine])
    /// The self-driving five-minute countdown.
    case countdown
    /// Nothing at all.
    case none
}

/// One line inside a stacked sliver.
///
/// Deliberately not `Identifiable`: a card number repeats its groups often enough
/// (`4242 4242 4242 4242`) that any id derived from the text would collide inside
/// a `ForEach` and drop lines. Views iterate these by position.
nonisolated struct NotchSliverLine: Sendable, Hashable {
    let text: String
    let size: CGFloat
    let tracking: CGFloat
    /// True for the line that is the point of the fit; styles may tint it.
    let isKey: Bool
    /// Which card this line belongs to, when a sliver is holding several.
    ///
    /// Only the micro list sets it. At four and a half points there is no room for
    /// a rule, a gap or a label between one card and the next, so colour is the only
    /// separator left — six lines of digits in one ink is a wall. The index is
    /// deliberately not a colour: each style owns its own palette and picks from it,
    /// so the tinting cannot fight the skin the user chose.
    let tintIndex: Int?

    init(
        _ text: String,
        size: CGFloat,
        tracking: CGFloat = -0.2,
        isKey: Bool = false,
        tintIndex: Int? = nil
    ) {
        self.text = text
        self.size = size
        self.tracking = tracking
        self.isKey = isKey
        self.tintIndex = tintIndex
    }

    /// This line at a multiple of its size, keeping everything else about it.
    ///
    /// Rounded down to the half point, which is the rounding used at every other
    /// stage here, so a maximised line lands just under its edge rather than a
    /// hair over it.
    func resized(by factor: CGFloat) -> NotchSliverLine {
        NotchSliverLine(
            text,
            size: max((size * factor * 2).rounded(.down) / 2, 1),
            tracking: tracking,
            isKey: isKey,
            tintIndex: tintIndex
        )
    }
}

/// What the circular presentation shows at one moment.
///
/// Its own type because the circle is not a sliver and pretending otherwise is
/// how it ended up showing a clipboard glyph. A sliver is 50 wide by 37 tall and
/// takes a line of text; this is a 36.67-point circle whose usable area is the
/// square inscribed in it, and content that assumes a rectangle gets its corners
/// cut off by the system without a word.
nonisolated struct NotchLensStep: Sendable, Hashable {
    /// The characters this step shows.
    let text: String
    /// Point size, sized to the inscribed square rather than the diameter.
    let size: CGFloat
    /// How far through the card this step is, 0...1, for the ring around the edge.
    let progress: Double
    /// Which step this is, and how many there are, for the spoken label.
    let index: Int
    let total: Int
}

/// Both slivers, and the type size they are set at.
nonisolated struct NotchSliverPlan: Sendable, Hashable {
    let leading: NotchSliverPiece
    let trailing: NotchSliverPiece
    /// Point size for the text pieces. Sized so the string fits 46pt of sliver.
    let fontSize: CGFloat
    /// Letter spacing, tightened on the small sizes to buy a character or two.
    let tracking: CGFloat

    init(leading: NotchSliverPiece, trailing: NotchSliverPiece, fontSize: CGFloat, tracking: CGFloat = 0) {
        self.leading = leading
        self.trailing = trailing
        self.fontSize = fontSize
        self.tracking = tracking
    }
}

/// Works out what each sliver shows for a given fit, card and frame.
///
/// The sizes are not taste. A monospaced digit advances at roughly 0.6 of its
/// point size, and `NotchMetrics.compactSliverWidth` is 50 points with about 46
/// usable — so a string of *n* characters needs a size at or under `46 / (n *
/// 0.6)`. Every figure below is that arithmetic, rounded down. Anything larger
/// gets clipped by the system without a word.
nonisolated enum NotchCardFitPlanner {
    /// Usable points in one sliver once the system's hairline is allowed for.
    static let usableSliver: CGFloat = 46
    /// Usable points of *height* in one sliver.
    ///
    /// `NotchMetrics.compactHeight` is 37 and the system eats a little top and
    /// bottom. This is the number the old fits ignored entirely: they set one line
    /// in a 37-point-tall box and threw two thirds of the island away.
    static let usableSliverHeight: CGFloat = 33
    /// The face a plan is being measured against, for the duration of one call.
    ///
    /// Every public entry point below takes a `face` and binds it here before it
    /// does any arithmetic, so the dozens of private helpers that ask for
    /// `digitAdvance` and `lineAdvance` all measure against the face the *caller*
    /// named — the one in the pill's own payload — rather than against a read of
    /// shared storage made from whichever process happens to be drawing. A
    /// task-local rather than a parameter on every helper, because the helpers
    /// are the size rule and the size rule should not have to change shape to be
    /// told which face it is measuring.
    @TaskLocal static var boundFace: NotchTypeface.Face?

    /// The face the pills are currently being drawn in.
    ///
    /// Every size below is arithmetic against a letter width, so the letter width
    /// has to be the one that will actually be drawn. This was a fixed 0.6 for a
    /// long time — the system face's figure advance — while two of the styles were
    /// set in bundled faces measuring 0.4 and 0.6, and a third now measures 0.543.
    /// Terminal was therefore being sized as though its figures were half again as
    /// wide as they are, and drawing a third smaller than it could.
    ///
    /// The bound face wins when a caller named one; shared storage is the fallback
    /// for the app's own screens and for tests, which run where storage is readable.
    static var face: NotchTypeface.Face { boundFace ?? NotchStylePreference.current.face }

    /// Runs `body` with every size measured against `face`.
    ///
    /// `nil` binds whatever `face` currently resolves to, so nested calls and calls
    /// that did not name a face agree with the outermost one that did.
    static func measuring<R>(_ face: NotchTypeface.Face?, _ body: () -> R) -> R {
        $boundFace.withValue(face ?? self.face, operation: body)
    }

    /// Width of one figure as a fraction of its point size, for the current face.
    ///
    /// Every bundled face draws figures at a single advance — the board face was
    /// made tabular in the font file for exactly this reason — so a line of *n*
    /// figures is *n* times this, exactly, rather than approximately.
    static var digitAdvance: CGFloat { face.digitAdvance }

    /// How tall a line of type is as a fraction of its point size, for the
    /// current face. Its real ascent-to-descent, not a shared guess.
    static var lineAdvance: CGFloat { face.lineHeight }

    /// Usable points across the minimal dot.
    ///
    /// `NotchMetrics.minimalDiameter` is 36.67, but that is a diameter, and text
    /// is a rectangle: what actually fits is the square inscribed in the circle,
    /// which is the diameter over the square root of two — about 25.9 — less a
    /// couple of points for the ring drawn around the edge. Sizing to 36 instead
    /// of 24 is why circular content gets its ends clipped.
    static let usableLens: CGFloat = 24

    /// The pieces the circle steps through: the number in fours, expiry, code.
    ///
    /// The same order as `segments`, and deliberately so — a user who has watched
    /// the Flip fit already knows what comes next.
    static func lensPieces(number: String, expiry: String, code: String) -> [String] {
        segments(number: number, expiry: expiry, code: code)
    }

    /// What the circular presentation draws at this frame.
    ///
    /// Four characters at a time rather than two: four fit the inscribed square at
    /// ten points, which is larger than anything in the compact slivers, and four
    /// is how the number is printed. So the circle is not a consolation prize —
    /// for reading a card back it is the most legible surface the island has.
    /// - Parameter panelScale: The big-surface size control. The circle is one of
    ///   the three surfaces that used to be fixed regardless of what the user asked
    ///   for, so it rides the second slider rather than the sliver one.
    /// - Parameter face: The lettering the step is measured in. `nil` means the
    ///   face of whatever style shared storage currently names.
    static func lensStep(
        number: String,
        expiry: String,
        code: String,
        frame: Int,
        panelScale: Double = 1,
        face: NotchTypeface.Face? = nil
    ) -> NotchLensStep {
        measuring(face) {
            let pieces = lensPieces(number: number, expiry: expiry, code: code)
            guard !pieces.isEmpty else {
                return NotchLensStep(text: "", size: 11, progress: 0, index: 0, total: 0)
            }
            let index = ((frame % pieces.count) + pieces.count) % pieces.count
            let piece = pieces[index]
            // Maximised first, then overscanned if that is what was asked for. The
            // circle used to be capped at eleven points and hard-bounded at thirteen,
            // which was well under what the inscribed square holds — four characters
            // fit at ten, but two fit at twenty. Those caps were the reason the most
            // legible surface on the island was drawing the smallest type on it.
            let fitted = lensSize(forCharacters: piece.count)
            let asked = fitted * CGFloat(min(max(panelScale, 1), NotchCardStyling.panelScaleRange.upperBound))
            return NotchLensStep(
                text: piece,
                size: half(max(asked, NotchCardStyling.smallestPanelPoint)),
                progress: Double(index + 1) / Double(pieces.count),
                index: index,
                total: pieces.count
            )
        }
    }

    /// The size at which `count` characters touch the edges of the inscribed square.
    ///
    /// Both edges, not just the width: a single character is stopped by the height
    /// of the square long before its own width would stop it, and a lens step set
    /// to its width alone would be drawn with its top and bottom cut off by a
    /// system that never says so.
    static func lensSize(forCharacters count: Int) -> CGFloat {
        let byHeight = usableLens / lineAdvance
        guard count > 0 else { return half(byHeight) }
        let byWidth = usableLens / (CGFloat(count) * digitAdvance)
        return half(min(byWidth, byHeight))
    }

    /// The size at which `count` characters touch both edges of a big surface.
    ///
    /// The opened island, the Lock Screen card. No ceiling of its own: the surface's
    /// own width is the ceiling, which is the whole point of measuring rather than
    /// picking a number. `NotchCardStyling.largestPanelPoint` is the backstop, and
    /// it sits well above anything a card number can reach here.
    /// - Parameter face: The lettering the characters are measured in. `nil` means
    ///   the face of whatever style shared storage currently names.
    static func panelSize(forCharacters count: Int, width: CGFloat, face: NotchTypeface.Face? = nil) -> CGFloat {
        measuring(face) {
            guard count > 0, width > 0 else { return NotchCardStyling.smallestPanelPoint }
            return half(width / (CGFloat(count) * digitAdvance))
        }
    }

    /// The largest size at which `count` characters still fit one sliver.
    static func size(forCharacters count: Int, ceiling: CGFloat = 15, face: NotchTypeface.Face? = nil) -> CGFloat {
        measuring(face) {
            guard count > 0 else { return ceiling }
            let fitted = usableSliver / (CGFloat(count) * digitAdvance)
            return min(ceiling, (fitted * 2).rounded(.down) / 2)
        }
    }

    /// The largest size at which `lines` rows of `count` characters fit a sliver.
    ///
    /// Both constraints at once: the widest line has to clear 46 points across and
    /// the whole stack has to clear 33 points down. Whichever bites first wins.
    static func size(forCharacters count: Int, lines: Int, ceiling: CGFloat = 15, face: NotchTypeface.Face? = nil) -> CGFloat {
        measuring(face) {
            guard count > 0, lines > 0 else { return ceiling }
            let byWidth = usableSliver / (CGFloat(count) * digitAdvance)
            let byHeight = usableSliverHeight / (CGFloat(lines) * lineAdvance)
            return min(ceiling, (min(byWidth, byHeight) * 2).rounded(.down) / 2)
        }
    }

    /// The number split into the four-digit groups it is printed in.
    ///
    /// Strict fours for every brand, Amex included — the same rule as everywhere
    /// else in the app, and `CardDigits.grouped` is where it is written down. It used
    /// to be a local exception here, on the grounds that a six-character line costs
    /// the stacked fits a size; the app then settled on fours everywhere, and this
    /// comment claiming otherwise outlived the decision by several changes.
    static func groupsOfFour(_ number: String) -> [String] {
        quarters(number: number)
    }

    /// The number in its printed groups, halved across the camera.
    ///
    /// Split on a gap, never through the middle of a group. This is the fix at the
    /// centre of everything else here: it used to halve by character count on the
    /// *bare* digits, so the fours rule never reached the collapsed island at all and
    /// an Amex was cut eight-and-seven, straight through its third group. An odd
    /// number of groups puts the extra one on the left, so the trailing sliver — the
    /// side the eye finishes on — is never the crowded one.
    static func halves(_ number: String) -> (String, String) {
        let groups = quarters(number: number)
        guard groups.count > 1 else {
            return (groups.first ?? CardDigits.plain(number), "")
        }
        let split = groups.count / 2 + groups.count % 2
        return (
            groups.prefix(split).joined(separator: " "),
            groups.dropFirst(split).joined(separator: " ")
        )
    }

    /// A row of dots with the `index`th filled, for the fits that step through.
    static func dots(count: Int, index: Int) -> String {
        guard count > 0 else { return "" }
        let position = ((index % count) + count) % count
        return (0..<count).map { $0 == position ? "\u{25CF}" : "\u{25CB}" }.joined()
    }

    /// The card as one continuous string, which the moving fits read from.
    ///
    /// Grouped, like everything else drawn on the island. It costs the scrolling fits
    /// nothing: three more characters in the loop makes a lap a fraction longer and
    /// leaves the type size exactly where it was, because a window on to a line is
    /// sized by the window rather than by the line.
    static func fullLine(number: String, expiry: String, code: String) -> String {
        "\(CardDigits.grouped(number)) \(expiry) \(code)"
    }

    /// The pieces `flip` steps through: the number in fours, then expiry, then code.
    ///
    /// Built on `quarters`, which strips anything that is not a digit first. It used
    /// to walk the string four characters at a time by itself, which quietly assumed
    /// the number arrived bare: hand it an already-grouped `4111 1111 1111 1111` and
    /// it cut on the spaces, producing `4111`, ` 111`, `1 11` — groups that straddle
    /// the gaps and are not the card. Every other slicing helper here strips first;
    /// this one is now the same, so the answer no longer depends on which form the
    /// caller happened to have.
    static func segments(number: String, expiry: String, code: String) -> [String] {
        var pieces = quarters(number: number)
        if !expiry.isEmpty { pieces.append(expiry) }
        if !code.isEmpty { pieces.append(code) }
        return pieces
    }

    /// The number in groups of four, which `quads` steps through.
    ///
    /// Strips anything that is not a digit first, so it is safe to hand an
    /// already-grouped number and the answer never depends on which form arrived.
    static func quarters(number: String) -> [String] {
        let digits = CardDigits.plain(number)
        var pieces: [String] = []
        var index = digits.startIndex
        while index < digits.endIndex {
            let end = digits.index(index, offsetBy: CardDigits.groupSize, limitedBy: digits.endIndex) ?? digits.endIndex
            pieces.append(String(digits[index..<end]))
            index = end
        }
        return pieces
    }

    /// A line broken at word boundaries to fit a sliver, at most `maxLines` of them.
    ///
    /// The micro dossier is the only thing that needs it, and it needs it because an
    /// address is prose: `1247 Beaumont Crescent` is twenty-two characters, and sized
    /// to fit one sliver that is three and a half points — past the point of being
    /// type at all. Broken over two lines it is four and a half. A word longer than
    /// the width is cut rather than allowed to set the whole stack smaller.
    static func wrapped(_ text: String, width: Int, maxLines: Int) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, width > 0, maxLines > 0 else { return [] }

        var lines: [String] = []
        var current = ""
        for word in trimmed.split(separator: " ", omittingEmptySubsequences: true) {
            let piece = String(word)
            let candidate = current.isEmpty ? piece : current + " " + piece
            if candidate.count <= width {
                current = candidate
                continue
            }
            if !current.isEmpty {
                lines.append(current)
                current = ""
                if lines.count == maxLines { return lines }
            }
            // A single word too long for the sliver: cut it rather than let one
            // outlier decide the size of every line around it.
            var rest = piece
            while rest.count > width {
                lines.append(String(rest.prefix(width)))
                rest = String(rest.dropFirst(width))
                if lines.count == maxLines { return lines }
            }
            current = rest
        }
        if !current.isEmpty, lines.count < maxLines {
            lines.append(current)
        }
        return lines
    }

    /// A window of `width` characters starting at `offset`, wrapping round.
    ///
    /// Wrapping rather than stopping at the end, with a gap sewn on, so the line
    /// reads as a loop instead of snapping back to the start.
    static func window(_ text: String, offset: Int, width: Int) -> String {
        let looped = Array(text + "   ")
        guard !looped.isEmpty, width > 0 else { return "" }
        let start = ((offset % looped.count) + looped.count) % looped.count
        var out = ""
        for step in 0..<width {
            out.append(looped[(start + step) % looped.count])
        }
        return out
    }

    // MARK: - Combining

    /// One page of a cycling combination.
    ///
    /// Motion does not invent a new layout: it reuses the ones that already exist,
    /// so a still fit that shows part of the card cycles through the rest of it in
    /// shapes the user has already seen in the picker.
    nonisolated enum MotionPage: Sendable, Hashable {
        /// The chosen fit, drawn as it draws itself.
        case own
        /// Expiry and security code at full size.
        case codes
        /// The number halved around the camera.
        case numberSplit
    }

    /// The pages a fit cycles through when motion is switched on.
    ///
    /// One page means motion has nothing to add, which is exactly the case for
    /// every fit that already shows the whole card.
    static func motionPages(fit: NotchCardFit, styling: NotchCardStyling) -> [MotionPage] {
        guard styling.motion, fit.supportsMotion else { return [.own] }
        switch fit {
        // The whole number is already there; what is missing is the two short fields.
        case .grouped, .split:
            return [.own, .codes]
        // The two short fields are already there; what is missing is the number.
        case .codes:
            return [.own, .numberSplit]
        // Only the last four, so both of the others are worth cycling to.
        case .expand, .lastFour, .focus, .quads:
            return [.own, .numberSplit, .codes]
        default:
            return [.own]
        }
    }

    /// How often a combination advances, in seconds. Zero for a still one.
    ///
    /// Asked of the planner rather than of the fit, because a still fit with motion
    /// switched on does move and something has to drive it.
    static func frameInterval(fit: NotchCardFit, styling: NotchCardStyling) -> TimeInterval {
        if fit.frameInterval > 0 { return fit.frameInterval }
        let applied = styling.applied(to: fit)
        // Slower than any of the built-in moving fits: these pages are complete
        // readings rather than a window nudged along, and a reading you have to
        // catch inside a second is one you wait a whole cycle for.
        return motionPages(fit: fit, styling: applied).count > 1 ? 2.2 : 0
    }

    /// Everything the collapsed island draws, for one fit and combination at one frame.
    ///
    /// - Parameter book: The other cards, for the two micro looks that show more than
    ///   the one being copied. Empty for every other look, and safe to leave empty
    ///   for those two as well — they fall back to the copied card on its own.
    /// - Parameter face: The lettering every size is measured against. Passed by
    ///   anything drawing a real pill, from the look in the pill's own payload.
    ///   `nil` means the face of whatever style shared storage currently names,
    ///   which is right for the app's own screens and for tests.
    static func plan(
        fit: NotchCardFit,
        number: String,
        expiry: String,
        code: String,
        frame: Int,
        styling: NotchCardStyling = .plain,
        book: [NotchCardNote] = [],
        face: NotchTypeface.Face? = nil
    ) -> NotchSliverPlan {
        measuring(face) {
            boundPlan(fit: fit, number: number, expiry: expiry, code: code, frame: frame, styling: styling, book: book)
        }
    }

    /// `plan`, with the face already bound.
    private static func boundPlan(
        fit: NotchCardFit,
        number: String,
        expiry: String,
        code: String,
        frame: Int,
        styling: NotchCardStyling,
        book: [NotchCardNote]
    ) -> NotchSliverPlan {
        guard !number.isEmpty else {
            return NotchSliverPlan(leading: .glyph, trailing: .countdown, fontSize: 13)
        }

        let applied = styling.applied(to: fit)
        let pages = motionPages(fit: fit, styling: applied)
        let pageIndex = wrapped(frame, pages.count)
        let page = pages.isEmpty ? MotionPage.own : pages[pageIndex]

        let drawn: NotchCardFit
        switch page {
        case .own: drawn = fit
        case .codes: drawn = .codes
        case .numberSplit: drawn = .split
        }

        var plan = corePlan(
            fit: drawn,
            number: number,
            expiry: expiry,
            code: code,
            frame: frame,
            labels: applied.labels,
            book: book
        )

        if applied.markers {
            if pages.count > 1 {
                plan = marked(plan, count: pages.count, index: pageIndex)
            } else if let cycle = ownCycle(fit: fit, number: number, expiry: expiry, code: code) {
                plan = marked(plan, count: cycle, index: wrapped(frame, cycle))
            }
        }

        // The rule, applied in one place. Everything above decides *what* goes
        // where and in what proportion; this decides how large it is, and the
        // answer is always "as large as the strip allows". Run after the marker,
        // because a marker adds a line and changes the height it is measured
        // against, and before the scale, because the scale is defined as a
        // multiple of edge-touching rather than of whatever the fit first asked.
        plan = maximised(plan)

        return scaled(plan, by: applied.clampedScale, floor: drawn.smallestPoint)
    }

    /// A non-negative index into `count` items, however negative the frame.
    static func wrapped(_ frame: Int, _ count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((frame % count) + count) % count
    }

    /// How many steps an already-moving fit takes, when a marker would help.
    private static func ownCycle(
        fit: NotchCardFit,
        number: String,
        expiry: String,
        code: String
    ) -> Int? {
        switch fit {
        case .flip: return segments(number: number, expiry: expiry, code: code).count
        case .swap: return 2
        default: return nil
        }
    }

    /// Adds a progress marker to a plan, making room for it rather than overflowing.
    ///
    /// The leading sliver is where it goes, because on every cycling fit that is
    /// either a brand glyph or the least important half of the reading. A stacked
    /// plan is re-sized to absorb the extra line: adding one on top of a stack that
    /// was measured to fit exactly is how content gets clipped without a word.
    static func marked(_ plan: NotchSliverPlan, count: Int, index: Int) -> NotchSliverPlan {
        guard count > 1 else { return plan }
        let pips = dots(count: count, index: index)

        switch plan.leading {
        case .glyph, .none, .countdown:
            return NotchSliverPlan(
                leading: .text(pips),
                trailing: plan.trailing,
                fontSize: plan.fontSize,
                tracking: plan.tracking
            )

        case .stack(let lines):
            let texts = [pips] + lines.map(\.text)
            let resized = size(
                forCharacters: texts.map(\.count).max() ?? 1,
                lines: texts.count,
                ceiling: lines.map(\.size).max() ?? 15
            )
            var rebuilt: [NotchSliverLine] = [NotchSliverLine(pips, size: min(resized, 9), tracking: 0.5)]
            rebuilt.append(contentsOf: lines.map {
                NotchSliverLine(
                    $0.text,
                    size: resized,
                    tracking: $0.tracking,
                    isKey: $0.isKey,
                    tintIndex: $0.tintIndex
                )
            })
            return NotchSliverPlan(
                leading: .stack(rebuilt),
                trailing: plan.trailing,
                fontSize: plan.fontSize,
                tracking: plan.tracking
            )

        case .text, .brickPair:
            // Both slivers are carrying the reading, so there is genuinely nowhere
            // for a marker to go. Left alone rather than shrinking the card for it.
            return plan
        }
    }

    /// A plan with every size multiplied, clamped to what type can honestly be.
    ///
    /// The clamp is not the fit's own ceiling: the whole point of a manual size is
    /// that it may exceed what the arithmetic would have chosen. `overflows` is what
    /// tells the user they have, rather than the size silently refusing to move.
    /// - Parameter floor: The smallest point size this look may be set at. Five for
    ///   almost everything; four for the two micro looks, which are already below the
    ///   general floor before the slider touches them.
    static func scaled(
        _ plan: NotchSliverPlan,
        by scale: Double,
        floor: CGFloat = NotchCardStyling.smallestPoint
    ) -> NotchSliverPlan {
        guard abs(scale - 1) > 0.001 else { return plan }
        return NotchSliverPlan(
            leading: scaled(plan.leading, by: scale, floor: floor),
            trailing: scaled(plan.trailing, by: scale, floor: floor),
            fontSize: point(plan.fontSize, scale, floor),
            tracking: plan.tracking
        )
    }

    private static func scaled(
        _ piece: NotchSliverPiece,
        by scale: Double,
        floor: CGFloat
    ) -> NotchSliverPiece {
        switch piece {
        case .stack(let lines):
            return .stack(scaled(lines, by: scale, floor: floor))
        case .brickPair(let digits, let codes):
            // Both columns move together. Scaling one and not the other would let
            // the size slider change the *proportion* of the look rather than its
            // size, which is not what the control says it does.
            return .brickPair(
                digits: scaled(digits, by: scale, floor: floor),
                codes: scaled(codes, by: scale, floor: floor)
            )
        case .glyph, .text, .countdown, .none:
            return piece
        }
    }

    private static func scaled(
        _ lines: [NotchSliverLine],
        by scale: Double,
        floor: CGFloat
    ) -> [NotchSliverLine] {
        lines.map {
            NotchSliverLine(
                $0.text,
                size: point($0.size, scale, floor),
                tracking: $0.tracking,
                isKey: $0.isKey,
                tintIndex: $0.tintIndex
            )
        }
    }

    private static func point(_ size: CGFloat, _ scale: Double, _ floor: CGFloat) -> CGFloat {
        let raised = size * CGFloat(scale)
        let clamped = min(max(raised, floor), NotchCardStyling.largestPoint)
        return (clamped * 2).rounded(.down) / 2
    }

    // MARK: - Maximising

    /// How tall a symbol is as a fraction of its point size.
    ///
    /// More than a line of type, because an SF Symbol carries bearing above and
    /// below the cap height that a digit does not. The brand glyph is the one thing
    /// on a sliver that is not text, and sizing it as though it were is how it ends
    /// up with its top clipped off.
    static let glyphAdvance: CGFloat = 1.4

    /// Characters to reserve for the self-driving countdown.
    ///
    /// It draws itself — the app never sees the string — so the width has to be
    /// budgeted rather than measured. Five covers `59:59`, which is more than the
    /// five-minute lifetime can ever produce, so this is a ceiling and not a guess.
    static let countdownCharacters = 5

    /// A plan drawn as large as its slivers physically allow.
    ///
    /// **This is the size rule of the whole app, and it has one implementation.**
    /// Every size a fit works out for itself is a statement of *proportion* — the
    /// number small and the expiry large in Two-up, the codes standing two rows
    /// tall beside the digits in the brick looks. This multiplies that proportion
    /// up until the binding constraint, the widest line across or the whole stack
    /// down, lands exactly on the edge of the strip.
    ///
    /// It scales down as readily as up, and that is deliberate rather than a
    /// contradiction: a fit that over-asked is drawn at edge-touching too, because
    /// edge-touching is one size, not a range. What it never does is leave room on
    /// the table.
    ///
    /// Sides are solved separately where they can be. A stack carries its own line
    /// sizes, so the leading and trailing slivers each get their own answer and the
    /// side with an expiry on it is not held down to the size of the side with eight
    /// digits. The pieces that ride `fontSize` — a plain line of text, the glyph,
    /// the countdown — share one number by construction, so those are solved
    /// together and the longer of the two sides sets it.
    ///
    /// Rounded down to the half point, like every other size here, so a line lands
    /// within half a point under its edge rather than a hair over it.
    static func maximised(_ plan: NotchSliverPlan) -> NotchSliverPlan {
        let shared = min(
            sharedHeadroom(plan.leading, at: plan.fontSize),
            sharedHeadroom(plan.trailing, at: plan.fontSize)
        )
        let leading = maximised(plan.leading)
        let trailing = maximised(plan.trailing)

        let fontSize: CGFloat
        if shared.isFinite {
            fontSize = half(plan.fontSize * shared)
        } else {
            // Nothing on either side rides the plan's own size, so it is describing
            // the look rather than drawing it. Re-derived from what the two stacks
            // actually ended up at, so it cannot drift away from them.
            fontSize = min(representativeSize(of: leading), representativeSize(of: trailing))
        }

        return NotchSliverPlan(
            leading: leading,
            trailing: trailing,
            fontSize: max(fontSize, 1),
            tracking: plan.tracking
        )
    }

    /// The room left for the pieces that are drawn at the plan's own font size.
    ///
    /// Infinite for the pieces that carry their own sizes, so they never bind the
    /// shared number, and never leave it unsolved either.
    private static func sharedHeadroom(_ piece: NotchSliverPiece, at fontSize: CGFloat) -> CGFloat {
        guard fontSize > 0 else { return .infinity }
        switch piece {
        case .stack, .brickPair, .none:
            return .infinity
        case .glyph:
            // No width to speak of — one symbol in a strip built for seven
            // characters — so height is the only thing that can stop it.
            return usableSliverHeight / (fontSize * glyphAdvance)
        case .countdown:
            return headroom(characters: countdownCharacters, at: fontSize)
        case .text(let value):
            return headroom(characters: value.count, at: fontSize)
        }
    }

    /// The factor that puts a line of `characters` exactly on both edges.
    private static func headroom(characters: Int, at size: CGFloat) -> CGFloat {
        guard characters > 0, size > 0 else { return .infinity }
        let byWidth = usableSliver / (CGFloat(characters) * size * digitAdvance)
        let byHeight = usableSliverHeight / (size * lineAdvance)
        return min(byWidth, byHeight)
    }

    /// One piece, scaled so its own binding edge is touched exactly.
    private static func maximised(_ piece: NotchSliverPiece) -> NotchSliverPiece {
        switch piece {
        case .glyph, .countdown, .text, .none:
            // Sized by `fontSize`, which `maximised(_ plan:)` solves for both sides
            // at once. Nothing to do here.
            return piece

        case .stack(let lines):
            guard let factor = stackHeadroom(lines) else { return piece }
            return .stack(lines.map { $0.resized(by: factor) })

        case .brickPair(let digits, let codes):
            guard let factor = brickHeadroom(digits: digits, codes: codes) else { return piece }
            // Both columns move by the same factor. Scaling them apart would let
            // this change the *proportion* of the look rather than its size, and the
            // proportion is the fit's decision, not this function's.
            return .brickPair(
                digits: digits.map { $0.resized(by: factor) },
                codes: codes.map { $0.resized(by: factor) }
            )
        }
    }

    /// The factor that puts a stack against the width and the height of its strip.
    private static func stackHeadroom(_ lines: [NotchSliverLine]) -> CGFloat? {
        let widest = lines.map { width($0.text.count, at: $0.size) }.max() ?? 0
        let tall = lines.reduce(CGFloat.zero) { $0 + $1.size * lineAdvance }
        guard widest > 0 || tall > 0 else { return nil }
        let byWidth = widest > 0 ? usableSliver / widest : CGFloat.infinity
        let byHeight = tall > 0 ? usableSliverHeight / tall : CGFloat.infinity
        let factor = min(byWidth, byHeight)
        return factor.isFinite ? factor : nil
    }

    /// The same for a block of digits with a column of codes beside it.
    ///
    /// The gap between the two columns is a fixed two points and does not scale
    /// with the type, so it comes off the available width before the division
    /// rather than being multiplied along with everything else.
    private static func brickHeadroom(digits: [NotchSliverLine], codes: [NotchSliverLine]) -> CGFloat? {
        let digitWidth = digits.map { width($0.text.count, at: $0.size) }.max() ?? 0
        let codeWidth = codes.map { width($0.text.count, at: $0.size) }.max() ?? 0
        let across = digitWidth + codeWidth
        guard across > 0 else { return nil }

        let spare = usableSliver - (codes.isEmpty ? 0 : brickColumnGap)
        let byWidth = spare / across

        let digitHeight = digits.reduce(CGFloat.zero) { $0 + $1.size * lineAdvance }
        let codeHeight = codes.reduce(CGFloat.zero) { $0 + $1.size * lineAdvance * brickCodeRowSpan }
        let tall = max(digitHeight, codeHeight)
        let byHeight = tall > 0 ? usableSliverHeight / tall : CGFloat.infinity

        let factor = min(byWidth, byHeight)
        return factor.isFinite ? factor : nil
    }

    /// The size that describes a piece, for a plan's own `fontSize`.
    private static func representativeSize(of piece: NotchSliverPiece) -> CGFloat {
        switch piece {
        case .stack(let lines):
            return lines.map(\.size).max() ?? .greatestFiniteMagnitude
        case .brickPair(let digits, _):
            // The digits rather than the codes: the block is what the look is for,
            // and the codes are deliberately larger than it.
            return digits.first?.size ?? .greatestFiniteMagnitude
        case .glyph, .text, .countdown, .none:
            return .greatestFiniteMagnitude
        }
    }

    // MARK: - Fitting

    /// True when a plan asks for more room than a sliver has.
    ///
    /// The same arithmetic the sizes are derived from, run backwards. A combination
    /// that fails this is drawn clipped by the system with no warning, so the picker
    /// asks before it commits rather than after.
    /// - Parameter face: The lettering the plan was measured in. A plan built for
    ///   one face and checked against another would fit or overflow for the wrong
    ///   reasons, so the gallery names the face it drew with.
    static func overflows(_ plan: NotchSliverPlan, face: NotchTypeface.Face? = nil) -> Bool {
        measuring(face) {
            overflows(plan.leading, fontSize: plan.fontSize) || overflows(plan.trailing, fontSize: plan.fontSize)
        }
    }

    private static func overflows(_ piece: NotchSliverPiece, fontSize: CGFloat) -> Bool {
        switch piece {
        case .none:
            return false
        case .glyph:
            // Measured on the same model `maximised` sizes it with. It used to be
            // exempt here while being bounded there, so the two disagreed about the
            // same strip: a plan the glyph was holding back read as having room to
            // spare, and the one thing an overflow check must never do is say a
            // combination fits when the thing that decided its size says otherwise.
            return fontSize * glyphAdvance > usableSliverHeight
        case .countdown:
            // It draws itself, so its width is budgeted rather than measured — the
            // same budget `maximised` sizes against.
            return width(countdownCharacters, at: fontSize) > usableSliver
        case .text(let value):
            return width(value.count, at: fontSize) > usableSliver
                || fontSize * lineAdvance > usableSliverHeight
        case .stack(let lines):
            let tooWide = lines.contains { width($0.text.count, at: $0.size) > usableSliver }
            let height = lines.reduce(CGFloat.zero) { $0 + $1.size * lineAdvance }
            return tooWide || height > usableSliverHeight
        case .brickPair(let digits, let codes):
            // Side by side, so the widths *add* rather than each being checked
            // against the whole sliver. Measured off the widest line in each column
            // plus the gap between them; heights are checked per column, since the
            // two columns stand alongside one another rather than stacking.
            let digitWidth = digits.map { width($0.text.count, at: $0.size) }.max() ?? 0
            let codeWidth = codes.map { width($0.text.count, at: $0.size) }.max() ?? 0
            let across = digitWidth + (codes.isEmpty ? 0 : brickColumnGap) + codeWidth
            let digitHeight = digits.reduce(CGFloat.zero) { $0 + $1.size * lineAdvance }
            let codeHeight = codes.reduce(CGFloat.zero) { $0 + $1.size * lineAdvance * brickCodeRowSpan }
            return across > usableSliver
                || max(digitHeight, codeHeight) > usableSliverHeight
        }
    }

    private static func width(_ characters: Int, at size: CGFloat) -> CGFloat {
        CGFloat(characters) * size * digitAdvance
    }

    /// The largest scale at which this combination still fits, at or below the ask.
    ///
    /// Walked downwards in twentieths rather than solved algebraically, because the
    /// sizes are rounded to the half point at three separate stages and a closed
    /// form would disagree with what actually gets drawn.
    static func largestFittingScale(
        fit: NotchCardFit,
        number: String,
        expiry: String,
        code: String,
        frame: Int,
        styling: NotchCardStyling,
        face: NotchTypeface.Face? = nil
    ) -> Double {
        measuring(face) {
            var attempt = styling.clampedScale
            var trial = styling
            while attempt >= NotchCardStyling.scaleRange.lowerBound {
                trial.scale = attempt
                let candidate = plan(
                    fit: fit,
                    number: number,
                    expiry: expiry,
                    code: code,
                    frame: frame,
                    styling: trial
                )
                if !overflows(candidate) { return attempt }
                attempt -= 0.05
            }
            return NotchCardStyling.scaleRange.lowerBound
        }
    }

    /// The chosen fit and combination, drawn as one plan without any of the layering.
    private static func corePlan(
        fit: NotchCardFit,
        number: String,
        expiry: String,
        code: String,
        frame: Int,
        labels: Bool,
        book: [NotchCardNote] = []
    ) -> NotchSliverPlan {
        switch fit {
        case .settle:
            // The number reads straight across the camera the way it is printed —
            // first half left, second half right — with the two short fields
            // underneath. The only stacked fit whose reading order is left-to-right
            // rather than top-to-bottom, which is why it is the default.
            let (first, second) = halves(number)
            return stackedPlan(
                leading: [.digits(first, isKey: true), .expiry(expiry)],
                trailing: [.digits(second, isKey: true), .code(code)],
                labels: labels
            )

        case .stacked:
            let (first, second) = halves(number)
            return stackedPlan(
                leading: [.digits(first), .digits(second)],
                trailing: [.expiry(expiry), .code(code)],
                labels: labels
            )

        case .grouped:
            // Four characters a line is the widest the number can be set: two
            // lines of four clear the height, and four digits leave 19 points of
            // width to play with where eight leave nine.
            let groups = groupsOfFour(number)
            let split = groups.count / 2 + groups.count % 2
            return stackedPlan(
                leading: groups.prefix(split).map { .digits($0) },
                trailing: groups.dropFirst(split).map { .digits($0) },
                labels: labels,
                ceiling: 14
            )

        case .ladder:
            let groups = groupsOfFour(number)
            let split = groups.count / 2 + groups.count % 2
            return stackedPlan(
                leading: groups.prefix(split).map { .digits($0) } + [.expiry(expiry)],
                trailing: groups.dropFirst(split).map { .digits($0) } + [.code(code)],
                labels: labels
            )

        case .twoUp:
            // The one fit that sets its two lines at different sizes on purpose:
            // the number is the line you copy, the expiry and code are the lines
            // you retype by eye, so those get the points.
            let (first, second) = halves(number)
            let small = size(forCharacters: max(first.count, second.count), ceiling: 8)
            let large = size(forCharacters: max(expiry.count, code.count), ceiling: 15)
            return NotchSliverPlan(
                leading: .stack([
                    NotchSliverLine(first, size: small, tracking: -0.3),
                    NotchSliverLine(expiry, size: large, isKey: true)
                ]),
                trailing: .stack([
                    NotchSliverLine(second, size: small, tracking: -0.3),
                    NotchSliverLine(code, size: large, isKey: true)
                ]),
                fontSize: large,
                tracking: -0.2
            )

        case .twinScroll:
            // Half a lap apart, so whichever side you happen to be looking at, the
            // other one is already showing the part you have not read yet.
            let line = fullLine(number: number, expiry: expiry, code: code)
            let width = 7
            return NotchSliverPlan(
                leading: .text(window(line, offset: frame, width: width)),
                trailing: .text(window(line, offset: frame + line.count / 2, width: width)),
                fontSize: size(forCharacters: width, ceiling: 12),
                tracking: -0.2
            )

        case .focus:
            let pieces = quarters(number: number)
            guard !pieces.isEmpty else {
                return NotchSliverPlan(leading: .glyph, trailing: .countdown, fontSize: 13)
            }
            let index = ((frame % pieces.count) + pieces.count) % pieces.count
            let piece = pieces[index]
            let large = size(forCharacters: piece.count, ceiling: 17)
            return NotchSliverPlan(
                leading: .stack([
                    NotchSliverLine(dots(count: pieces.count, index: index), size: 9, tracking: 0.5)
                ]),
                trailing: .stack([
                    NotchSliverLine(piece, size: large, tracking: -0.2, isKey: true)
                ]),
                fontSize: large
            )

        case .expand, .lastFour:
            return NotchSliverPlan(
                leading: .glyph,
                trailing: .text(CardDigits.lastFour(number)),
                fontSize: 13
            )

        case .crawl:
            // The trailing sliver runs exactly one window ahead of the leading
            // one, so the two of them together are fourteen consecutive
            // characters with the camera sitting in the middle of the string.
            // Twin scroll deliberately does the opposite — half a lap apart — so
            // the two are genuinely different fits rather than one tuned twice.
            let line = fullLine(number: number, expiry: expiry, code: code)
            let width = 7
            return NotchSliverPlan(
                leading: .text(window(line, offset: frame, width: width)),
                trailing: .text(window(line, offset: frame + width, width: width)),
                fontSize: size(forCharacters: width, ceiling: 12),
                tracking: -0.2
            )

        case .swap:
            // Two complete readings rather than a window on to one. Nothing here
            // is set small, which is the whole trade: the half you are not
            // looking at is genuinely absent rather than shrunk.
            if frame.isMultiple(of: 2) {
                let (first, second) = halves(number)
                return NotchSliverPlan(
                    leading: .text(first),
                    trailing: .text(second),
                    fontSize: size(forCharacters: max(first.count, second.count), ceiling: 12),
                    tracking: -0.2
                )
            }
            return NotchSliverPlan(
                leading: .text(expiry),
                trailing: .text(code),
                fontSize: size(forCharacters: max(expiry.count, code.count), ceiling: 14)
            )

        case .brick:
            // Ladder with the names switched on, which is all it has ever been.
            // Kept as its own fit because it shipped as one and someone has it
            // chosen; `forcesLabels` is what guarantees the names appear whether or
            // not the Labels effect is on.
            let groups = groupsOfFour(number)
            let split = groups.count / 2 + groups.count % 2
            return stackedPlan(
                leading: groups.prefix(split).map { .digits($0) } + [.expiry(expiry)],
                trailing: groups.dropFirst(split).map { .digits($0) } + [.code(code)],
                labels: true,
                ceiling: 12
            )

        case .microList:
            return microListPlan(number: number, expiry: expiry, code: code, book: book)

        case .microDossier:
            return microDossierPlan(number: number, expiry: expiry, code: code, book: book)

        case .cardDetail:
            return cardDetailPlan(number: number, expiry: expiry, code: code, book: book)

        case .twoCards:
            return twoCardsPlan(number: number, expiry: expiry, code: code, book: book)

        case .split:
            let (first, second) = halves(number)
            return NotchSliverPlan(
                leading: .text(first),
                trailing: .text(second),
                fontSize: size(forCharacters: max(first.count, second.count), ceiling: 12),
                tracking: -0.2
            )

        case .codes:
            return NotchSliverPlan(
                leading: .text(expiry),
                trailing: .text(code),
                fontSize: size(forCharacters: max(expiry.count, code.count), ceiling: 14)
            )

        case .ticker:
            let line = fullLine(number: number, expiry: expiry, code: code)
            let width = 7
            return NotchSliverPlan(
                leading: .glyph,
                trailing: .text(window(line, offset: frame, width: width)),
                fontSize: size(forCharacters: width, ceiling: 12)
            )

        case .flip:
            let pieces = segments(number: number, expiry: expiry, code: code)
            guard !pieces.isEmpty else {
                return NotchSliverPlan(leading: .glyph, trailing: .countdown, fontSize: 13)
            }
            let piece = pieces[((frame % pieces.count) + pieces.count) % pieces.count]
            return NotchSliverPlan(
                leading: .glyph,
                trailing: .text(piece),
                fontSize: size(forCharacters: piece.count, ceiling: 14)
            )

        case .quads:
            let pieces = quarters(number: number)
            guard !pieces.isEmpty else {
                return NotchSliverPlan(leading: .glyph, trailing: .countdown, fontSize: 13)
            }
            let index = ((frame % pieces.count) + pieces.count) % pieces.count
            let piece = pieces[index]
            return NotchSliverPlan(
                leading: .text("\(index + 1)/\(pieces.count)"),
                trailing: .text(piece),
                fontSize: size(forCharacters: piece.count, ceiling: 15)
            )

        case .pairs:
            return stepPlan(steps: pairSteps(number: number, expiry: expiry, code: code), frame: frame)

        case .eights:
            return stepPlan(steps: eightSteps(number: number, expiry: expiry, code: code), frame: frame)

        case .pingPong:
            return pingPongPlan(number: number, expiry: expiry, code: code, frame: frame)
        }
    }

    // MARK: - The three stepping looks

    /// One step of a look that puts something either side of the camera.
    ///
    /// A pair of strings rather than a whole plan, so these three looks decide only
    /// *what* goes on each side and `stepPlan` does the rest identically for all of
    /// them. Sizing is deliberately not their business: `maximised` settles that
    /// afterwards, from the strip rather than from a constant typed here.
    nonisolated struct NotchStep: Sendable, Hashable {
        let leading: String
        let trailing: String
    }

    /// The number two digits at a time, four digits to a step.
    ///
    /// Two characters a sliver is the smallest unit worth showing and therefore the
    /// largest type on offer: a strip that holds seven characters at a readable size
    /// holds two at about three times it. The expiry and the code arrive together at
    /// the end and are smaller, for the honest reason that five characters cannot be
    /// the size of two.
    static func pairSteps(number: String, expiry: String, code: String) -> [NotchStep] {
        chunked(CardDigits.plain(number), by: 2, expiry: expiry, code: code)
    }

    /// Half the number a step: two groups of four, one either side of the camera.
    ///
    /// The reading order is the printed one, left to right across the camera, which
    /// is what separates it from every fit that stacks. Three steps for a sixteen
    /// digit card, four for a nineteen, and no group is ever cut in half.
    static func eightSteps(number: String, expiry: String, code: String) -> [NotchStep] {
        steps(from: quarters(number: number), expiry: expiry, code: code)
    }

    /// The number cut into pieces of `width`, two pieces to a step.
    private static func chunked(
        _ digits: String,
        by width: Int,
        expiry: String,
        code: String
    ) -> [NotchStep] {
        var pieces: [String] = []
        var index = digits.startIndex
        while index < digits.endIndex {
            let end = digits.index(index, offsetBy: width, limitedBy: digits.endIndex) ?? digits.endIndex
            pieces.append(String(digits[index..<end]))
            index = end
        }
        return steps(from: pieces, expiry: expiry, code: code)
    }

    /// Pieces paired off across the camera, with the two short fields last.
    private static func steps(from pieces: [String], expiry: String, code: String) -> [NotchStep] {
        var out: [NotchStep] = []
        for start in stride(from: 0, to: pieces.count, by: 2) {
            out.append(
                NotchStep(
                    leading: pieces[start],
                    trailing: start + 1 < pieces.count ? pieces[start + 1] : ""
                )
            )
        }
        if !expiry.isEmpty || !code.isEmpty {
            out.append(NotchStep(leading: expiry, trailing: code))
        }
        return out
    }

    /// One step drawn either side of the camera.
    ///
    /// An absent side is drawn as nothing rather than as an empty string, so the odd
    /// last step of a fifteen-digit card leaves a clean sliver instead of a blank one
    /// that still reserves its width.
    private static func stepPlan(steps: [NotchStep], frame: Int) -> NotchSliverPlan {
        guard !steps.isEmpty else {
            return NotchSliverPlan(leading: .glyph, trailing: .countdown, fontSize: 13)
        }
        let step = steps[wrapped(frame, steps.count)]
        let widest = max(step.leading.count, step.trailing.count, 1)
        return NotchSliverPlan(
            leading: step.leading.isEmpty ? .none : .text(step.leading),
            trailing: step.trailing.isEmpty ? .none : .text(step.trailing),
            fontSize: size(forCharacters: widest, ceiling: NotchCardStyling.largestPoint),
            tracking: -0.2
        )
    }

    /// The card thrown from one side of the camera to the other.
    ///
    /// Each field gets a whole sliver to itself, which is why it is drawn as a
    /// one-line stack rather than as text: a stack carries its own size, so the
    /// digits are maximised against their own strip and are not held down to the
    /// size of the marker sitting opposite them.
    static func pingPongPlan(
        number: String,
        expiry: String,
        code: String,
        frame: Int
    ) -> NotchSliverPlan {
        let pieces = segments(number: number, expiry: expiry, code: code)
        guard !pieces.isEmpty else {
            return NotchSliverPlan(leading: .glyph, trailing: .countdown, fontSize: 13)
        }

        let index = wrapped(frame, pieces.count)
        let piece = pieces[index]
        let point = size(forCharacters: piece.count, ceiling: NotchCardStyling.largestPoint)
        let field = NotchSliverPiece.stack([
            NotchSliverLine(piece, size: point, tracking: -0.2, isKey: true)
        ])
        let marker = NotchSliverPiece.stack([
            NotchSliverLine(dots(count: pieces.count, index: index), size: 9, tracking: 0.5)
        ])
        let onLeft = index.isMultiple(of: 2)

        return NotchSliverPlan(
            leading: onLeft ? field : marker,
            trailing: onLeft ? marker : field,
            fontSize: point,
            tracking: -0.2
        )
    }

    // MARK: - The two brick-pair looks

    /// Rows of digits in the block. Four rows of four is how a card is printed.
    static let brickRows = 4
    /// Points between the block of digits and the column of codes beside it.
    static let brickColumnGap: CGFloat = 2
    /// How many rows of digits each code field stands as tall as.
    static let brickCodeRowSpan: CGFloat = 2
    /// Lines of billing detail opposite the block in One card in detail.
    static let cardDetailBillingLines = 4

    /// The two type sizes for a block of digits with its codes beside it.
    ///
    /// Solved together rather than one at a time, because the two columns share one
    /// 46-point sliver and every point given to one is taken from the other. The
    /// digits are set from the *height* first — four rows up a 33-point strip is
    /// just over seven points, and that is the binding constraint, not the width —
    /// and the codes then take whatever width is left over.
    ///
    /// The codes are allowed to be larger than the digits, and usually are, because
    /// each stands as tall as two rows of digits. They are capped at that span: a
    /// code set taller than the two rows it sits beside would push the block out of
    /// the strip, which is the one thing the arithmetic here exists to prevent.
    static func brickSizes(rows: Int, codeCharacters: Int) -> (digits: CGFloat, codes: CGFloat) {
        let rowCount = max(1, rows)
        let digitsByHeight = usableSliverHeight / (CGFloat(rowCount) * lineAdvance)
        let digits = min(digitsByHeight, 8)

        guard codeCharacters > 0 else {
            return (half(digits), half(min(digits * brickCodeRowSpan, largestBrickCode)))
        }

        let digitsWidth = CGFloat(CardDigits.groupSize) * digits * digitAdvance
        let spare = usableSliver - digitsWidth - brickColumnGap
        let codesByWidth = spare / (CGFloat(codeCharacters) * digitAdvance)
        let codes = min(codesByWidth, digits * brickCodeRowSpan, largestBrickCode)

        return (half(digits), half(max(codes, NotchCardStyling.smallestPoint)))
    }

    /// The largest a code field is set, however much room the digits leave.
    ///
    /// Past this it stops reading as a field beside the number and starts reading as
    /// the headline of the pill, which is the wrong emphasis: the number is what the
    /// look is for.
    private static let largestBrickCode: CGFloat = 12

    /// Rounded down to the half point, the way every other size here is.
    static func half(_ value: CGFloat) -> CGFloat {
        (value * 2).rounded(.down) / 2
    }

    /// One card as a block of digits with its two codes standing beside it.
    ///
    /// The shared half of both brick-pair looks. `isKey` on the two code lines is
    /// what gives them the skin's own signature colour — blue in Signal, green in
    /// Terminal, mint in Vitals — rather than a fixed blue that would fight two of
    /// the three skins.
    static func brickPairPiece(for note: NotchCardNote) -> NotchSliverPiece {
        let groups = quarters(number: note.displayNumber)
        let codes = [note.expiry, note.code].filter { !$0.isEmpty }
        let sizes = brickSizes(
            rows: max(groups.count, 1),
            codeCharacters: codes.map(\.count).max() ?? 0
        )

        return .brickPair(
            digits: groups.map {
                NotchSliverLine($0, size: sizes.digits, tracking: -0.1)
            },
            codes: codes.map {
                NotchSliverLine($0, size: sizes.codes, tracking: -0.1, isKey: true)
            }
        )
    }

    /// One card in detail: the block of digits left, its billing address right.
    ///
    /// The block sets the sizes and the address side follows, because the number is
    /// the fixed quantity — sixteen digits, always — and the address is whatever the
    /// card happens to carry.
    static func cardDetailPlan(
        number: String,
        expiry: String,
        code: String,
        book: [NotchCardNote]
    ) -> NotchSliverPlan {
        let note = NotchCardNote.pinned(book: book, number: number, expiry: expiry, code: code)
        let leading = brickPairPiece(for: note)
        let digitSize = digitPoint(of: leading)
        let billing = billingLines(for: note, matching: digitSize)
        return NotchSliverPlan(
            leading: leading,
            trailing: .stack(billing.lines.map {
                NotchSliverLine($0, size: billing.size, tracking: -0.3)
            }),
            fontSize: min(digitSize, billing.size),
            tracking: -0.2
        )
    }

    /// The billing side: four lines packed with as much of the address as will fit.
    ///
    /// Set at the block's own size when the address fits at that size, because the
    /// two sides of one card reading at two sizes looks like a mistake. When it does
    /// not fit, the size steps down by half a point at a time rather than the text
    /// being cut — the look is called *in detail*, and dropping the country to keep
    /// a font size would be the wrong way round. It stops at the look's own floor,
    /// and what still does not fit is genuinely more address than a 46-point strip
    /// can hold.
    ///
    /// Ordered address-first: the street, the city line and the country are what a
    /// checkout asks for and what the app is otherwise unlocked to read. The name and
    /// the bank follow and appear only if there is room left over.
    private static func billingLines(
        for note: NotchCardNote,
        matching digitSize: CGFloat
    ) -> (lines: [String], size: CGFloat) {
        let fields = [note.addressLine, note.locality, note.country, note.name, note.bank]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !fields.isEmpty else {
            // Said rather than left blank. An empty sliver beside a full one reads as
            // a pill that failed to draw, when in fact the card has no address.
            return (
                wrapped(
                    "no address saved",
                    width: charactersPerLine(at: digitSize),
                    maxLines: cardDetailBillingLines
                ),
                digitSize
            )
        }

        let text = fields.joined(separator: " · ")
        let floor = NotchCardFit.cardDetail.smallestPoint
        var attempt = digitSize
        while attempt > floor {
            let lines = wrapped(
                text,
                width: charactersPerLine(at: attempt),
                maxLines: cardDetailBillingLines
            )
            if fits(text, in: lines) { return (lines, attempt) }
            attempt -= 0.5
        }

        return (
            wrapped(text, width: charactersPerLine(at: floor), maxLines: cardDetailBillingLines),
            floor
        )
    }

    /// True when wrapping kept every word of the original.
    ///
    /// Compared on the words rather than on character counts, because wrapping drops
    /// the spaces it breaks at and a length comparison would call a line short by
    /// however many breaks it happened to make. `wrapped` also cuts a word too long
    /// for the width, so a word surviving in pieces is not the same as surviving.
    private static func fits(_ text: String, in lines: [String]) -> Bool {
        let wanted = text.split(separator: " ").map(String.init)
        let got = Set(lines.flatMap { $0.split(separator: " ").map(String.init) })
        return wanted.allSatisfy(got.contains)
    }

    /// How many characters of a sliver one line holds at a given size.
    static func charactersPerLine(at size: CGFloat) -> Int {
        guard size > 0 else { return 0 }
        return max(1, Int((usableSliver / (size * digitAdvance)).rounded(.down)))
    }

    /// Two cards at once, one either side, in the same block-and-codes formation.
    ///
    /// Both sides are drawn identically on purpose: the point of the look is that two
    /// cards can be compared at a glance, and a comparison where the two halves are
    /// laid out differently is not one.
    static func twoCardsPlan(
        number: String,
        expiry: String,
        code: String,
        book: [NotchCardNote]
    ) -> NotchSliverPlan {
        let pair = NotchCardNote.pair(book: book, number: number, expiry: expiry, code: code)

        guard let first = pair.first else {
            return NotchSliverPlan(leading: .glyph, trailing: .countdown, fontSize: 13)
        }

        let leading = brickPairPiece(for: first)
        guard pair.count > 1, let second = pair.last else {
            // One card is the honest answer when the book holds one card. Said in
            // words rather than by drawing the same card twice, which would read as
            // two cards that happen to match.
            let notePoint = size(forCharacters: 12, lines: 3, ceiling: 7)
            return NotchSliverPlan(
                leading: leading,
                trailing: .stack(
                    wrapped(
                        "no second card yet",
                        width: charactersPerLine(at: notePoint),
                        maxLines: 3
                    )
                    .map { NotchSliverLine($0, size: notePoint, tracking: -0.3) }
                ),
                fontSize: notePoint,
                tracking: -0.2
            )
        }

        let trailing = brickPairPiece(for: second)
        return NotchSliverPlan(
            leading: leading,
            trailing: trailing,
            // The digit size of whichever side ended up smaller, so the plan's own
            // font size describes the look rather than repeating a constant that
            // would drift the moment `brickSizes` is retuned.
            fontSize: min(digitPoint(of: leading), digitPoint(of: trailing)),
            tracking: -0.2
        )
    }

    /// The size the digits in a brick-pair piece ended up at.
    private static func digitPoint(of piece: NotchSliverPiece) -> CGFloat {
        guard case .brickPair(let digits, _) = piece else { return 7 }
        return digits.first?.size ?? 7
    }

    // MARK: - The two micro looks

    /// How many cards one sliver of the micro list holds.
    static let microListPerSliver = 3
    /// Lines each card takes in the micro list: the number, then expiry and code.
    static let microListLinesPerCard = 2
    /// The widest a micro line may be before it is wrapped or cut.
    ///
    /// Nineteen characters, because that is what a grouped sixteen-digit number is
    /// and the number is the widest thing in either sliver. It was seventeen while
    /// these looks drew their digits bare; wrapping an address narrower than the
    /// number beside it would leave width unused for no reason, since the number is
    /// what sets the size in the first place.
    static let microLineWidth = 19

    /// Six cards at once: three a side, two lines each, one colour per card.
    ///
    /// The densest thing this app draws, and the arithmetic says so plainly: six
    /// lines up a 33-point sliver is four and three quarter points, and sixteen
    /// digits across 46 is four and three quarters again — so both constraints land
    /// in the same place and there is nothing to trade. What makes it readable at
    /// that size is not the type, it is the colour: each card's two lines are tinted
    /// together, so the eye separates six cards without needing a rule between them.
    static func microListPlan(
        number: String,
        expiry: String,
        code: String,
        book: [NotchCardNote]
    ) -> NotchSliverPlan {
        let notes = NotchCardNote.roster(
            book: book,
            pinning: number,
            expiry: expiry,
            code: code,
            limit: microListPerSliver * 2
        )

        let left = Array(notes.prefix(microListPerSliver))
        let right = Array(notes.dropFirst(microListPerSliver))

        // One size for both slivers here, unlike the stacked fits. Six rows of
        // digits either side of a camera are read as one table, and a table whose
        // two halves are set at different sizes reads as a mistake.
        let widest = notes.map { max($0.displayNumber.count, $0.shortLine.count) }.max() ?? 19
        let rows = max(left.count, right.count) * microListLinesPerCard
        let point = size(forCharacters: widest, lines: max(1, rows), ceiling: 8)

        return NotchSliverPlan(
            leading: .stack(microRows(left, from: 0, size: point)),
            trailing: .stack(microRows(right, from: left.count, size: point)),
            fontSize: point,
            tracking: -0.3
        )
    }

    /// Two lines per card, both carrying the card's own colour index.
    private static func microRows(
        _ notes: [NotchCardNote],
        from offset: Int,
        size point: CGFloat
    ) -> [NotchSliverLine] {
        notes.enumerated().flatMap { index, note -> [NotchSliverLine] in
            let tint = offset + index
            return [
                NotchSliverLine(note.displayNumber, size: point, tracking: -0.3, tintIndex: tint),
                NotchSliverLine(note.shortLine, size: point, tracking: -0.2, tintIndex: tint)
            ]
        }
    }

    /// One card's details left of the camera, its billing address right.
    ///
    /// The only look that shows an address, and the reason it exists: the number is
    /// on the pill already, but the name, the bank and the street it is registered to
    /// are the fields a checkout asks for next, and until now every one of them meant
    /// unlocking the phone and opening the app.
    static func microDossierPlan(
        number: String,
        expiry: String,
        code: String,
        book: [NotchCardNote]
    ) -> NotchSliverPlan {
        let note = NotchCardNote.pinned(book: book, number: number, expiry: expiry, code: code)

        var left: [String] = [note.displayNumber, note.shortLine]
        left.append(contentsOf: wrapped(note.name, width: microLineWidth, maxLines: 2))
        left.append(contentsOf: wrapped(note.bank, width: microLineWidth, maxLines: 2))

        var right: [String] = []
        right.append(contentsOf: wrapped(note.addressLine, width: microLineWidth, maxLines: 2))
        right.append(contentsOf: wrapped(note.locality, width: microLineWidth, maxLines: 2))
        right.append(contentsOf: wrapped(note.country, width: microLineWidth, maxLines: 1))
        if right.isEmpty {
            // Said rather than left blank. An empty sliver beside a full one looks
            // like the pill failed to draw, when in fact the card has no address.
            right = wrapped("no address saved", width: microLineWidth, maxLines: 2)
        }

        return NotchSliverPlan(
            leading: .stack(microStack(left, size: microSize(left), keyFirst: true)),
            trailing: .stack(microStack(right, size: microSize(right), keyFirst: false)),
            fontSize: min(microSize(left), microSize(right)),
            tracking: -0.3
        )
    }

    /// The size at which these lines clear both the width and the height of a sliver.
    private static func microSize(_ lines: [String]) -> CGFloat {
        size(
            forCharacters: lines.map(\.count).max() ?? 1,
            lines: max(1, lines.count),
            ceiling: 8
        )
    }

    private static func microStack(_ lines: [String], size point: CGFloat, keyFirst: Bool) -> [NotchSliverLine] {
        lines.enumerated().map { index, text in
            NotchSliverLine(text, size: point, tracking: -0.3, isKey: keyFirst && index == 0)
        }
    }

    /// A stacked plan whose two slivers are each set as large as they will go.
    ///
    /// Sized per sliver rather than once for both: the side holding eight digits
    /// and the side holding an expiry have different budgets, and forcing the
    /// roomier one down to match the tighter one throws away legibility for the
    /// sake of symmetry nobody asked for.
    private static func stackedPlan(
        leading: [NotchStackValue],
        trailing: [NotchStackValue],
        labels: Bool,
        ceiling: CGFloat = 15
    ) -> NotchSliverPlan {
        let left = labels ? leading.flatMap(\.labelled) : leading
        let right = labels ? trailing.flatMap(\.labelled) : trailing

        let leftSize = size(
            forCharacters: left.map(\.text.count).max() ?? 1,
            lines: max(1, left.count),
            ceiling: ceiling
        )
        let rightSize = size(
            forCharacters: right.map(\.text.count).max() ?? 1,
            lines: max(1, right.count),
            ceiling: ceiling
        )
        return NotchSliverPlan(
            leading: .stack(left.map { $0.line(size: leftSize) }),
            trailing: .stack(right.map { $0.line(size: rightSize) }),
            fontSize: min(leftSize, rightSize),
            tracking: -0.2
        )
    }

}

/// One value going into a stacked sliver, and what it is called.
///
/// Exists so the Labels effect can be applied in one place rather than being
/// hard-coded into each stacked fit. A fit says "this line is the expiry"; whether
/// the word EXP appears above it is then a decision made once, in `stackedPlan`.
nonisolated struct NotchStackValue: Sendable, Hashable {
    let text: String
    /// The short name shown above the value when labels are on.
    ///
    /// `nil` for groups of digits: a line reading NUM above four digits tells
    /// nobody anything they did not already know, and it costs a line of height
    /// that the whole stack is then set smaller to afford.
    let name: String?
    /// True for the line that is the point of the fit; styles may tint it.
    let isKey: Bool

    static func digits(_ text: String, isKey: Bool = false) -> NotchStackValue {
        NotchStackValue(text: text, name: nil, isKey: isKey)
    }

    static func expiry(_ text: String, isKey: Bool = false) -> NotchStackValue {
        NotchStackValue(text: text, name: "EXP", isKey: isKey)
    }

    static func code(_ text: String, isKey: Bool = false) -> NotchStackValue {
        NotchStackValue(text: text, name: "CVV", isKey: isKey)
    }

    /// This value with its name in front of it, when it has one.
    var labelled: [NotchStackValue] {
        guard let name else { return [self] }
        return [NotchStackValue(text: name, name: nil, isKey: false), self]
    }

    func line(size: CGFloat) -> NotchSliverLine {
        NotchSliverLine(text, size: size, isKey: isKey)
    }
}
