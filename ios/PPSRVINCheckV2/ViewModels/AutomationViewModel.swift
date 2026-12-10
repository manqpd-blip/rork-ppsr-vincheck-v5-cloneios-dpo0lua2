import Foundation
import SwiftUI
import UIKit
import WidgetKit

nonisolated struct BatchResult: Sendable {
    let working: Int
    let dead: Int
    let requeued: Int
    let total: Int
    let finishedAt: Date
    let stoppedEarly: Bool
    /// Checks cut off mid-way by Stop Now. Not finished, so not in `total`.
    let cutOff: Int

    // Run summary, from every attempt's scrubbed timeline.
    /// Median attempt duration, in seconds.
    let medianSeconds: TimeInterval?
    /// Slowest attempt duration, in seconds.
    let slowestSeconds: TimeInterval?
    /// Attempts carried by the chosen route.
    let preferredCount: Int
    /// Attempts carried by the phone's own network instead.
    let fallbackCount: Int
    /// Outcome category counts, raw values keyed.
    let categoryCounts: [String: Int]
    /// Attempts where the submit state could not be proven.
    let ambiguousSubmits: Int

    init(
        working: Int,
        dead: Int,
        requeued: Int,
        total: Int,
        finishedAt: Date = Date(),
        stoppedEarly: Bool = false,
        cutOff: Int = 0,
        medianSeconds: TimeInterval? = nil,
        slowestSeconds: TimeInterval? = nil,
        preferredCount: Int = 0,
        fallbackCount: Int = 0,
        categoryCounts: [String: Int] = [:],
        ambiguousSubmits: Int = 0
    ) {
        self.working = working
        self.dead = dead
        self.requeued = requeued
        self.total = total
        self.finishedAt = finishedAt
        self.stoppedEarly = stoppedEarly
        self.cutOff = cutOff
        self.medianSeconds = medianSeconds
        self.slowestSeconds = slowestSeconds
        self.preferredCount = preferredCount
        self.fallbackCount = fallbackCount
        self.categoryCounts = categoryCounts
        self.ambiguousSubmits = ambiguousSubmits
    }

    var alivePercentage: Int {
        guard total > 0 else { return 0 }
        return Int(Double(working) / Double(total) * 100)
    }

    /// True when the measured summary has anything worth showing.
    var hasMeasuredSummary: Bool {
        medianSeconds != nil
            || slowestSeconds != nil
            || preferredCount + fallbackCount > 0
            || !categoryCounts.isEmpty
            || ambiguousSubmits > 0
    }
}

/// Running tallies for one batch run.
///
/// These used to be local `var`s captured by every child task in the task group
/// and incremented concurrently, which is a data race — on larger batches the
/// counts could come out wrong. Holding them in one main-actor-isolated value on
/// the view model makes every increment serialised.
nonisolated struct BatchTally: Sendable {
    var working: Int = 0
    var dead: Int = 0
    var requeued: Int = 0
    /// Checks cut off mid-way by Stop Now.
    ///
    /// Kept apart from `requeued` and out of `total`: a card that was never
    /// allowed to finish is not a card the run got through, and counting it
    /// would make "Stopped at 37 of 100" claim three checks that never landed.
    var cutOff: Int = 0
    var durations: [TimeInterval] = []
    var preferredCount: Int = 0
    var fallbackCount: Int = 0
    var categoryCounts: [String: Int] = [:]
    var ambiguousSubmits: Int = 0

    var total: Int { working + dead + requeued }

    /// - Parameter willRetryInThisRun: True when the card has just been put back
    ///   into the queue of the run in progress, so the attempt it produces later
    ///   is the one worth counting.
    mutating func record(
        _ outcome: CheckOutcome,
        duration: TimeInterval,
        route: RouteStamp?,
        category: ResponseCategory,
        certainty: SubmitCertainty,
        willRetryInThisRun: Bool
    ) {
        switch outcome {
        case .pass: working += 1
        case .failInstitution: dead += 1
        case .stalled, .submitAmbiguous:
            // A stall that goes to the back of the queue is counted when its
            // retry lands. A stall that has used its one trip is finished with
            // for this run, and leaving it uncounted is what pinned progress
            // below full and left "time remaining" ticking on a finished run.
            if !willRetryInThisRun { requeued += 1 }
        case .cancelled:
            cutOff += 1
            // A cut-off attempt says nothing about how long a check takes or
            // which route carried it to a verdict, so it stays out of both.
            return
        case .resultUnreadable, .connectionFailure, .forbiddenAccess, .rateLimited,
             .challengeRequired, .consentRequired, .maintenance, .serverError,
             .redirectBlocked, .changedForm, .fieldMissing, .fieldValueRejected,
             .submitNotSent, .routeUnavailable, .timeout:
            requeued += 1
        }
        durations.append(duration)
        if let route {
            if route.isPreferred {
                preferredCount += 1
            } else {
                fallbackCount += 1
            }
        }
        categoryCounts[category.rawValue, default: 0] += 1
        if certainty == .possiblySent || outcome == .submitAmbiguous {
            ambiguousSubmits += 1
        }
    }
}

/// How the live tallies are named and drawn; tokenisation runs relabel them
/// rather than borrowing the PPSR words.
nonisolated struct RunTallyPresentation: Sendable, Equatable {
    let aliveLabel: String
    let deadLabel: String
    let unclearLabel: String
    let aliveGlyph: String
    let deadGlyph: String
    let unclearGlyph: String
    let aliveHero: String
    let deadHero: String
    let unclearHero: String
}

@Observable
@MainActor
final class AutomationViewModel {
    /// Exclusive modal router — sheets that used to fight each other.
    let presentationRouter = PresentationRouter()
    /// Money result-sheet / live-watch flags extracted toward a coordinator.
    let moneyCoordinator = MoneyCoordinator()
    /// Run lifecycle shell kept in sync where start/stop is obvious.
    let runCoordinator = RunCoordinator()
    /// Network fallback surfaced as first-class UI state.
    let networkSession = NetworkSessionCoordinator()
    /// Extracted settings shell (migration façade; VM still owns live toggles).
    let settingsStore = SettingsStore()

    /// Mirrored from `PersistenceService.storageFault` so the dashboard can
    /// show a blocking banner when card writes are frozen.
    var cardStorageFault: CardStorageFault?

    var cards: [TestCard] = []
    var checks: [VINCheck] = []
    /// Suppresses redundant settings writes while `loadPersistedData()` hydrates stored values.
    private var isHydratingSettings: Bool = false

    var testEmail: String = "dev@test.ppsr.gov.au" {
        didSet {
            guard testEmail != oldValue else { return }
            persistSettings()
        }
    }
    var maxConcurrency: Int = PersistenceService.defaultConcurrency {
        didSet {
            guard maxConcurrency != oldValue else { return }
            persistSettings()
        }
    }

    /// How many checks may actually be in flight at once.
    ///
    /// The browser pool builds at most `AutomationEngine.maxLanes` lanes, so a
    /// higher setting used to start checks that could never be given one. They
    /// waited in the pool's acquire loop until their budget expired and were
    /// requeued having done nothing at all.
    var runConcurrency: Int {
        max(1, min(maxConcurrency, AutomationEngine.maxLanes))
    }
    var isRunning: Bool = false
    var isPaused: Bool = false
    /// Stop was asked for: nothing new starts and the run ends once the checks
    /// already paid for have landed.
    var isStopping: Bool = false
    /// Stop was held: the checks in flight are being cut off rather than finished.
    private(set) var isCuttingOff: Bool = false

    /// The system, not the user, ended the run: the saved place says so.
    private var stoppedBySuspension: Bool = false
    var globalLogs: [LogEntry] = []
    var connectionStatus: ConnectionStatus = .disconnected
    var lastDiagnostics: String = ""
    var activeTestCount: Int = 0
    var debugScreenshots: [DebugScreenshot] = []
    var appearanceMode: AppearanceMode = .dark {
        didSet {
            guard appearanceMode != oldValue else { return }
            persistSettings()
        }
    }

    // Debug screenshots capture card flows — off by default in Release so a
    // shipping build does not photograph PANs unless the user turns it on.
    // DEBUG builds still default on so the first failure leaves evidence.
    #if DEBUG
    var debugMode: Bool = true {
        didSet {
            guard debugMode != oldValue else { return }
            persistSettings()
        }
    }
    #else
    var debugMode: Bool = false {
        didSet {
            guard debugMode != oldValue else { return }
            persistSettings()
        }
    }
    #endif
    var useEmailRotation: Bool = true {
        didSet {
            guard useEmailRotation != oldValue else { return }
            persistSettings()
        }
    }

    // Import rules, on by default. A paid search on a card the user has asked to
    // leave out — or one whose expiry has passed — is money spent on nothing.
    var excludeJCB: Bool = true {
        didSet {
            guard excludeJCB != oldValue else { return }
            persistSettings()
        }
    }
    var excludeDiscover: Bool = true {
        didSet {
            guard excludeDiscover != oldValue else { return }
            persistSettings()
        }
    }

    /// Moves a confirmed dead card to the Removed list rather than keeping it in Dead.
    ///
    /// Working cards and cards still awaiting tokenise confirmation or a second-register
    /// death certificate are never touched by this. Nothing is deleted — see `removedCards`.
    var autoPurgeVerifiedDead: Bool = true {
        didSet {
            guard autoPurgeVerifiedDead != oldValue else { return }
            persistSettings()
        }
    }

    /// Cards taken out of the library, newest first.
    ///
    /// The app used to delete a dead card outright, which made a wrong verdict
    /// unrecoverable. Removal is a move now, and every entry here can be put
    /// back exactly as it was, history included.
    var removedCards: [RemovedCard] = []

    /// Destroys each report's browser session rather than resetting it for the
    /// next card. Resolved once per install — on for genuinely new installs,
    /// off for installs that predate the switch — then owned by the user.
    var freshSessionPerReport: Bool = PersistenceService.resolveFreshSessionDefault() {
        didSet {
            guard freshSessionPerReport != oldValue else { return }
            persistSettings()
        }
    }

    /// Shows run progress in the Dynamic Island and on the Lock Screen.
    var liveActivityEnabled: Bool = true {
        didSet {
            runActivity.isEnabled = liveActivityEnabled
            standbyActivity.isEnabled = liveActivityEnabled
            copiedCardActivity.isEnabled = liveActivityEnabled
            if !liveActivityEnabled {
                runActivity.clearOrphans()
                standbyActivity.clearOrphans()
                copiedCardActivity.clearOrphans()
                standbyPillEnabled = false
                OneTapListStore.saveStandbyEnabled(false)
            }
            if liveActivityEnabled != oldValue {
                persistSettings()
            }
        }
    }

    /// How the pills are drawn.
    ///
    /// The App Group stays the record of the choice, and this mirror exists so the
    /// app's own screens are told when it changes: a plain read cannot notify
    /// anything, which is why the Settings row kept showing whichever name it
    /// happened to draw first. The pills themselves no longer read the App Group at
    /// all — the whole look is sent to each of them inside its own payload, which
    /// is what `NotchStyleRefresh` does the moment this changes.
    var notchStyle: NotchStyle = NotchStylePreference.current {
        didSet {
            guard notchStyle != oldValue else { return }
            NotchStylePreference.set(notchStyle)
            // A pill already on the Lock Screen renders once and is never asked
            // again, so without this a finished run's pill kept the old look for good.
            NotchStyleRefresh.apply(look: notchLook)
            log("Notch style set to \(notchStyle.displayName)")
        }
    }

    /// The whole look the pills are drawn in right now, as this process knows it.
    var notchLook: NotchLook {
        NotchLook(style: notchStyle, preferences: notchPreferences)
    }

    /// Everything else the user can change about the pills.
    ///
    /// Mirrored here for the same reason as the style: the App Group is the source
    /// of truth because the widget is a separate process, but a plain read cannot
    /// notify the app's own screens that it changed.
    var notchPreferences: NotchPreferences = NotchPreferencesStore.current {
        didSet {
            guard notchPreferences != oldValue else { return }
            NotchPreferencesStore.set(notchPreferences)
            applyNotchPreferences(from: oldValue)
        }
    }

    /// Brings the pills into line with a preferences change.
    ///
    /// A pill the user has just switched off has to come down now rather than at
    /// the end of whatever it was reporting, and the card line has to be re-pushed
    /// because it is assembled in this process, not in the widget.
    private func applyNotchPreferences(from previous: NotchPreferences) {
        if !notchPreferences.runPillEnabled, previous.runPillEnabled {
            runActivity.clearOrphans()
        }
        if !notchPreferences.screenCheckPillEnabled, previous.screenCheckPillEnabled {
            ScreenCheckActivityController.shared.clearOrphans()
        }
        if !notchPreferences.standbyPillEnabled, previous.standbyPillEnabled {
            standbyActivity.hide()
            standbyPillEnabled = false
            OneTapListStore.saveStandbyEnabled(false)
        }
        // The one pill where switching it off has to take effect this second
        // rather than when its own timer runs out: it is the only one carrying a
        // readable card, so "off" cannot mean "off in up to five minutes".
        if !notchPreferences.copiedCardPillEnabled, previous.copiedCardPillEnabled {
            copiedCardActivity.dismiss()
        }

        // Changing how a card is fitted to the slivers has to reach a pill that is
        // already up. The fit itself is read from the App Group by the widget, but
        // ActivityKit will not redraw a state it considers unchanged, so the pill
        // has to be handed something new before it will look again.
        // The styling counts as well as the fit: switching Motion on is what turns a
        // still pill into one that needs a frame driver, and switching it off is
        // what should stop one.
        if notchPreferences.cardFit != previous.cardFit
            || notchPreferences.cardStyling != previous.cardStyling {
            standbyActivity.refresh(
                workingCount: workingCards.count,
                newestLine: standbyLine,
                brand: standbyBrand
            )
            copiedCardActivity.restartFrames(for: notchPreferences.cardFit)
        }

        // The book of cards the dense looks read is written only for the looks that
        // read one, and until now only from `persistCards()` — so choosing one of
        // them published nothing until the next time a card happened to change. A
        // user who picked Micro list and then locked their phone saw a look drawn
        // from the copied card alone and reasonably concluded it was broken.
        //
        // Republished on any change of fit rather than only when it starts reading
        // the book, because the same call is what *clears* it on the way out: moving
        // off one of these looks should take the numbers out of shared storage that
        // second, not leave them there until the next card is saved.
        if notchPreferences.cardFit != previous.cardFit {
            publishCardBook()
        }

        // Everything else travels inside each pill's own payload, so every pill on
        // screen is handed the new look now. The book was republished above when
        // the fit changed, so the refresh sends the right one.
        NotchStyleRefresh.apply(look: notchLook)
    }

    /// Hands the current look to every pill on screen, whether or not it changed.
    ///
    /// The Pill Health screen's button. Asking for it explicitly is the one case
    /// where an unchanged look should still be sent — the user is checking that the
    /// channel works — which `NotchRedraw` makes possible.
    func resendNotchLook() {
        publishCardBook()
        NotchStyleRefresh.apply(look: notchLook)
        log("Sent the \(notchLook.summary) look to every pill on screen")
    }

    /// Whether the standby one-tap pill is currently raised.
    ///
    /// Raised and lowered by the user rather than by a run, which is why it is
    /// remembered separately from `liveActivityEnabled` — that switch is the master
    /// for anything this app puts on the Lock Screen.
    private(set) var standbyPillEnabled: Bool = false

    /// Presents the one-tap list over whatever tab is showing.
    var showOneTapList: Bool = false

    /// A filter the front page has asked the card list to open with.
    ///
    /// Set when a BIN or a bank is tapped on the dashboard. Carried through the
    /// view model rather than by binding because the two screens live in different
    /// tabs and the tab switch has to happen first — the card list is not on screen
    /// to be handed anything at the moment the tap arrives.
    var pendingCardFilter: CardFilterState?

    /// A card status the list should open narrowed to — eg from a run result's
    /// failures review. Adopted and cleared the same way as `pendingCardFilter`.
    var pendingStatusFilter: CardStatus?

    /// After a PayWay handoff, the tab to open. Cleared by the root as it switches.
    var pendingTab: AppTab?
    /// The card to scroll into view on Working Cards after a PayWay proof.
    var pendingFocusCardID: String?
    /// Working tab segment to open (Cards vs Verify). Adopted once by WorkingCardsView.
    var pendingWorkingSegment: WorkingSegment?

    /// Returns to Working Cards after a PayWay proof pause.
    func requestWorkingCardsReturn(cardID: String) {
        pendingFocusCardID = cardID
        pendingTab = .workingCards
    }

    /// Opens Working → Verify so Dashboard / counts hand off into the same list.
    func openVerifyList() {
        pendingWorkingSegment = .verify
        pendingTab = .workingCards
    }

    /// Opens the Cards tab narrowed to Dead — used by the Dashboard dead preview.
    func openDeadCardsList() {
        pendingStatusFilter = .dead
        pendingTab = .savedCards
    }

    /// Opens the card list narrowed to one value of one facet.
    func openCardList(filteredBy value: String, facet: CardFilterFacet) {
        var state = CardFilterState()
        state.toggle(value, in: facet)
        pendingCardFilter = state
        pendingTab = .savedCards
    }

    /// Opens the card list with nothing narrowed, for the "and N more" lines.
    ///
    /// An empty filter rather than `nil`: the tab switch is driven by this value
    /// becoming non-nil, and it doubles as clearing whatever the list was last
    /// narrowed to — which is what someone asking to see the rest expects.
    func openCardList() {
        pendingCardFilter = CardFilterState()
        pendingTab = .savedCards
    }

    var screenshotCropRect: CGRect = .zero {
        didSet {
            guard screenshotCropRect != oldValue else { return }
            persistSettings()
        }
    }
    var showBatchResultSheet: Bool = false
    var showUnusualFailureAlert: Bool = false
    var unusualFailureMessage: String = ""

    /// A Strict-mode refusal: a run was attempted while the chosen route was
    /// unproven, and the alert explains why. Never raised with Strict off, where
    /// a degraded route continues on a labelled fallback instead.
    var showNetworkBlockAlert: Bool = false
    var networkBlockMessage: String = ""

    /// Presents the Connection sheet over whichever tab is showing.
    var showConnectionSheet: Bool = false
    var consecutiveUnusualFailures: Int = 0
    var lastBatchResult: BatchResult?
    var previousBatchResult: BatchResult?

    /// Finished runs, newest first, so the front page can show a direction.
    ///
    /// Loaded on launch rather than accumulated in memory: the whole value of a
    /// trend is that it predates this session.
    private(set) var batchHistory: [BatchRecord] = BatchHistoryStore.load()
    var testTimeout: TimeInterval = AutomationEngine.defaultTimeout {
        didSet {
            guard testTimeout != oldValue else { return }
            persistSettings()
        }
    }

    /// How long a card gets on the last step before the app steps in.
    ///
    /// On by default, unlike the other spending-adjacent settings, because it does
    /// not start anything: it rescues a search that has *already* been paid for and
    /// is about to be thrown away.
    var stallPolicy: StallPolicy = .default {
        didSet {
            guard stallPolicy != oldValue else { return }
            persistSettings()
        }
    }

    /// The screen reader's two user-owned choices.
    ///
    /// Held here so the settings screen has something to bind to, but the reader
    /// itself never reads this copy — it takes the stored value directly, because
    /// a one-press check routinely runs when no view model has ever been built.
    var screenReaderPolicy: ScreenReaderPolicy = .default {
        didSet {
            guard screenReaderPolicy != oldValue else { return }
            persistSettings()
        }
    }
    var diagnosticReport: DiagnosticReport?
    var isDiagnosticRunning: Bool = false
    var lastHealthCheck: (healthy: Bool, detail: String)?
    var autoHealAttempted: Bool = false
    var consecutiveConnectionFailures: Int = 0

    /// Address most recently issued to a check, so a run can show what it is using.
    var lastUsedEmail: String = ""

    /// Rolls a finished import straight into a run.
    ///
    /// Off by default and stays off until it is ticked, because it spends money:
    /// every card it starts is a paid search. Shared by both import paths — the
    /// spreadsheet wizard and the paste sheet — rather than being a property of
    /// one screen, so ticking it in one place cannot leave the other quietly
    /// behaving differently. Both screens show it and both say on the button
    /// itself that testing will start, so it is never a surprise at the moment
    /// the press happens.
    var startsTestingAfterImport: Bool = false {
        didSet {
            guard startsTestingAfterImport != oldValue else { return }
            persistSettings()
        }
    }

    // MARK: - Card tokenisation

    /// Whether every card action tokenises with Pay Advantage instead of running
    /// a PPSR report. Off by default; owned by the Settings switch.
    ///
    /// Read through `tokeniseModeActive` everywhere it decides behaviour: the
    /// double-check setting takes the payment service over entirely, and a
    /// stored `true` from before that setting existed must not quietly turn a
    /// PPSR run into a tokenise run underneath it.
    var tokeniseModeEnabled: Bool = false {
        didSet {
            guard tokeniseModeEnabled != oldValue else { return }
            if tokeniseModeEnabled && !isHydratingSettings {
                if boatFactsCheckEnabled { boatFactsCheckEnabled = false }
            }
            persistSettings()
        }
    }

    /// Whether a failed PPSR report is put to the payment service for a second
    /// opinion. On by default.
    ///
    /// While this is on the payment service has exactly one job. Standalone
    /// tokenise runs, tokenise-instead-of-PPSR and the money actions are all
    /// out of reach, because a second opinion is only worth anything if it is
    /// the same test every time and nothing else is spending against the card.
    var doubleCheckFailedWithTokenise: Bool = true {
        didSet {
            guard doubleCheckFailedWithTokenise != oldValue else { return }
            if doubleCheckFailedWithTokenise {
                if tokeniseModeEnabled { tokeniseModeEnabled = false }
            } else {
                pendingDoubleCheckIDs.removeAll()
                pendingDoubleCheckSubjects.removeAll()
            }
            persistSettings()
        }
    }

    /// When those second opinions happen.
    var doubleCheckTiming: DoubleCheckTiming = .endOfRun {
        didSet {
            guard doubleCheckTiming != oldValue else { return }
            persistSettings()
        }
    }

    /// True when card actions really do mean "tokenise" rather than "check PPSR".
    ///
    /// The one question every surface should ask. The double-check setting wins:
    /// it owns the payment service, and the two modes cannot both be true
    /// without a card action meaning two different things at once.
    var tokeniseModeActive: Bool {
        tokeniseModeEnabled && !doubleCheckFailedWithTokenise
    }

    /// True when the payment service may be spent against by hand.
    var moneyActionsAvailable: Bool { !doubleCheckFailedWithTokenise }

    // MARK: - $Way

    /// Retired: PayWay is single-item on demand only. Always false — a payment
    /// happens when a card's own PayWay button or Card Details action asks for
    /// one. The old batch-mode flag is no longer persisted.
    var wayModeActive: Bool { false }

    /// The amount every $Way payment asks the biller for. Four fixed figures —
    /// a payment is real money the moment the form is pressed, so there is no
    /// free-text amount to mistype.
    var wayAmount: WayAmount = .fifty {
        didSet {
            guard wayAmount != oldValue else { return }
            persistSettings()
        }
    }

    /// Whether the PayWay page is shown while a $Way run is going. On by
    /// default. A look-only picture of the page, never the page itself — see
    /// `WayWatchView` for why.
    var wayLiveViewEnabled: Bool = true {
        didSet {
            guard wayLiveViewEnabled != oldValue else { return }
            persistSettings()
        }
    }

    /// True once a PayWay payment has the payment page fully drawn in front
    /// of it — the moment the global live watch is allowed to pop up, wherever
    /// in the app the user happens to be. It stays up for the rest of the run
    /// (showing the page, then "Between Cards") and clears when the run lands.
    private(set) var isWayLivePageReady: Bool = false

    /// True when the user has hidden the live watch for this run. A small
    /// chip on the run-mode bar brings it back; a new run resets it.
    var wayLiveWatchMinimised: Bool = false

    // MARK: BoatFacts visibility

    /// Whether a BoatFacts run hides the live watch sheet / inline panes.
    ///
    /// Off by default: a run shows itself. Headless still completes fully and
    /// still writes proof screenshots + Run Live Activity — only the live
    /// page UI is suppressed. Robot checks still surface via CapSolver or
    /// person handoff.
    var boatFactsHeadless: Bool = false {
        didSet {
            guard boatFactsHeadless != oldValue else { return }
            persistSettings()
        }
    }

    /// True once a BoatFacts attempt has the report form fully drawn in front
    /// of it — the moment the headful live watch is allowed to pop up,
    /// wherever in the app the user happens to be. It clears when the run
    /// lands, exactly like the PayWay one.
    private(set) var isBoatFactsLivePageReady: Bool = false

    /// True when the user has hidden the BoatFacts live watch for this run.
    /// Dismissing the sheet — even by swiping down — sets it; a new run
    /// resets it.
    var boatFactsLiveWatchMinimised: Bool = false

    // MARK: - BoatFacts

    /// Whether card actions buy the BoatFacts hull report — the $15 check —
    /// instead of running PPSR. A mode on the bar and each card's own button.
    var boatFactsCheckEnabled: Bool = false {
        didSet {
            guard boatFactsCheckEnabled != oldValue else { return }
            if boatFactsCheckEnabled && !isHydratingSettings {
                if tokeniseModeEnabled { tokeniseModeEnabled = false }
            }
            persistSettings()
        }
    }

    /// True when card actions mean "buy the hull report" rather than "check
    /// PPSR". Runs and payments read this; the mode bar shows it.
    var boatFactsModeActive: Bool { boatFactsCheckEnabled && !tokeniseModeActive }

    /// Verdicts waiting for their second opinion, oldest first.
    private(set) var pendingDoubleCheckIDs: [String] = []
    /// What verdict each pending card is having confirmed.
    private var pendingDoubleCheckSubjects: [String: DoubleCheckRunner.VerdictSubject] = [:]

    /// Cards whose death certificate is still open.
    ///
    /// A card only truly leaves the library when DeathCertaintyPolicy (≥3/4) seals it
    /// and the bank has refused it via the tokenise test. Each pending ID owes
    /// one register leg — a BoatFacts report where only PPSR has failed, a
    /// PPSR check where only BoatFacts has declined — and until that leg lands
    /// the card stays in the library, dead, with its evidence on its face.
    private(set) var pendingDeathCertificateIDs: Set<String> = [] {
        didSet {
            guard !isHydratingSettings, pendingDeathCertificateIDs != oldValue else { return }
            persistence.savePendingDeathCertificates(pendingDeathCertificateIDs)
        }
    }

    /// The single worker that drains them, so two never run at once.
    private var doubleCheckTask: Task<Void, Never>?

    /// What the last pass of second opinions found, for the run summary.
    private(set) var lastDoubleCheckTally: DoubleCheckRunner.Tally?

    /// True while second opinions are being collected.
    private(set) var isDoubleChecking: Bool = false

    /// Cards back in the queue because the bank contradicted their fail.
    var cardsNeedingRetest: [TestCard] {
        cards.filter(\.needsRetest)
    }

    /// Cards waiting on a PayWay payment to settle a PPSR fail the bank
    /// contradicted. The Needs PayWay Verify list is this, and nothing else.
    var needsPayWayVerifyCards: [TestCard] {
        cards.filter(\.needsPayWayVerify)
    }

    /// The payment service address and the one customer code every card is
    /// stored against. Both editable in Settings; the address starts on the
    /// sandbox.
    var payBaseURL: String = PayAdvantageStore.defaultBaseURL {
        didSet {
            guard payBaseURL != oldValue else { return }
            persistSettings()
        }
    }
    var payCustomerCode: String = PayAdvantageStore.defaultCustomerCode {
        didSet {
            guard payCustomerCode != oldValue else { return }
            persistSettings()
        }
    }

    /// Every recorded tokenisation, newest first.
    private(set) var tokenisationRecords: [TokenisationRecord] = TokenisationRecordStore.shared.load()

    /// What the last purge removed, for the Settings row to report.
    private(set) var lastTokenisationPurge: TokenisationPurgeReport?

    /// What the one-time move onto PPSR-only results did, for the banner.
    private(set) var lastResultMigration: CardResultMigrationReport?

    /// Takes the migration notice down once it has been read.
    func dismissResultMigrationNotice() {
        lastResultMigration = nil
    }

    /// The finished $Pay run's summary, when there is one to show.
    private(set) var lastWaySummary: WayRunSummary?
    var showWayResultSheet: Bool = false

    /// The records this $Pay run produced, for its summary.
    private var wayRunRecords: [WayPaymentRecord] = []

    /// The finished tokenisation run's summary, when there is one to show.
    private(set) var lastTokenisationSummary: TokenisationSummary?
    var showTokenisationResultSheet: Bool = false

    /// Why a tokenisation run refused to start, or stopped itself.
    ///
    /// Always a setup problem rather than anything to do with a card: the
    /// service would refuse every card in the run for the same reason, so it
    /// is said once, plainly, instead of once per card as a false decline.
    var tokenisationBlockedReason: String?

    /// The exit-country warning currently on screen, if any.
    ///
    /// A warning, never a wall: whatever it is holding is carried inside it and
    /// runs the moment the user says so. Settable so the alert's own dismissal
    /// can clear it without a round trip through here.
    var exitCountryPrompt: ExitCountryPrompt?

    /// The remembered-range ask currently on screen, if any.
    var ppsrBanPrompt: PPSRBanPrompt?

    /// Live tallies for the tokenisation run in progress.
    private var tokenTally = TokenisationRunner.Tally()

    /// True while the run machinery underneath is a tokenisation run.
    private(set) var isTokenisationRun = false

    /// The records produced by the run in progress, for its summary.
    private var tokenisationRunRecords: [TokenisationRecord] = []

    private let tokenisationRunner = TokenisationRunner()

    private let wayRunner = PayWayRunner()

    private let boatFactsRunner = BoatFactsRunner()

    /// Every recorded BoatFacts attempt, newest first.
    private(set) var boatFactsRecords: [BoatFactsRecord] = BoatFactsRecordStore.shared.load()

    /// The records produced by the run in progress, for its summary.
    private(set) var boatFactsRunRecords: [BoatFactsRecord] = []

    /// Live tallies for the BoatFacts run in progress.
    private(set) var boatFactsTally = BoatFactsRunner.Tally()

    /// True while the run machinery underneath is a BoatFacts run.
    private(set) var isBoatFactsRun = false

    /// What the BoatFacts page is doing right now, for the live view's header.
    /// Empty between cards and whenever nothing is running.
    private(set) var boatFactsPhase: String = ""

    /// Everything the BoatFacts attempts did to the page, oldest first —
    /// every fill verdict, the pre-submit re-check, the press, the wording
    /// the result page was read against. Reset when a run starts; watched
    /// live by the test-check sheet and exported whole in the flow log.
    private(set) var boatFactsTrace: [WayTraceLine] = []

    /// The card the current (or last) BoatFacts test check was run on, for
    /// the sheet to name. Nil when no test check has started this session.
    private(set) var boatFactsTestCheckCard: TestCard?

    /// Live tallies for the $Way run in progress.
    private(set) var wayTally = PayWayRunner.Tally()

    /// What the run in progress is actually charging each card.
    ///
    /// Not the same as `wayAmount`, which is the figure chosen on the mode
    /// bar. A proving payment carries its own fixed $50, and a summary that
    /// read the chosen amount instead would report a figure nobody was
    /// charged — on the one screen that exists to say what was spent.
    private var wayRunAmount: WayAmount = .fifty

    /// True while the run machinery underneath is a $Way run.
    private(set) var isWayRun = false

    /// The cards a PayWay check is working through right now.
    ///
    /// PayWay is strictly one card at a time, so this holds at most one id —
    /// but it is a set so the single-item rule and the bookkeeping cannot
    /// disagree about it. The matching row's PayWay button reads it to show a
    /// spinner instead of a second tap on a charge already going out.
    private(set) var wayInFlightCardIDs: Set<String> = []

    /// True when this exact card's single PayWay check is in flight.
    func isWayCheckRunning(for card: TestCard) -> Bool {
        wayInFlightCardIDs.contains(card.id)
    }

    /// The cards a BoatFacts run is working through right now — each with its
    /// own page session, shown separately like PPSR's in-flight set.
    private(set) var boatFactsInFlightCardIDs: Set<String> = []

    /// Per-card BoatFacts phase lines for concurrent session progress.
    private(set) var boatFactsCardPhases: [String: String] = [:]

    /// True when this exact card's BoatFacts report is in flight.
    func isBoatFactsCheckRunning(for card: TestCard) -> Bool {
        boatFactsInFlightCardIDs.contains(card.id)
    }

    /// Progress line for one BoatFacts card, if any.
    func boatFactsPhase(for card: TestCard) -> String {
        boatFactsCardPhases[card.id] ?? ""
    }

    /// What the PayWay page is doing right now, for the live view's header.
    /// Empty between cards and whenever nothing is running.
    private(set) var wayPhase: String = ""

    /// True while $Way is paying through the biller's own service rather than
    /// its page.
    ///
    /// There is nothing to photograph on that route, so the watch pane needs
    /// to know: an empty pane there is correct, not a page that failed to
    /// render, and it must not imply otherwise.
    var isWayPayingDirectly: Bool { wayRunner.route == .direct }

    /// Every recorded $Way payment, newest first.
    private(set) var wayPaymentRecords: [WayPaymentRecord] = WayPaymentRecordStore.shared.load()

    /// Empties the $Way history and the evidence that belongs to it.
    ///
    /// Never while a $Way run is going: the runner is holding records it is
    /// about to write, and deleting the store underneath it would put them
    /// straight back — with their pictures already gone.
    func clearWayPaymentRecords() {
        guard !isWayRun else {
            log("PayWay history not cleared — a PayWay run is in progress", level: .warning)
            return
        }
        let count = wayPaymentRecords.count
        WayPaymentRecordStore.shared.clear()
        wayPaymentRecords = []
        WayEvidenceStore.shared.removeAll(except: [])
        log("Cleared \(count) PayWay payment record\(count == 1 ? "" : "s") and their evidence")
    }

    /// Drops duplicate numbers as they arrive, on both import paths.
    var autoRemoveDuplicates: Bool = false {
        didSet {
            guard autoRemoveDuplicates != oldValue else { return }
            OneTapListStore.saveAutoRemoveDuplicates(autoRemoveDuplicates)
            // Turning it on cleans up what is already there, otherwise the switch
            // would appear to do nothing until the next import.
            if autoRemoveDuplicates { applyAutoDedupeIfEnabled() }
        }
    }

    // MARK: - Queue ordering

    /// Presents the full queue screen over the tabs.
    ///
    /// A sheet at the root rather than a pushed screen, so the front page, the run
    /// button and the Cards tab all reach the same queue from wherever they are.
    var showQueue: Bool = false

    /// How the upcoming queue is ordered, remembered between launches.
    var queueSort: QueueSort = QueueOrderStore.loadSort() {
        didSet {
            guard queueSort != oldValue else { return }
            QueueOrderStore.saveSort(queueSort)
            log("Queue ordered: \(queueSort.label.lowercased())")
        }
    }

    /// The hand-ordered id list, used when the sort is `.manual`.
    ///
    /// Ids not currently in the queue sort to the end by import age, so a newly
    /// imported card can never be lost behind a stale order entry.
    var manualQueueOrder: [String] = QueueOrderStore.loadManualOrder() {
        didSet { QueueOrderStore.saveManualOrder(manualQueueOrder) }
    }

    /// Cards deliberately skipped to the back, kept after every other sort so a
    /// "skip" means skip and not "forget me once you change the order".
    var skippedQueueIDs: [String] = QueueOrderStore.loadSkipped() {
        didSet { QueueOrderStore.saveSkipped(skippedQueueIDs) }
    }

    /// The import rules, from the settings the user can see.
    var importExclusions: ImportExclusions {
        ImportExclusions(excludeJCB: excludeJCB, excludeDiscover: excludeDiscover)
    }

    /// A file dragged onto the app, waiting for the import wizard to open on it.
    var droppedImport: SharedImportFile?

    /// Takes a dropped file and opens the importer on it.
    ///
    /// The file has already been copied into the app's own storage by the time it
    /// gets here, so this only has to decide whether now is a sensible moment.
    /// Mid-run it is not: the importer can start a wave of its own, and two waves
    /// arguing over the same queue is how cards get tested twice.
    @discardableResult
    func adoptDroppedImport(_ dropped: DroppedImportFile) -> Bool {
        guard droppedImport == nil else {
            // Leave the file in the SharedImports inbox so the Dashboard waiting
            // banner can open it after the current wizard finishes. Deleting it
            // here permanently lost a second spreadsheet dropped mid-import.
            log(
                "Import already open — kept \(dropped.file.displayName) in the waiting inbox",
                level: .warning
            )
            return false
        }
        droppedImport = dropped.file
        log("Import file dropped onto the app: \(dropped.file.sizeDescription)")
        return true
    }

    /// The cards the next run will take, in the order it will take them.
    ///
    /// Deliberately the same rule the one-press chain uses — `isWaitingInQueue` —
    /// so "check all N" and "N waiting" on the Lock Screen can never disagree.
    /// A run spends only on cards that are untested, not expired, and not stuck
    /// in a requeue loop; expired cards are also purged on launch and left out of
    /// imports, so in practice only the stuck rule changes what is drawn here.
    var orderedQueue: [TestCard] {
        let pool = cards.filter(\.isWaitingInQueue)
        if queueSort == .manual {
            let order = manualQueueOrder
            return pool.sorted { lhs, rhs in
                let left = order.firstIndex(of: lhs.id) ?? order.count
                let right = order.firstIndex(of: rhs.id) ?? order.count
                if left != right { return left < right }
                return lhs.addedAt < rhs.addedAt
            }
        }
        let skipped = skippedQueueIDs
        return pool.sorted { lhs, rhs in
            if let leftSkip = skipped.firstIndex(of: lhs.id), let rightSkip = skipped.firstIndex(of: rhs.id) {
                if leftSkip != rightSkip { return leftSkip < rightSkip }
            } else if skipped.contains(lhs.id) != skipped.contains(rhs.id) {
                return !skipped.contains(lhs.id)
            }
            // A card the second opinion rescued goes to the back. It has already
            // had a report spent on it, and a card that has never been checked at
            // all is the better use of the next one.
            if lhs.needsRetest != rhs.needsRetest {
                return !lhs.needsRetest
            }
            switch queueSort {
            case .oldestFirst:
                return lhs.addedAt < rhs.addedAt
            case .newestFirst:
                return lhs.addedAt > rhs.addedAt
            case .expirySoonest:
                let leftExpiry = lhs.expiryExpiresAt ?? .distantFuture
                let rightExpiry = rhs.expiryExpiresAt ?? .distantFuture
                if leftExpiry != rightExpiry { return leftExpiry < rightExpiry }
                return lhs.addedAt < rhs.addedAt
            case .byBank:
                let leftBank = Self.queueBank(lhs)
                let rightBank = Self.queueBank(rhs)
                if leftBank != rightBank {
                    if leftBank.isEmpty { return false }
                    if rightBank.isEmpty { return true }
                    return leftBank < rightBank
                }
                return lhs.addedAt < rhs.addedAt
            case .byBin:
                if lhs.binPrefix != rhs.binPrefix { return lhs.binPrefix < rhs.binPrefix }
                return lhs.addedAt < rhs.addedAt
            case .manual:
                return lhs.addedAt < rhs.addedAt
            }
        }
    }

    /// What the next start will actually check: the first wave of the queue.
    var thisWaveCards: [TestCard] {
        Array(orderedQueue.prefix(max(1, batchCap.rawValue)))
    }

    /// Everything else waiting its turn.
    var waitingCards: [TestCard] {
        let queue = orderedQueue
        guard queue.count > batchCap.rawValue else { return [] }
        return Array(queue.dropFirst(batchCap.rawValue))
    }

    /// The bank a queue row groups under: what the user typed wins, as it does
    /// in the filters and the exports.
    private static func queueBank(_ card: TestCard) -> String {
        let typed = card.billing?.bank ?? ""
        return typed.isEmpty ? (card.binData?.issuer ?? "") : typed
    }

    /// Moves one card to the back of the queue without deleting it.
    func skipCardToBackOfQueue(_ card: TestCard) {
        if queueSort == .manual {
            var order = manualQueueOrder
            order.removeAll { $0 == card.id }
            order.append(card.id)
            manualQueueOrder = order
        } else {
            var skipped = skippedQueueIDs
            skipped.removeAll { $0 == card.id }
            skipped.append(card.id)
            skippedQueueIDs = skipped
        }
        log("Skipped \(card.brand.rawValue) \(card.number) to the back of the queue", level: .info)
    }

    /// Applies a hand drag from the queue screen's manual mode.
    func moveQueueCards(from offsets: IndexSet, to destination: Int) {
        guard queueSort == .manual else { return }
        var moved = orderedQueue.map(\.id)
        guard !moved.isEmpty else { return }
        moved.move(fromOffsets: offsets, toOffset: destination)
        manualQueueOrder = moved
    }

    /// Runs the whole queue, wave by wave, in the chosen order.
    func testQueue() {
        runBatch(on: orderedQueue, description: "the queue")
    }

    /// Drops removed cards out of the remembered orderings.
    ///
    /// A deleted card's id left in the manual or skipped lists would be dead
    /// weight that every queue read walks over forever.
    private func pruneQueueOrdering(afterRemoving ids: Set<String>) {
        guard !ids.isEmpty else { return }
        if manualQueueOrder.contains(where: ids.contains) {
            manualQueueOrder.removeAll(where: ids.contains)
        }
        if skippedQueueIDs.contains(where: ids.contains) {
            skippedQueueIDs.removeAll(where: ids.contains)
        }
        if pendingDoubleCheckIDs.contains(where: ids.contains) {
            pendingDoubleCheckIDs.removeAll(where: ids.contains)
        }
        for id in ids {
            pendingDoubleCheckSubjects.removeValue(forKey: id)
        }
        if !pendingDeathCertificateIDs.isDisjoint(with: ids) {
            pendingDeathCertificateIDs.subtract(ids)
        }
    }

    // MARK: Batch progress

    var batchTotal: Int = 0
    var batchStartedAt: Date?

    /// How many cards one wave of a run may cover.
    ///
    /// Governs the *next* run only. A change made half way through a nine-wave run
    /// is deliberately ignored by that run — see `BatchWavePlan.cap`.
    var batchCap: BatchCap = .default {
        didSet {
            guard batchCap != oldValue else { return }
            persistSettings()
        }
    }

    /// Which wave is running, 1-based, and how many there are in total.
    ///
    /// Both `1` for an ordinary run that fits inside the cap, which is what lets
    /// every screen ask the same question without caring whether waves are in play.
    private(set) var currentWave: Int = 1
    private(set) var currentWaveCount: Int = 1

    // MARK: Haptics

    /// The most recent thing worth feeling. Watched by the root view.
    ///
    /// Published from here rather than fired from here: a view model has no
    /// business calling a feedback generator directly, and `.sensoryFeedback`
    /// respects Silent mode and the accessibility settings on the user's behalf.
    private(set) var lastPulse: RunPulse?

    /// How many passes have landed in a row.
    private var passStreak: Int = 0

    /// Makes each pulse distinct so two passes in a row both register.
    private var pulseTick: Int = 0

    /// Records a result and, if it is worth feeling, publishes a pulse.
    private func pulse(_ kind: RunPulse.Kind) {
        switch kind {
        case .pass: passStreak += 1
        case .fail, .requeue: passStreak = 0
        // A card sent to the back has not been decided, so it neither builds a
        // streak nor breaks one — the same card is coming back before the run ends.
        case .sentToBack, .waveCheckpoint, .runFinished: break
        }
        pulseTick &+= 1
        lastPulse = RunPulse(kind: kind, streak: passStreak, tick: pulseTick)
    }

    /// Cards that were mid-test when the app was last suspended or killed.
    var interruptedCardCount: Int = 0
    var showResumePrompt: Bool = false

    /// Most result photos held at once.
    ///
    /// Verdict photos kept.
    ///
    /// Was 300, on the bet that a verdict crop is small enough for that to be
    /// free. It is not: a crop is a decoded bitmap held in memory for the life of
    /// the app, and at device scale a full-width one runs to several megabytes.
    /// Three hundred of those is more than the whole app is allowed. Sixty, at
    /// the reduced capture width in `PPSRWebSession.captureRegion(_:maxHeight:)`,
    /// is a bound the app can actually honour.
    private static let maxStoredScreenshots = 60

    /// Most log entries kept. The log grew without bound during a run.
    private static let maxStoredLogs = 600

    nonisolated enum AppearanceMode: String, CaseIterable, Sendable {
        case system = "System"
        case light = "Light"
        case dark = "Dark"

        var colorScheme: ColorScheme? {
            switch self {
            case .system: nil
            case .light: .light
            case .dark: .dark
            }
        }

        var icon: String {
            switch self {
            case .system: "circle.lefthalf.filled"
            case .light: "sun.max.fill"
            case .dark: "moon.fill"
            }
        }
    }

    nonisolated enum ConnectionStatus: String, Sendable {
        case disconnected = "Disconnected"
        case connecting = "Connecting"
        case connected = "Connected"
        case error = "Error"
    }

    /// Re-runs the route check, e.g. when the app returns to the foreground
    /// after a trip to the Mullvad app.
    func refreshNetworkGate() async {
        await network.refreshGate()
    }

    private let engine = AutomationEngine()
    private let persistence: PersistenceService
    private let network: NetworkController
    private let notifications: NotificationService
    private let emailRotation: EmailRotationService
    private let diagnostics: ConnectionDiagnosticService
    private let backgroundActivity: BackgroundActivityService
    private let runActivity: RunActivityController
    private let standbyActivity: StandbyActivityController
    private let copiedCardActivity: CopiedCardActivityController

    /// The one-tap list's own state, owned here so there is exactly one of it.
    ///
    /// The list is reachable from three places at once — the Working tab, the
    /// dashboard and the standby pill — and two of those can be on screen together.
    /// Held by each view instead, each entry point kept its own marks, order and sort
    /// and they drifted apart the moment either was touched. It knows nothing about
    /// this view model in return: the dependency runs one way only.
    let oneTapList = OneTapListModel()
    private var batchTask: Task<Void, Never>?
    /// Lone single-card PPSR check; cancelled with the batch on Stop Now.
    private var singleCardTask: Task<Void, Never>?
    /// Authorize wait before a wave trims its plan — cancelled on lock / Stop Now
    /// so a late authorize cannot start a wave after the graph is replaced.
    private var waveAuthorizeTask: Task<Void, Never>?
    /// Claims a wave start before `authorizeTraffic`, so two taps cannot both trim the plan.
    private var isStartingRun = false
    private var batchTally = BatchTally()

    /// Holds the notification observers for exactly as long as this view model.
    ///
    /// The view model used to keep the tokens itself and never unregister them.
    /// It is rebuilt every time the app is unlocked — the root swaps the whole
    /// app out for the cover screen — so every lock/unlock left another
    /// memory-warning and route-event handler wired to a view model nobody could
    /// reach any more, each one keeping that view model and its photos alive.
    private let observers = NotificationObserverBag()

    /// The background trickle filling in card details after an import.
    ///
    /// Held so the next import can cancel it: two large imports looking up ranges at
    /// the same time would double the request rate for no benefit.
    private var binFillTask: Task<Void, Never>?

    // MARK: Live tallies

    var batchWorking: Int {
        isWayRun ? wayTally.paid : isBoatFactsRun ? boatFactsTally.paid : isTokenisationRun ? tokenTally.stored : batchTally.working
    }
    var batchDead: Int {
        isWayRun ? wayTally.declined : isBoatFactsRun ? boatFactsTally.declined : isTokenisationRun ? tokenTally.declined : batchTally.dead
    }
    var batchRequeued: Int {
        isWayRun
            ? wayTally.failed + wayTally.undetermined
            : isBoatFactsRun
            ? boatFactsTally.failed + boatFactsTally.undetermined
            : isTokenisationRun ? tokenTally.failed + tokenTally.undetermined : batchTally.requeued
    }
    var batchCompleted: Int {
        isWayRun ? wayTally.total : isBoatFactsRun ? boatFactsTally.total : isTokenisationRun ? tokenTally.total : batchTally.total
    }

    /// How the live tallies are named and drawn, so the in-app pill and the
    /// dashboard never put PPSR words on a tokenisation run.
    var runTallyPresentation: RunTallyPresentation {
        if isBoatFactsRun {
            return RunTallyPresentation(
                aliveLabel: "Paid",
                deadLabel: "Declined",
                unclearLabel: "Unclear",
                aliveGlyph: "checkmark",
                deadGlyph: "xmark",
                unclearGlyph: "questionmark",
                aliveHero: "sailboat.fill",
                deadHero: "xmark.octagon.fill",
                unclearHero: "questionmark.circle.fill"
            )
        }
        if isWayRun {
            return RunTallyPresentation(
                aliveLabel: "Paid",
                deadLabel: "Declined",
                unclearLabel: "Unclear",
                aliveGlyph: "checkmark",
                deadGlyph: "xmark",
                unclearGlyph: "questionmark",
                aliveHero: "dollarsign.circle.fill",
                deadHero: "xmark.octagon.fill",
                unclearHero: "questionmark.circle.fill"
            )
        }
        return isTokenisationRun
            ? RunTallyPresentation(
                aliveLabel: "Stored",
                deadLabel: "Declined",
                unclearLabel: "Unclear",
                aliveGlyph: "checkmark",
                deadGlyph: "xmark",
                unclearGlyph: "questionmark",
                aliveHero: "checkmark.seal.fill",
                deadHero: "xmark.octagon.fill",
                unclearHero: "questionmark.circle.fill"
            )
            : RunTallyPresentation(
                aliveLabel: "Alive",
                deadLabel: "Dead",
                unclearLabel: "Requeued",
                aliveGlyph: "checkmark",
                deadGlyph: "xmark",
                unclearGlyph: "arrow.uturn.backward",
                aliveHero: "checkmark.seal.fill",
                deadHero: "xmark.octagon.fill",
                unclearHero: "arrow.uturn.backward"
            )
    }

    var batchProgress: Double {
        guard batchTotal > 0 else { return 0 }
        return min(1, Double(batchCompleted) / Double(batchTotal))
    }

    /// Estimated time left in the run, from the average so far.
    func estimatedRemaining(at now: Date) -> TimeInterval? {
        guard let start = batchStartedAt, batchCompleted > 0, batchCompleted < batchTotal else { return nil }
        let elapsed = now.timeIntervalSince(start)
        guard elapsed > 0 else { return nil }
        let perCard = elapsed / Double(batchCompleted)
        return perCard * Double(batchTotal - batchCompleted)
    }

    init(
        persistence: PersistenceService = .shared,
        network: NetworkController = .shared,
        notifications: NotificationService = .shared,
        emailRotation: EmailRotationService = .shared,
        diagnostics: ConnectionDiagnosticService = .shared,
        backgroundActivity: BackgroundActivityService = .shared,
        runActivity: RunActivityController = .shared,
        standbyActivity: StandbyActivityController = .shared,
        copiedCardActivity: CopiedCardActivityController = .shared
    ) {
        self.persistence = persistence
        self.network = network
        self.notifications = notifications
        self.emailRotation = emailRotation
        self.diagnostics = diagnostics
        self.backgroundActivity = backgroundActivity
        self.runActivity = runActivity
        self.standbyActivity = standbyActivity
        self.copiedCardActivity = copiedCardActivity

        engine.onScreenshot = { [weak self] screenshot in
            self?.storeScreenshot(screenshot)
        }
        engine.onConnectionFailure = { [weak self] detail in
            self?.notifications.sendConnectionFailure(detail: detail)
        }
        engine.onUnusualFailure = { [weak self] detail in
            guard let self else { return }
            self.consecutiveUnusualFailures += 1
            if self.consecutiveUnusualFailures >= 2 {
                self.unusualFailureMessage = detail
                self.showUnusualFailureAlert = true
            }
        }
        engine.onLog = { [weak self] message, level in
            self?.log(message, level: level)
        }
        engine.onStall = { [weak self] report, check in
            self?.handleStall(report, check: check)
        }
        var isScreenshotScenario = false
        #if DEBUG && targetEnvironment(simulator)
        if ScreenshotMode.isAppStoreScenario {
            isScreenshotScenario = true
        }
        #endif
        if !isScreenshotScenario {
            notifications.requestPermission()
        }
        loadPersistedData()
        #if DEBUG && targetEnvironment(simulator)
        if ScreenshotMode.isAppStoreScenario {
            cards = ScreenshotMode.makeCards()
            wayPaymentRecords = ScreenshotMode.makeWayPaymentRecords()
            lastResultMigration = nil
            interruptedCardCount = 0
            showResumePrompt = false
        }
        #endif
        installBackgroundHandlers()
        runActivity.isEnabled = liveActivityEnabled && !isScreenshotScenario
        runActivity.onLog = { [weak self] message in
            self?.log(message, level: .warning)
        }
        standbyActivity.isEnabled = liveActivityEnabled && !isScreenshotScenario
        standbyActivity.onLog = { [weak self] message in
            self?.log(message, level: .warning)
        }
        copiedCardActivity.isEnabled = liveActivityEnabled && !isScreenshotScenario
        copiedCardActivity.onLog = { [weak self] message in
            self?.log(message, level: .warning)
        }
        if !isScreenshotScenario {
            // A pill left behind by a previous launch describes a run that no longer
            // exists, so it is cleared rather than left to mislead.
            runActivity.clearOrphans()
            // A copied card left behind by a previous launch is worse than misleading:
            // its five-minute timer died with the process that started it, so nothing
            // was left to take it down. Cleared outright rather than adopted — the
            // clipboard it described is long gone.
            copiedCardActivity.clearOrphans()
            // The standby pill is about the cards, not a run, so a raised one is worth
            // putting back up. Restoring adopts whatever the previous process left on the
            // Lock Screen instead of clearing it and requesting a second one, which showed
            // two pills for as long as the teardown took.
            restoreStandbyPill()
        }
    }

    // MARK: - Background lifecycle

    /// Wires up the app-lifecycle behaviour a long run depends on.
    ///
    /// None of this existed: backgrounding froze every WebView, and the periodic
    /// wake the app registered for did nothing at all.
    private func installBackgroundHandlers() {
        backgroundActivity.onPeriodicRefresh = { [weak self] in
            await self?.performBackgroundRefresh()
        }
        backgroundActivity.onGracePeriodExpiring = { [weak self] in
            self?.handleImminentSuspension()
        }

        // The cap is set to a size the app can hold, but a phone under pressure
        // from everything else running on it does not care what the cap is. This
        // is the safety net: the oldest photos go, rather than the app being
        // killed mid-run and losing every one of them along with the run itself.
        // Delivered on whatever thread posts, then hopped onto the main actor.
        //
        // Handing `NotificationCenter` an `OperationQueue` and asserting main-actor
        // isolation inside the block is not safe: an operation runs on the main
        // *thread* but not on the main actor's *executor*, so the assertion is a
        // hard runtime trap rather than a check that passes. A `Task` hop is
        // checked rather than assumed and cannot trap.
        observers.keep(NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.trimScreenshotsUnderPressure()
            }
        })

        // The route now heals itself quietly, which is the point — but a run whose
        // log says nothing about a drop it survived is a run nobody can audit
        // afterwards. Every degrade, recheck and recovery lands here.
        //
        // The message is read out of the notification here, on the posting thread,
        // and only the resulting string crosses the hop — a `Notification` itself
        // is not safe to carry across.
        observers.keep(NotificationCenter.default.addObserver(
            forName: .networkRouteEvent,
            object: nil,
            queue: nil
        ) { [weak self] note in
            let message = note.userInfo?[NetworkController.routeEventMessageKey] as? String
            Task { @MainActor [weak self] in
                guard let self, let message else { return }
                self.log("Connection: \(message)", level: .warning)
            }
        })
    }

    /// Called when the app is heading to the background.
    func handleEnteringBackground() {
        persistCards()
        // Card saves are normally coalesced and written a moment later. The app is
        // about to be suspended, and a suspended app's background work does not
        // run, so anything still waiting is written out here and now.
        persistence.flushCardSaves()
        // The permanent history coalesces its writes the same way, and a verdict
        // reached in the last second of a run is exactly the one worth keeping.
        CardLedger.shared.flush()
        persistSettings()
        // The standby count cannot move while the app is suspended, so it is marked
        // as no longer live rather than left looking current.
        standbyActivity.park(workingCount: workingCards.count, newestLine: standbyLine, brand: standbyBrand)
        guard isRunning else { return }

        backgroundActivity.beginGracePeriod(reason: "ppsr-batch-winddown")
        // The pill cannot be updated once the app is suspended, so it is parked at
        // the last real figure with wording that admits it has stopped moving.
        // Frozen at the figures of whichever run is live, folded the way its
        // own per-card updates folded them — never the PPSR tally over a
        // payment run that never counted one.
        if isWayRun {
            runActivity.freeze(
                completed: wayTally.paid + wayTally.declined + wayTally.failed + wayTally.undetermined,
                total: batchTotal,
                passed: wayTally.paid,
                dead: wayTally.declined + wayTally.failed,
                requeued: wayTally.undetermined
            )
        } else if isBoatFactsRun {
            runActivity.freeze(
                completed: boatFactsTally.paid + boatFactsTally.declined + boatFactsTally.failed + boatFactsTally.undetermined,
                total: batchTotal,
                passed: boatFactsTally.paid,
                dead: boatFactsTally.declined + boatFactsTally.failed,
                requeued: boatFactsTally.undetermined
            )
        } else {
            runActivity.freeze(
                completed: batchTally.total,
                total: batchTotal,
                passed: batchTally.working,
                dead: batchTally.dead,
                requeued: batchTally.requeued
            )
        }
        log("App backgrounded mid-run — holding the queue while the system allows it", level: .warning)
    }

    func handleReturningToForeground() {
        backgroundActivity.endGracePeriod()
        refreshStandbyActivity()
        if isRunning {
            backgroundActivity.setKeepScreenAwake(true)
            // The run is still going, so the pill has to be released and brought up
            // to date. Leaving it frozen would strand "tap to resume" on the Lock
            // Screen for the rest of the batch, since every later update is dropped
            // while the freeze flag is set.
            runActivity.thaw()
            pushRunActivityForCurrentRun(currentRunPhase)
        } else {
            // Back in the app with no run going, so the frozen pill has nothing left
            // to offer and would only be a stale artefact on the Lock Screen.
            runActivity.dismissFrozen()
        }
    }

    /// What the pill should be saying about the run as it currently stands.
    private var currentRunPhase: RunActivityAttributes.Phase {
        if isStopping { return .stopping }
        if isPaused { return .paused }
        return .running
    }

    /// Pushes the pill with whichever run's tally is live — the PPSR batch's
    /// own, or the payment-style fold for a PayWay or BoatFacts run. Pause,
    /// resume, stop and the return to the foreground all come through here, so
    /// a state change can never overwrite one run's figures with another's.
    private func pushRunActivityForCurrentRun(_ phase: RunActivityAttributes.Phase, note: String? = nil) {
        if isWayRun {
            pushPaymentStyleRunActivity(
                phase,
                paid: wayTally.paid,
                declined: wayTally.declined,
                failed: wayTally.failed,
                undetermined: wayTally.undetermined,
                note: note
            )
        } else if isBoatFactsRun {
            pushPaymentStyleRunActivity(
                phase,
                paid: boatFactsTally.paid,
                declined: boatFactsTally.declined,
                failed: boatFactsTally.failed,
                undetermined: boatFactsTally.undetermined,
                note: note
            )
        } else {
            pushRunActivity(phase, note: note)
        }
    }

    /// The one line the run control shows while a stop is under way.
    ///
    /// Names the number of paid checks still landing, because that number is the
    /// reason the run has not ended yet and the reason a gentle stop is worth
    /// waiting for.
    var stoppingCaption: String? {
        guard isStopping else { return nil }
        if isCuttingOff {
            return activeTestCount > 0 ? "Cutting off \(activeTestCount) check\(activeTestCount == 1 ? "" : "s")" : "Cutting off"
        }
        return activeTestCount > 0
            ? "Finishing \(activeTestCount) paid check\(activeTestCount == 1 ? "" : "s")"
            : "Finishing"
    }

    /// Pushes the current tallies to the Dynamic Island.
    private func refreshRunActivity() {
        pushRunActivityForCurrentRun(currentRunPhase)
    }

    /// Sends one snapshot of the run to the pill.
    ///
    /// Every caller goes through here so the figures in the notch always come from
    /// the same place as the ones on the dashboard.
    private func pushRunActivity(_ phase: RunActivityAttributes.Phase, note: String? = nil) {
        runActivity.send(
            phase: phase,
            completed: batchTally.total,
            total: batchTotal,
            passed: batchTally.working,
            dead: batchTally.dead,
            requeued: batchTally.requeued,
            note: note
        )
    }

    /// The same for a payment-style run — PayWay or BoatFacts — whose tally has
    /// four kinds folding into the three the pill holds. A failure (nothing
    /// sent) reads as a declined card would; an unclear one as something that
    /// still needs a look, which is what the requeued slot is for.
    private func pushPaymentStyleRunActivity(
        _ phase: RunActivityAttributes.Phase,
        paid: Int,
        declined: Int,
        failed: Int,
        undetermined: Int,
        note: String? = nil
    ) {
        runActivity.send(
            phase: phase,
            completed: paid + declined + failed + undetermined,
            total: batchTotal,
            passed: paid,
            dead: declined + failed,
            requeued: undetermined,
            note: note
        )
    }

    // MARK: - Stuck cards

    /// Cards this run has already moved to the back of the queue once.
    ///
    /// The rescue budget is per card per run, so this is cleared at the start of
    /// every wave. Ids rather than references, because the card list can be rebuilt
    /// underneath a run by an import or a delete.
    private var rescuedCardIDs: Set<String> = []

    /// Cards handed back by a stall, waiting to be appended to the running queue.
    ///
    /// A child task cannot append to the loop's own list, so the two meet here.
    private var stallReturns: [TestCard] = []

    /// Says what the rescue just did, in the log and on the pill.
    private func handleStall(_ report: StallReport, check: VINCheck) {
        switch report {
        case .pressedAgain:
            log(
                "\(check.card.brand.rawValue) \(check.card.number) — no answer \(Int(stallPolicy.resubmitAfter))s after submitting, pressing again",
                level: .warning
            )
            guard isRunning else { return }
            pushRunActivity(currentRunPhase, note: "Pressing submit again")

        case .sentToBack:
            log(
                "\(check.card.brand.rawValue) \(check.card.number) — still silent after the second press, moving it to the back of the run",
                level: .warning
            )
            guard isRunning else { return }
            pushRunActivity(currentRunPhase, note: "Card moved to the back")

        case .ambiguousNoPress:
            log(
                "\(check.card.brand.rawValue) \(check.card.number) — submit state ambiguous, moving it to the back without a second press",
                level: .warning
            )
            guard isRunning else { return }
            pushRunActivity(currentRunPhase, note: "Submit ambiguous — no second press")
        }
    }

    /// Stops the run at a safe point rather than letting the system freeze every
    /// in-flight check so they all time out together on return.
    private func handleImminentSuspension() {
        guard isRunning else { return }
        // Cut off rather than finish: the system is about to freeze every check
        // in flight anyway, and a frozen check only times out later. The place
        // was written down as each card started, so nothing is lost either way.
        log("Background time is about to run out — stopping the queue now so the saved place is clean", level: .warning)
        stoppedBySuspension = true
        stopQueueNow()
    }

    /// Work for a system-granted background wake.
    ///
    /// The registered task previously reported itself complete immediately, so
    /// every wake was wasted. Health is checked, state is saved, and anything
    /// worth knowing is surfaced as a notification.
    private func performBackgroundRefresh() async {
        let health = await diagnostics.quickHealthCheck()
        lastHealthCheck = health
        log("Background refresh: \(health.healthy ? "connection healthy" : "connection unhealthy") — \(health.detail)", level: health.healthy ? .info : .warning)

        if !health.healthy {
            connectionStatus = .error
            notifications.sendConnectionFailure(detail: "Background check: \(health.detail)")
        } else {
            connectionStatus = .connected
        }

        // Fill in BIN details for anything imported without them, so the card list
        // is complete by the time the app is opened again.
        let missing = cards.filter { $0.binData == nil }.prefix(5)
        for card in missing {
            await card.loadBINData()
        }
        if !missing.isEmpty {
            log("Background refresh: loaded card details for \(missing.count) card(s)", level: .info)
        }

        persistCards()

        // Push a genuinely fresh count to the standby pill. Without this the pill
        // goes parked the moment the app is backgrounded and stays parked until it
        // is reopened, even though the system is waking the app anyway and the real
        // figure is right here. `persistCards()` runs first so the count and the
        // saved cards cannot disagree.
        standbyActivity.backgroundRefresh(
            workingCount: workingCards.count,
            newestLine: standbyLine,
            brand: standbyBrand
        )
        publishQuickState()
    }

    private func loadPersistedData() {
        cards = persistence.loadCards()
        removedCards = persistence.loadRemovedCards()
        // Before anything is allowed to read a stored verdict. Ordering is the
        // whole point: the purge puts tokenised cards back to untested, and the
        // seeding pass below reads a card's status to build its history row —
        // run the other way round it would copy the very verdicts being deleted
        // into the one store that never prunes.
        purgeTokenisationHistoryOnceIfNeeded()
        // Before the seeding pass, for exactly the same reason: this moves cards
        // off results that PPSR never gave them, and seeding reads a card's
        // status to build its permanent row.
        migrateCardResultsOnceIfNeeded()
        // An install that already has tested cards starts with a history rather
        // than an empty ledger. Only fills gaps: a real recorded verdict is never
        // overwritten by a status read off a card long after the fact.
        CardLedger.shared.adopt(cards: cards, removed: removedCards)
        // Read directly rather than through the property, so restoring the saved
        // value does not itself trigger a dedupe pass on launch.
        autoRemoveDuplicates = OneTapListStore.loadAutoRemoveDuplicates()
        isHydratingSettings = true
        if let settings = persistence.loadSettings() {
            testEmail = settings.email
            maxConcurrency = max(1, min(settings.maxConcurrency, AutomationEngine.maxLanes))
            debugMode = settings.debugMode
            if let mode = AppearanceMode(rawValue: settings.appearanceMode) {
                appearanceMode = mode
            }
            useEmailRotation = settings.useEmailRotation
            testTimeout = settings.testTimeout
            liveActivityEnabled = settings.liveActivityEnabled
            batchCap = BatchCap.from(settings.batchCap)
            startsTestingAfterImport = settings.startsTestingAfterImport
            stallPolicy = settings.stallPolicy
            screenReaderPolicy = settings.screenReaderPolicy
            excludeJCB = settings.excludeJCB
            excludeDiscover = settings.excludeDiscover
            autoPurgeVerifiedDead = settings.autoPurgeVerifiedDead
            freshSessionPerReport = settings.freshSessionPerReport
            doubleCheckFailedWithTokenise = settings.doubleCheckFailedWithTokenise
            doubleCheckTiming = settings.doubleCheckTiming
            boatFactsCheckEnabled = settings.boatFactsCheckEnabled
            // Enforce mode coherence on launch: double-check or BoatFacts mode wins over standalone tokenise.
            tokeniseModeEnabled = (settings.doubleCheckFailedWithTokenise || settings.boatFactsCheckEnabled)
                ? false
                : settings.tokeniseModeEnabled
            if let amount = WayAmount(rawValue: settings.wayAmount) {
                wayAmount = amount
            }
            wayLiveViewEnabled = settings.wayLiveViewEnabled
            boatFactsHeadless = settings.boatFactsHeadless
            payBaseURL = settings.payBaseURL
            payCustomerCode = settings.payCustomerCode
            if let rect = settings.screenshotCropRect {
                screenshotCropRect = rect
            }
        }
        let storedCertificateIDs = persistence.loadPendingDeathCertificates()
        let validCardIDs = Set(cards.map(\.id))
        pendingDeathCertificateIDs = storedCertificateIDs.intersection(validCardIDs)
        isHydratingSettings = false
        if pendingDeathCertificateIDs != storedCertificateIDs {
            persistence.savePendingDeathCertificates(pendingDeathCertificateIDs)
        }
        if !cards.isEmpty {
            log("Restored \(cards.count) cards from storage")
        }
        // Said out loud rather than left as an empty list. Saving is refused
        // while this stands, so the file on disk keeps whatever it still holds.
        cardStorageFault = persistence.storageFault
        if let fault = cardStorageFault {
            log(fault.message, level: .error)
        }
        purgeExpiredCardsOnLaunch()
        recoverInterruptedRun()
    }

    /// Removes cards whose expiry has already passed.
    ///
    /// No review, and no exception for working cards: a paid search on an expired
    /// card has a known answer, and every list is better without a card that can
    /// never earn another result.
    private func purgeExpiredCardsOnLaunch() {
        let expired = cards.filter(\.isExpired)
        guard !expired.isEmpty else { return }
        moveToRemoved(expired, reason: .expired)
        log(
            "Moved \(expired.count) expired card(s) to Removed — they can no longer be checked",
            level: .warning
        )
    }

    /// Detects cards left mid-test by a run that never finished.
    ///
    /// A card stuck in `.testing` is invisible in every list and can never be
    /// picked up again, because the queue only ever draws from untested cards.
    private func recoverInterruptedRun() {
        let stranded = cards.filter { $0.status == .testing }
        guard !stranded.isEmpty else { return }

        // A card the payment or tokenise runner had merely borrowed goes back
        // exactly as it was found. Sweeping those into the queue alongside real
        // interrupted checks is how a paid card silently left the Working tab:
        // the payment never asked for a verdict, so being killed mid-payment
        // must not produce one.
        var returnedToQueue = 0
        var putBack = 0
        for card in stranded {
            if card.restoreAfterInterruptedBusyWork() {
                putBack += 1
            } else {
                card.status = .untested
                returnedToQueue += 1
            }
        }

        if putBack > 0 {
            log(
                "Put \(putBack) card(s) back as they were — they were mid-payment or mid-tokenise, which never changes a result",
                level: .info
            )
        }

        persistCards()
        guard returnedToQueue > 0 else { return }
        interruptedCardCount = returnedToQueue
        showResumePrompt = true
        log("Found \(returnedToQueue) card(s) left mid-test by an interrupted run — returned to the queue", level: .warning)
    }

    /// Picks the interrupted run up where it stopped.
    ///
    /// The saved place is preferred over the whole queue: the run wrote it down
    /// after every card, so the cards it names are exactly the ones that never
    /// finished, in the order they were going to run. Only an install with no
    /// saved place falls back to running everything untested.
    func resumeInterruptedRun() {
        showResumePrompt = false
        interruptedCardCount = 0
        if hasParkedWork {
            continueNextWave()
        } else {
            testAllUntested()
        }
    }

    func dismissResumePrompt() {
        showResumePrompt = false
        interruptedCardCount = 0
    }

    func persistCards(allowingEmptyLibrary: Bool = false) {
        persistence.saveCards(cards, allowingEmptyLibrary: allowingEmptyLibrary)
        cardStorageFault = persistence.storageFault
        refreshStandbyActivity()
        publishQuickState()
    }

    /// Writes the library out now rather than waiting for changes to settle.
    func saveCardsNow() {
        persistence.saveCardsNow(cards)
        cardStorageFault = persistence.storageFault
        refreshStandbyActivity()
        publishQuickState()
    }

    func persistSettings() {
        guard !isHydratingSettings else { return }
        persistence.saveSettings(
            email: testEmail,
            maxConcurrency: maxConcurrency,
            debugMode: debugMode,
            appearanceMode: appearanceMode.rawValue,
            useEmailRotation: useEmailRotation,
            screenshotCropRect: screenshotCropRect,
            testTimeout: testTimeout,
            liveActivityEnabled: liveActivityEnabled,
            batchCap: batchCap.rawValue,
            startsTestingAfterImport: startsTestingAfterImport,
            stallPolicy: stallPolicy,
            screenReaderPolicy: screenReaderPolicy,
            excludeJCB: excludeJCB,
            excludeDiscover: excludeDiscover,
            autoPurgeVerifiedDead: autoPurgeVerifiedDead,
            freshSessionPerReport: freshSessionPerReport,
            tokeniseModeEnabled: tokeniseModeEnabled,
            wayAmount: wayAmount.rawValue,
            wayLiveViewEnabled: wayLiveViewEnabled,
            boatFactsCheckEnabled: boatFactsCheckEnabled,
            boatFactsHeadless: boatFactsHeadless,
            doubleCheckFailedWithTokenise: doubleCheckFailedWithTokenise,
            doubleCheckTiming: doubleCheckTiming,
            payBaseURL: payBaseURL,
            payCustomerCode: payCustomerCode
        )
    }

    func syncFromiCloud() {
        if let synced = persistence.syncFromiCloud() {
            let existingIds = Set(cards.map(\.number))
            var added = 0
            for card in synced where !existingIds.contains(card.number) {
                cards.append(card)
                added += 1
            }
            if added > 0 {
                log("iCloud sync: merged \(added) new cards", level: .success)
                persistCards()
            } else {
                log("iCloud sync: no new cards found", level: .info)
            }
        }
    }

    /// Settled Working library — excludes Needs PayWay Verify members even if
    /// status was briefly Working (export / Notch / One-Tap must not ship them).
    var workingCards: [TestCard] {
        cards.filter { $0.status == .working && !$0.needsPayWayVerify }
    }

    /// True while any money- or register-owning work is in flight, including
    /// the tokenise double-check pass that does not set `isRunning`.
    var isBusyRunning: Bool { isRunning || isDoubleChecking }

    /// The most recently passed working card's line, as the export writes it.
    ///
    /// Ordered by when the card last reached a verdict rather than by position in the
    /// list, so the pill shows the line the user has just earned.
    var newestWorkingLine: String {
        workingCards
            .max { ($0.lastTestedAt ?? .distantPast) < ($1.lastTestedAt ?? .distantPast) }?
            .pipeFormat ?? ""
    }

    // MARK: - Standby pill

    /// The newest line as the pill shows it: in full.
    ///
    /// Still routed through the parser rather than published verbatim, for the one
    /// reason that was never about privacy — a line this app cannot read is a line
    /// it should not put on a Lock Screen, because half-parsed text reads as a bug.
    private var standbyLine: String {
        CardLineParser.line(newestWorkingLine)
    }

    /// The newest card's brand word, so the pill can name the card it is showing.
    ///
    /// Carried alongside the line rather than re-derived in the widget process,
    /// so the drawn pill and the spoken sentence cannot disagree about which
    /// card this is.
    private var standbyBrand: String? {
        let line = newestWorkingLine
        guard !line.isEmpty else { return nil }
        return NotchBrandMark.word(for: line)
    }

    /// Hands the one-press actions the little they need to answer instantly.
    ///
    /// The Action Button, the Control Centre controls and Siri all run in other
    /// processes, often with this app closed, where none of its storage is
    /// reachable. Anything they need has to be left in the App Group ahead of time.
    ///
    /// Called from `persistCards()`, which every card change already ends with, so
    /// the published figures follow the cards themselves rather than the handful of
    /// paths somebody remembered to wire up — the same reasoning as
    /// `refreshStandbyActivity()` beside it.
    private func publishQuickState() {
        var state = NotchQuickStore.current
        // The full line: this is the value a copy action puts on the clipboard.
        state.newestLine = newestWorkingLine
        state.visibleLine = standbyLine
        state.brand = standbyBrand ?? ""
        state.workingCount = workingCards.count
        // What the Continue button and the Lock Screen control check before they
        // offer to run anything. Narrower than the Untested tab on purpose — see
        // `TestCard.isWaitingInQueue` — so a button promising seven cards cannot then
        // find nothing worth spending money on.
        state.untestedCount = cards.filter(\.isWaitingInQueue).count
        // `standbyRaised` is deliberately not touched: the controls own that flag
        // and can flip it while the app is closed, so overwriting it from here
        // would undo a change this process never saw.
        NotchQuickStore.set(state)
        publishCardBook()
    }

    /// Leaves the notch a short book of cards it can draw without the app running.
    ///
    /// Four looks read it — six cards at once, one card's billing address, one card in
    /// detail and two cards side by side — and none of them can be drawn from the
    /// pill's own payload, which carries the copied card and nothing else. Written
    /// from `persistCards()` like everything else here, so it follows the cards rather
    /// than the handful of paths somebody remembered to wire up, and again whenever
    /// the chosen look changes.
    ///
    /// Skipped entirely unless one of those looks is chosen. This puts whole cards —
    /// numbers, codes, names, addresses — into shared storage, and that is a cost
    /// worth paying only for a user who has asked to see them there.
    ///
    /// **On the lock.** `AppLockService` empties the book when the cover screen goes
    /// up, and this used to be able to fill it straight back in: a background check
    /// settling a card calls `persistCards()`, which called this, which wrote six full
    /// cards and their billing addresses back into a store the widget process can read
    /// — while the app was supposedly hidden. Every other surface in this app checks
    /// the cover screen before it says anything; this one now does too, and clears
    /// rather than merely declining, so a book written a moment before the lock does
    /// not survive it.
    private func publishCardBook() {
        guard AppLockState.isUnlocked,
              NotchPreferencesStore.current.cardFit.readsCardBook else {
            NotchCardBook.clear()
            return
        }
        NotchCardBook.set(cardBookNotes)
    }

    /// The cards the notch may draw, newest verdict first, then newest untested.
    ///
    /// Working cards lead because the point of the list is cards you can spend, and
    /// untested ones fill the remaining rows so a user who has not passed anything
    /// yet still sees six lines rather than one.
    ///
    /// The order is a presentation choice and nothing may infer status from it —
    /// `NotchCardNote.isWorking` carries that across, because Two cards asks for cards
    /// that passed and "the first two entries" is a different question with the same
    /// answer only while the book happens to be full of passes.
    private var cardBookNotes: [NotchCardNote] {
        let passed = workingCards.sorted {
            ($0.lastConclusiveAt ?? .distantPast) > ($1.lastConclusiveAt ?? .distantPast)
        }
        let waiting = untestedCards.sorted { $0.addedAt > $1.addedAt }
        return (passed + waiting)
            .prefix(NotchCardBook.capacity)
            .map(\.notchNote)
    }

    /// Why the standby pill cannot be raised, or `nil` when it can.
    ///
    /// Two switches govern it and they live in different places, so the reason has to
    /// say which one: the app's own setting, or iOS's. Reported rather than discovered
    /// by a tap that appears to work and produces nothing.
    var standbyPillBlockedReason: String? {
        StandbyPillAvailability.blockedReason(
            appSwitchOn: liveActivityEnabled,
            systemAllows: standbyActivity.isAuthorized,
            workingCount: workingCards.count
        )
    }

    /// Raises or lowers the standby one-tap pill.
    func setStandbyPill(_ isOn: Bool) {
        guard isOn else {
            standbyPillEnabled = false
            OneTapListStore.saveStandbyEnabled(false)
            standbyActivity.hide()
            NotchQuickStore.setStandbyRaised(false)
            log("Standby pill lowered")
            return
        }

        // Asked before the switch is flipped rather than after: a pill iOS will not
        // display must not leave the menu saying it is up.
        if let reason = standbyPillBlockedReason {
            log("Standby pill not raised — \(reason)", level: .warning)
            return
        }

        standbyPillEnabled = true
        OneTapListStore.saveStandbyEnabled(true)
        standbyActivity.show(workingCount: workingCards.count, newestLine: standbyLine, brand: standbyBrand)
        NotchQuickStore.setStandbyRaised(true)
        log("Standby pill raised with \(workingCards.count) working card(s)", level: .success)
    }

    /// Opens the one-tap list, clearing anything already presented over the tabs.
    ///
    /// A deep link can arrive while the batch result sheet is up, and two
    /// presentations from the same root fight each other — one of them silently
    /// loses. The list is what the user just asked for, so the sheet gives way.
    func openOneTapList() {
        presentationRouter.dismissResults()
        moneyCoordinator.dismissResults()
        showBatchResultSheet = false
        showTokenisationResultSheet = false
        showWayResultSheet = false
        wayLiveWatchMinimised = true
        boatFactsLiveWatchMinimised = true
        moneyCoordinator.wayLiveWatchMinimised = true
        WayPersonHandoff.shared.cancel()
        present(.oneTapList)
    }

    /// Sets the matching presentation flag and opens the exclusive router destination.
    func present(_ destination: PresentationRouter.Destination) {
        switch destination {
        case .oneTapList:
            showOneTapList = true
        case .queue:
            showQueue = true
        case .connection:
            showConnectionSheet = true
        case .batchResult:
            showBatchResultSheet = true
            moneyCoordinator.showBatchResult = true
        case .tokenisationResult:
            showTokenisationResultSheet = true
            moneyCoordinator.showTokenisationResult = true
        case .wayResult:
            showWayResultSheet = true
            moneyCoordinator.showWayResult = true
        case .boatFactsLiveWatch:
            boatFactsLiveWatchMinimised = false
        case .wayLiveWatch:
            wayLiveWatchMinimised = false
            moneyCoordinator.wayLiveWatchMinimised = false
        case .wayPersonHandoff, .droppedImport:
            break
        }
        presentationRouter.open(destination)
    }

    /// Brings a raised pill up to date, and lowers it once nothing is left to copy.
    ///
    /// Called from `persistCards()`, which every card change already ends with, so the
    /// count follows the cards themselves rather than the handful of code paths
    /// somebody remembered to wire up. Requeueing, deleting and importing all
    /// correct it now.
    private func refreshStandbyActivity() {
        guard standbyPillEnabled else { return }
        let count = workingCards.count
        guard count > 0 else {
            standbyActivity.hide()
            return
        }
        // `show` doubles as the update path, so a pill cleared by the system while
        // the app was away is raised again rather than silently lost.
        standbyActivity.show(workingCount: count, newestLine: standbyLine, brand: standbyBrand)
    }

    /// Puts a pill the user had raised back up after a relaunch.
    private func restoreStandbyPill() {
        guard OneTapListStore.loadStandbyEnabled(), liveActivityEnabled, !workingCards.isEmpty else {
            if OneTapListStore.loadStandbyEnabled(), workingCards.isEmpty {
                OneTapListStore.saveStandbyEnabled(false)
            }
            return
        }
        standbyPillEnabled = true
        let count = workingCards.count
        let line = standbyLine
        let brand = standbyBrand
        let controller = standbyActivity
        Task {
            await controller.restore(workingCount: count, newestLine: line, brand: brand)
        }
    }

    var deadCards: [TestCard] {
        cards.filter { $0.status == .dead && !$0.needsPayWayVerify }
    }

    /// Every number that has ever failed a check, for the import screens.
    ///
    /// The permanent ledger plus whatever is dead in the list right now. The
    /// second half is not redundant: a card marked dead by hand before the ledger
    /// existed is in the list and not in the history, and both are reasons not to
    /// buy the same card again.
    var previouslyFailedNumbers: Set<String> {
        // Only certain-dead (3/4 systems) blocks imports forever. Provisional
        // single-register fails stay out so more opinions can still be gathered.
        let certainLive = cards
            .filter(\.isCertainDead)
            .map { CardDigits.plain($0.number) }
        let certainRemoved = removedCards
            .filter { $0.card.isCertainDead || $0.reason == .verifiedFail }
            .map { CardDigits.plain($0.card.number) }
        return CardLedger.shared.failedNumbers
            .union(certainLive)
            .union(certainRemoved)
    }

    var untestedCards: [TestCard] {
        cards.filter { $0.status == .untested }
    }

    // MARK: - Waves

    /// Work parked at a checkpoint, or `nil` when nothing is waiting.
    ///
    /// Loaded on launch, so "continue testing later" genuinely means later rather
    /// than later-in-this-session.
    private(set) var wavePlan: BatchWavePlan? = BatchWaveStore.load()

    /// True when a run stopped at a checkpoint with cards still to go.
    var hasParkedWork: Bool { wavePlan?.isEmpty == false }

    /// "Wave 3 of 9", or `nil` when there is no multi-wave run in play.
    ///
    /// Mid-run it reads from the wave actually running. The parked plan only
    /// holds the waves still to come, so counting from it while a wave is going
    /// left the current one out and read "of 8" on a nine-wave run.
    var waveCaption: String? {
        if isRunning, batchTask != nil, !isWayRun, !isTokenisationRun, currentWaveCount > 1 {
            return "Wave \(currentWave) of \(currentWaveCount)"
        }
        guard let plan = wavePlan, !plan.isEmpty else { return nil }
        return "Wave \(plan.nextWaveNumber) of \(plan.waveCount)"
    }

    /// How many cards are still parked.
    var parkedCardCount: Int { wavePlan?.remaining.count ?? 0 }

    /// The first line of the resume card: "Stopped at 34 of 100", or the wave
    /// that just finished at a clean checkpoint.
    var resumeHeadline: String {
        wavePlan?.headline ?? ""
    }

    /// The second line: which wave resumes and how many cards are left overall.
    var resumeDetail: String {
        guard let plan = wavePlan, !plan.isEmpty else { return "" }
        let cards = "\(plan.remaining.count) card\(plan.remaining.count == 1 ? "" : "s") still to check"
        guard plan.waveCount > 1 else { return cards }
        return "Wave \(plan.nextWaveNumber) of \(plan.waveCount) · \(cards)"
    }

    /// The symbol for the resume card.
    var resumeSymbolName: String {
        wavePlan?.symbolName ?? "pause.rectangle"
    }

    /// True when the saved place is mid-wave rather than between waves, so the
    /// button reads Resume rather than Continue.
    var parkedWorkWasStopped: Bool {
        wavePlan?.halt != nil
    }

    // MARK: Where the run is up to

    /// Cards of the wave in progress that have not started, in run order.
    private var unstartedWaveIDs: [String] = []

    /// Cards of the wave in progress that are mid-check, in the order they started.
    private var inFlightWaveIDs: [String] = []

    /// Cards cut off mid-check by Stop Now, in the order they were started.
    private var cutOffWaveIDs: [String] = []

    /// The plan the wave in progress was cut from, with the wave itself removed.
    ///
    /// Kept separately from `wavePlan` because a single-wave run has no later
    /// waves and so no `wavePlan` at all — but it still has a label, a cap and an
    /// original total, and a resume point written mid-way through it needs them.
    private var activePlanFrame: BatchWavePlan?

    /// Everything not yet finished, as a plan that resumes where the run is now.
    ///
    /// The order is the order the run would have taken: for a cut-off, the cards
    /// that were interrupted go first, because they are the ones the user most
    /// expects to see settled; then the cards never started; then the later waves.
    private func resumePlan(halt: BatchHalt?) -> BatchWavePlan? {
        var head: [String] = []
        switch halt {
        case .cutOff:
            head = cutOffWaveIDs + inFlightWaveIDs + unstartedWaveIDs
        case .interrupted:
            head = inFlightWaveIDs + unstartedWaveIDs
        case .stopped:
            head = inFlightWaveIDs + unstartedWaveIDs
        case nil:
            head = []
        }
        // A stall can hand a card back after the loop stopped listening.
        head.append(contentsOf: stallReturns.map(\.id))

        var seen: Set<String> = []
        head = head.filter { seen.insert($0).inserted }
        let later = (wavePlan?.remaining ?? []).filter { !seen.contains($0) }
        let remaining = head + later
        guard !remaining.isEmpty else { return nil }

        let frame = activePlanFrame
        let kind = frame?.kind ?? wavePlan?.kind ?? .ppsr
        let completed: Int
        switch kind {
        case .ppsr:
            completed = batchTally.total
        case .tokenise:
            completed = tokenTally.total
        case .boatFacts:
            completed = boatFactsTally.total
        }
        return BatchWavePlan(
            remaining: remaining,
            wavesDone: frame?.wavesDone ?? max(0, currentWave - 1),
            originalTotal: frame?.originalTotal ?? batchTotal,
            label: frame?.label ?? "cards",
            cap: frame?.cap ?? batchCap.rawValue,
            waveRemainder: head.count,
            waveCompleted: completed,
            waveTotal: batchTotal,
            halt: halt,
            kind: kind
        )
    }

    /// Writes down where the run is, so a kill or a crash resumes rather than
    /// restarts.
    ///
    /// Called as each card starts and as each card lands. Cheap enough for that:
    /// one defaults write of a list of ids, coalesced by the system.
    private func persistResumePoint() {
        guard isRunning, batchTask != nil else { return }
        if let plan = resumePlan(halt: .interrupted) {
            BatchWaveStore.save(plan)
        } else {
            BatchWaveStore.clear()
        }
    }

    /// Starts the next wave of a parked run.
    func continueNextWave() {
        guard let plan = wavePlan, !plan.isEmpty else {
            log("Nothing parked to continue", level: .warning)
            return
        }
        runWave(from: plan)
    }

    /// Throws the parked remainder away.
    ///
    /// Deliberately explicit rather than something the app does on its own after a
    /// while: the cards are still in the queue either way, so all this discards is
    /// the memory of which run they belonged to.
    func discardParkedWork() {
        guard let plan = wavePlan else { return }
        log("Discarded \(plan.remaining.count) card(s) left from an earlier run — they stay in the queue", level: .info)
        wavePlan = nil
        BatchWaveStore.clear()
    }

    /// Splits a list of cards into the wave to run now and the rest.
    ///
    /// The cap is read once, here, and carried on the plan. Changing the setting
    /// half way through a nine-wave run should govern the *next* run, not silently
    /// resize the one already under way.
    private func runWave(from plan: BatchWavePlan) {
        // Claim before authorize so two overlapping starts cannot both wait on
        // the route and then both trim `wavePlan`.
        guard !isBusyRunning, !isStartingRun else {
            log("A run is already in progress", level: .warning)
            return
        }
        isStartingRun = true
        waveAuthorizeTask?.cancel()
        waveAuthorizeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isStartingRun = false
                self.waveAuthorizeTask = nil
            }
            do {
                let stamp = try await network.authorizeTraffic()
                guard !Task.isCancelled, !self.isStopping else { return }
                if !stamp.isPreferred {
                    self.log(
                        "Starting on the phone's own network — \(stamp.mode.displayName) is being re-established, and results will be tagged until it is",
                        level: .warning
                    )
                }
            } catch {
                // Only Strict reaches here. With it off, a degraded route reports a
                // fallback rather than refusing, so a run is never lost to a wobble.
                guard !Task.isCancelled else { return }
                self.networkBlockMessage = error.localizedDescription
                self.showNetworkBlockAlert = true
                self.log("Run blocked by Strict: \(error.localizedDescription)", level: .error)
                return
            }
            guard !Task.isCancelled, !self.isStopping, !self.isBusyRunning else { return }
            self.runAuthorizedWave(from: plan)
        }
    }

    private func runAuthorizedWave(from plan: BatchWavePlan) {
        // Checked before the plan is trimmed, not after. Splitting first and then
        // discovering a run was already going would leave the plan short of the
        // wave that never started.
        guard !isBusyRunning else {
            log("A run is already in progress", level: .warning)
            return
        }

        // Tokenise validates before the plan is trimmed — a bad customer code
        // after Continue must not orphan the wave that never started.
        if plan.kind == .tokenise,
           let complaint = PayAdvantageStore.customerCodeComplaint(payCustomerCode) {
            log("Tokenisation not started — \(complaint)", level: .error)
            tokenisationBlockedReason = complaint
            return
        }

        let byID = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A card deleted since the run was parked simply drops out. Rebuilding the
        // list from ids rather than holding references is what makes that free.
        let live = plan.remaining.compactMap { byID[$0] }.filter { $0.status != .testing }

        guard !live.isEmpty else {
            log("The parked cards are no longer runnable — clearing what was left", level: .warning)
            wavePlan = nil
            BatchWaveStore.clear()
            return
        }

        // A wave that was under way when the run stopped resumes as itself: only
        // its own cards run now, under its own number, and the later waves keep
        // their boundaries. Cards deleted since it stopped simply shrink it.
        let size: Int
        var resumedFrom: (completed: Int, total: Int)?
        if plan.resumesMidWave {
            let headIDs = Set(plan.remaining.prefix(plan.waveRemainder))
            let headCount = live.filter { headIDs.contains($0.id) }.count
            if headCount > 0 {
                size = headCount
                resumedFrom = (plan.waveCompleted, plan.waveTotal)
            } else {
                size = max(1, plan.cap)
            }
        } else {
            size = max(1, plan.cap)
        }
        let now = Array(live.prefix(size))
        let rest = Array(live.dropFirst(size))

        var updated = plan
        updated.remaining = rest.map(\.id)
        updated.wavesDone = plan.wavesDone
        updated.waveRemainder = 0
        updated.waveCompleted = 0
        updated.waveTotal = 0
        updated.halt = nil
        updated.kind = plan.kind
        wavePlan = updated.isEmpty ? nil : updated
        // Frame keeps the pre-trim wave metadata (label/cap/kind/wavesDone) so
        // Tokenise/BoatFacts Stop can rebuild unfinished current-wave cards the
        // same way PPSR resumePlan does.
        activePlanFrame = BatchWavePlan(
            remaining: rest.map(\.id),
            wavesDone: plan.wavesDone,
            originalTotal: plan.originalTotal,
            label: plan.label,
            cap: plan.cap,
            kind: plan.kind
        )
        BatchWaveStore.save(updated)

        let waveLabel = plan.label
        let waveNumber = plan.nextWaveNumber
        let waveCount = plan.waveCount
        switch plan.kind {
        case .ppsr:
            startRun(
                on: now,
                description: waveLabel,
                wave: waveNumber,
                of: waveCount,
                resumedFrom: resumedFrom
            )
        case .tokenise:
            log(
                "Tokenise wave \(waveNumber) of \(waveCount): \(now.count) card(s)",
                level: .info
            )
            startTokenisationRun(on: now, description: waveLabel)
        case .boatFacts:
            log(
                "BoatFacts wave \(waveNumber) of \(waveCount): \(now.count) card(s)",
                level: .info
            )
            startBoatFactsRun(on: now, description: waveLabel)
        }
    }

    var testingCards: [TestCard] {
        cards.filter { $0.status == .testing }
    }

    // MARK: - How it is going

    /// The recent runs, for the valid-rate figures on the front page.
    var validRateTrend: ValidRateTrend {
        ValidRateTrend(records: batchHistory)
    }

    /// How many settled cards the front page asks for.
    static let recentResultLimit = 5

    /// How many cards have ever reached a verdict.
    var settledCardCount: Int {
        cards.reduce(into: 0) { total, card in
            if card.conclusiveCount > 0 { total += 1 }
        }
    }

    /// The newest handful of verdicts, newest first.
    ///
    /// Ordered on the last *conclusive* attempt rather than the last attempt of any
    /// kind, so a card requeued four times since its verdict does not keep climbing
    /// back to the top of a list of results.
    ///
    /// Written as a bounded insertion rather than `filter` then `sorted` because
    /// this is read from the front page on a list that can be thousands long. A
    /// full sort would evaluate `lastConclusiveAt` — itself a walk of the card's
    /// results — tens of thousands of times to produce five rows.
    var recentlyTestedCards: [TestCard] {
        var best: [(card: TestCard, at: Date)] = []
        best.reserveCapacity(Self.recentResultLimit + 1)

        for card in cards {
            guard let settled = card.lastConclusiveAt else { continue }
            if best.count == Self.recentResultLimit, settled <= best[best.count - 1].at { continue }
            let position = best.firstIndex { settled > $0.at } ?? best.count
            best.insert((card, settled), at: position)
            if best.count > Self.recentResultLimit { best.removeLast() }
        }

        return best.map(\.card)
    }

    /// What the saved cards say about which ranges and banks are worth having.
    ///
    /// One walk over the cards building both groupings at once. This runs on a list
    /// that can be thousands long and is read from the front page, so it must not
    /// be two passes and must not build an observable anything.
    var cardIntelligence: CardIntelligence {
        var binTallies: [String: CohortTally] = [:]
        var bankTallies: [String: CohortTally] = [:]

        for card in cards {
            let isSettled = card.conclusiveCount > 0 || card.boatFactsConclusiveCount > 0
            let isAlive = card.status == .working
            let brand = card.brand.rawValue

            binTallies[card.binPrefix, default: CohortTally()]
                .add(isSettled: isSettled, isAlive: isAlive, brand: brand)

            // What the user typed wins over what the lookup found, matching the
            // filter bar and the exports — one card must not appear under two banks.
            let typedBank = card.billing?.bank ?? ""
            let bank = typedBank.isEmpty ? (card.binData?.issuer ?? "") : typedBank
            guard !bank.isEmpty else { continue }
            bankTallies[bank, default: CohortTally()]
                .add(isSettled: isSettled, isAlive: isAlive, brand: brand)
        }

        return CardIntelligence.make(
            bins: binTallies.map { $0.value.cohort(value: $0.key) },
            banks: bankTallies.map { $0.value.cohort(value: $0.key) }
        )
    }

    /// Cards the app keeps paying to retry without ever getting an answer.
    var stuckCards: [TestCard] {
        cards.filter(\.isStuckInRequeueLoop)
    }

    var activeChecks: [VINCheck] {
        checks.filter { !$0.status.isTerminal }
    }

    /// A look-only photograph of what one lane is showing right now.
    ///
    /// Nothing about the run changes to produce it — the lane's WebView stays
    /// exactly where it is, at exactly the size the report is running at.
    func laneSnapshot(index: Int) async -> UIImage? {
        await engine.laneSnapshot(index: index)
    }

    /// A look-only photograph of the PayWay page being paid on right now, or
    /// nil between cards. Nothing about the payment changes to produce it.
    func waySnapshot() async -> UIImage? {
        await wayRunner.snapshot()
    }

    /// One line saying what the PayWay page shows right now, or nil when
    /// there is no page. Read-only, like the photograph.
    func wayPageSummaryLine() async -> String? {
        await wayRunner.pageSummaryLine()
    }

    /// A look-only photograph of the BoatFacts page being driven right now,
    /// or nil between cards. Nothing about the run changes to produce it.
    func boatFactsSnapshot() async -> UIImage? {
        await boatFactsRunner.snapshot()
    }

    /// One line saying what the BoatFacts page shows right now, or nil when
    /// there is no page. Read-only, like the photograph.
    func boatFactsPageSummaryLine() async -> String? {
        await boatFactsRunner.pageSummaryLine()
    }

    var completedChecks: [VINCheck] {
        checks.filter { $0.status == .completed }
    }

    var failedChecks: [VINCheck] {
        checks.filter { $0.status == .failed }
    }

    var totalSuccessfulCards: Int {
        cards.filter { $0.status == .working }.count
    }

    private func resolveEmail() -> String {
        if useEmailRotation, let rotated = emailRotation.nextEmail() {
            lastUsedEmail = rotated
            return rotated
        }
        lastUsedEmail = testEmail
        return testEmail
    }

    // MARK: - Screenshot storage

    /// Stores a capture, discarding the oldest once the cap is reached.
    ///
    /// Trimmed on every insert rather than in a periodic sweep. At sixty photos the
    /// difference was academic; at three hundred, a sweep that runs "soon" is a
    /// sweep that runs after the memory warning.
    private func storeScreenshot(_ screenshot: DebugScreenshot) {
        debugScreenshots.insert(screenshot, at: 0)
        if debugScreenshots.count > Self.maxStoredScreenshots {
            debugScreenshots.removeLast(debugScreenshots.count - Self.maxStoredScreenshots)
        }
        // Payment photos prove a PayWay result, never a PPSR fail, so they
        // must not be allowed to remove a card.
        if screenshot.kind != .payment {
            purgeVerifiedDeadCard(for: screenshot)
        }
    }

    /// Drops the oldest photos when the system says memory is tight.
    ///
    /// The newest twenty are kept — the ones belonging to whatever is on screen
    /// right now — and the rest go, which is far better than the system killing
    /// the app mid-run and losing all of them along with the run.
    func trimScreenshotsUnderPressure() {
        let keep = 20
        guard debugScreenshots.count > keep else { return }
        let dropped = debugScreenshots.count - keep
        debugScreenshots.removeLast(dropped)
        log("Memory pressure: dropped \(dropped) older result photos", level: .warning)
    }

    /// Rough size of everything held, for display in Settings.
    var screenshotStorageDescription: String {
        "\(debugScreenshots.count) of \(Self.maxStoredScreenshots) kept"
    }

    var screenshotCap: Int { Self.maxStoredScreenshots }

    var logCap: Int { Self.maxStoredLogs }

    /// Warnings and errors currently in the log.
    ///
    /// Surfaced on the Activity row in Settings and on the dashboard badge so a
    /// problem is visible without opening the log to look for one.
    var logProblemCount: Int {
        globalLogs.reduce(into: 0) { total, entry in
            if entry.level == .warning || entry.level == .error { total += 1 }
        }
    }

    /// Runs the launch connection check, at most once per view model.
    ///
    /// The front page used to run this from `.task`, which fires again on every
    /// return to the tab. Each run builds a web view and loads a page with up to
    /// a 30 second timeout, so a few taps around the tab bar left several live
    /// web content processes overlapping. It is now a launch check plus the two
    /// deliberate ways to ask for it: pull to refresh, and the status pill.
    func runLaunchConnectionCheckIfNeeded() async {
        guard !hasRunLaunchConnectionCheck else { return }
        hasRunLaunchConnectionCheck = true
        await testConnection()
    }

    /// How long ago the connection was last checked, for the status pill.
    private(set) var lastConnectionCheck: Date?

    private var hasRunLaunchConnectionCheck = false
    private var isTestingConnection = false

    func testConnection() async {
        // One at a time. Two of these racing each other means two web views, two
        // diagnostic runs sharing one service's step name, and a status pill
        // reporting whichever finished last rather than what is true.
        guard !isTestingConnection else { return }
        isTestingConnection = true
        defer {
            isTestingConnection = false
            lastConnectionCheck = Date()
        }

        connectionStatus = .connecting

        // Revalidate immediately before the test. With Strict off this reports
        // the live route rather than refusing, so the test tells you what the app
        // would actually do right now instead of what it would prefer to do.
        do {
            let stamp = try await network.authorizeTraffic()
            syncNetworkSessionFromController()
            if !stamp.isPreferred {
                log("Testing over the phone's own network — \(stamp.mode.displayName) is not available right now", level: .warning)
            }
        } catch {
            connectionStatus = .error
            let reason = error.localizedDescription
            log("Connection test skipped: \(reason)", level: .error)
            lastHealthCheck = (healthy: false, detail: reason)
            return
        }

        log("Testing connection to \(PPSRWebSession.targetURL.absoluteString)...")

        let quickCheck = await diagnostics.quickHealthCheck()
        lastHealthCheck = quickCheck

        if !quickCheck.healthy {
            connectionStatus = .error
            log("Quick health check failed: \(quickCheck.detail)", level: .error)
            log("Running full diagnostics to identify the issue...", level: .warning)
            await runFullDiagnostic()

            if let report = diagnosticReport, !report.overallHealthy {
                if !autoHealAttempted {
                    autoHealAttempted = true
                    log("Attempting auto-heal...", level: .info)
                    await attemptAutoHeal(report: report)
                }
            }
            return
        }

        log("Quick health check passed: \(quickCheck.detail)", level: .success)

        // Leaving the screen cancels the enclosing task; stop before standing up
        // a web view nobody is waiting on.
        guard !Task.isCancelled else {
            connectionStatus = .disconnected
            return
        }

        let session = PPSRWebSession()
        // A health probe should see exactly what a report would see, so it takes
        // the next identity and the current shields — without consuming a
        // rotation slot a real report is owed.
        session.adoptIdentity(BrowserIdentitySettings.shared.peekIdentity())
        await session.adoptProtection(TrackingProtectionSettings.shared.level)
        await session.setUp()
        defer { session.tearDown() }

        let load = await session.loadPage(timeout: 30)
        guard case .loaded = load else {
            connectionStatus = .error
            let errorDetail = session.lastNavigationError ?? "Unknown error"
            let httpCode = session.lastHTTPStatusCode.map { " (HTTP \($0))" } ?? ""
            log("WebView page load failed: \(errorDetail)\(httpCode)", level: .error)
            notifications.sendConnectionFailure(detail: "Page load failed: \(errorDetail)")

            log("Running full diagnostics...", level: .warning)
            await runFullDiagnostic()
            return
        }

        let pageTitle = await session.getPageTitle()
        log("Page loaded: \(pageTitle)")

        let structure = await session.dumpPageStructure()
        lastDiagnostics = structure
        log("DOM structure captured (\(structure.count) chars)")

        let verification = await session.verifyFieldsExist()
        // A live page with fields is proof the site is serving us again —
        // retire any cooldown and the diagnostics card a past failure left.
        if verification.found > 0 {
            CooldownController.shared.clear()
            diagnosticReport = nil
        }
        if verification.found == 6 {
            connectionStatus = .connected
            consecutiveConnectionFailures = 0
            autoHealAttempted = false
            log("Connected — all 6 form fields verified on live PPSR page", level: .success)
        } else if verification.found > 0 {
            connectionStatus = .connected
            consecutiveConnectionFailures = 0
            log("Connected — found \(verification.found)/6 fields. Missing: \(verification.missing.joined(separator: ", "))", level: .warning)
        } else {
            connectionStatus = .connected
            log("Connected to page but 0/6 fields found — page may use dynamic rendering", level: .warning)

            let iframes = await session.checkForIframes()
            if iframes > 0 {
                log("Detected \(iframes) iframe(s) on page — fields may be inside iframe", level: .warning)
            }

            log("Waiting 3s for dynamic JS to render...")
            try? await Task.sleep(for: .seconds(3))
            let retryVerification = await session.verifyFieldsExist()
            if retryVerification.found > 0 {
                log("After wait: found \(retryVerification.found)/6 fields", level: .success)
            } else {
                log("Still 0 fields after wait — check page structure in diagnostics", level: .error)
            }
        }
    }

    func runFullDiagnostic() async {
        isDiagnosticRunning = true
        log("Starting full connection diagnostic...")
        let report = await diagnostics.runFullDiagnostic()
        diagnosticReport = report
        isDiagnosticRunning = false

        for step in report.steps {
            let level: LogEntry.Level
            switch step.status {
            case .passed:
                level = .success
            case .failed:
                level = .error
            case .warning:
                level = .warning
            default:
                level = .info
            }
            let latencyStr = step.latencyMs.map { " (\($0)ms)" } ?? ""
            log("[\(step.status.rawValue.uppercased())] \(step.name): \(step.detail)\(latencyStr)", level: level)
        }

        log("Recommendation: \(report.recommendation)", level: report.overallHealthy ? .info : .warning)
    }

    private func attemptAutoHeal(report: DiagnosticReport) async {
        let failedSteps = report.steps.filter { $0.status == .failed }

        // Auto-heal never changes browser identity, DNS mode, or the chosen
        // route. What it can do without lying is pace: a server that refused,
        // challenged, or timed out gets a cooldown, and the next run starts
        // fewer new checks until the evidence improves.
        for step in failedSteps {
            switch step.name {
            case "System DNS":
                log("Auto-heal: system DNS failed — the Encrypted DNS route is the direct fix, in Connection", level: .info)

            case "HTTPS Reachability":
                if step.detail.contains("403") || step.detail.contains("blocked") {
                    log("Auto-heal: the server is refusing requests — cooling down instead of spoofing an identity", level: .info)
                    CooldownController.shared.note(duration: 180, reason: "Access denied")
                } else if step.detail.contains("timed out") {
                    log("Auto-heal: connection timing out — bounded backoff for new checks", level: .info)
                    CooldownController.shared.note(duration: 30, reason: "Connection loss")
                }

            case "Page Content":
                if step.detail.contains("challenge") || step.detail.contains("CAPTCHA") {
                    log("Auto-heal: a human check is required — cooling down, a human is the only fix", level: .info)
                    CooldownController.shared.note(duration: 120, reason: "Challenge required")
                }

            default:
                break
            }
        }

        log("Auto-heal complete — retesting connection...", level: .info)
        try? await Task.sleep(for: .seconds(2))
        await testConnection()
    }

    func addCardFromPipeFormat(_ input: String) {
        smartImportCards(input)
    }

    func smartImportCards(_ input: String) {
        let report = readPastedCards(input)
        for line in report.unreadable {
            let reason = line.issue?.message ?? "could not be read"
            log("Line \(line.lineNumber) skipped — \(reason): \(line.text)", level: .warning)
        }
        guard !report.readable.isEmpty else {
            if report.hasContent {
                if report.excludedNonCardCount > 0 {
                    log("0 cards parsed (\(report.excludedNonCardCount) non-card item(s) excluded)", level: .info)
                } else {
                    log("No cards found. Supports pipe, colon, comma, semicolon, space and tab separators", level: .warning)
                }
            }
            return
        }
        importReadCards(
            report.importable,
            fromLineCount: report.lines.count,
            parsedCardCount: report.parsedCardCount,
            excludedNonCardCount: report.excludedNonCardCount
        )
    }

    /// Reads a paste without saving anything, for review before it is committed.
    ///
    /// Repeats are resolved against the saved cards here rather than in the view, so
    /// the count shown on the paste screen is the count that will actually be added.
    func readPastedCards(_ input: String) -> PasteCardReport {
        CardLineParser.read(
            input,
            existingNumbers: savedCardNumbers,
            failedNumbers: previouslyFailedNumbers
        )
    }

    /// Every saved card number, for reading a paste off the main thread.
    ///
    /// Handed out as a value so a long paste can be parsed in the background without
    /// reaching back into the card list while it does.
    var savedCardNumbers: Set<String> {
        Set(cards.map(\.number))
    }

    /// Saves lines that have already been read, and reports how many were added.
    ///
    /// - Parameter fromLineCount: How many lines the paste held, for the activity
    ///   log, so a partial import is recorded as partial.
    @discardableResult
    func importReadCards(
        _ parsed: [ParsedCardLine],
        fromLineCount: Int? = nil,
        parsedCardCount: Int? = nil,
        excludedNonCardCount: Int = 0
    ) -> Int {
        guard !parsed.isEmpty else { return 0 }

        var existingNumbers = Set(cards.map(\.number))
        var addedCards: [TestCard] = []

        // A five-thousand-line paste would otherwise write five thousand log entries,
        // which costs more than the import itself and buries the summary that matters.
        let logsEachCard = parsed.count <= Self.maxPerCardImportLogs
        var skippedDuplicates = 0
        var excludedInvalid = excludedNonCardCount

        for entry in parsed {
            guard Luhn.isValid(entry.number) else {
                excludedInvalid += 1
                continue
            }
            if existingNumbers.contains(entry.number) {
                if logsEachCard {
                    log("Skipped duplicate: \(entry.brand.rawValue) \(entry.number)", level: .warning)
                }
                skippedDuplicates += 1
                continue
            }
            existingNumbers.insert(entry.number)
            var info = CardImportInfo()
            info.sourceName = "Pasted"
            info.failsChecksum = false
            if entry.didReorderExpiry {
                info.warnings.append(
                    "Expiry was written year first, so it was read as \(entry.formattedExpiry)."
                )
            }
            let card = TestCard(
                number: entry.number,
                expiryMonth: entry.month,
                expiryYear: entry.year,
                cvv: entry.cvv,
                // Only a labelled block carries any of this; a bare
                // `number|mm|yy|cvv` line has nothing to give. Kept rather than
                // dropped because the name, address and phone are exactly what
                // the user has to type into somebody else's checkout form next.
                billing: entry.billing,
                importInfo: info
            )
            addedCards.append(card)
            if logsEachCard {
                log("Added \(card.brand.rawValue) \(card.number) exp \(card.formattedExpiry)")
            }
        }

        // One insert rather than one per card, so the list, the dashboard tallies and
        // the filters all see the new cards in a single pass.
        stampImportOrder(addedCards)
        cards.insert(contentsOf: addedCards, at: 0)

        if !addedCards.isEmpty {
            let totalParsed = parsedCardCount ?? fromLineCount ?? addedCards.count
            var summary = "Paste import: \(totalParsed) card(s) parsed \u{2022} \(addedCards.count) added"
            if excludedInvalid > 0 {
                summary += " \u{2022} \(excludedInvalid) non-card/non-Luhn excluded"
            }
            log(summary, level: .success)
            if !logsEachCard, skippedDuplicates > 0 {
                log("\(skippedDuplicates) duplicate(s) skipped", level: .warning)
            }
            fillBINDetails(for: addedCards)
        }
        applyAutoDedupeIfEnabled()
        persistCards()
        testImportedIfAsked(addedCards.map(\.id), source: "pasted")
        return addedCards.count
    }

    /// How many cards an import will narrate one line at a time before summarising.
    private static let maxPerCardImportLogs = 200

    /// Looks up card details for freshly imported cards, in the background.
    ///
    /// Paced by the lookup service and saved as it goes, so a five-thousand-card
    /// import is usable immediately and its details fill in behind it rather than
    /// arriving all at once at the end — or not at all if the app is closed first.
    /// Cancelled by the next import, so two large imports cannot fight each other.
    private func fillBINDetails(for imported: [TestCard]) {
        binFillTask?.cancel()
        binFillTask = Task { [weak self] in
            var sinceSave = 0
            for card in imported {
                if Task.isCancelled { break }
                await card.loadBINData()
                sinceSave += 1
                guard sinceSave >= 200 else { continue }
                sinceSave = 0
                self?.persistCards()
            }
            self?.persistCards()
        }
    }

    /// Commits reviewed spreadsheet rows to storage.
    ///
    /// The staged rows have already been normalised, repaired and flagged by the
    /// import pipeline, so this only converts and saves them. Billing details ride
    /// along as reference data and never reach the automation, which continues to
    /// resolve its email from the rotation list.
    func importStagedCards(
        _ staged: [StagedCard],
        sourceName: String,
        parsedCardCount: Int? = nil,
        excludedNonCardCount: Int = 0
    ) {
        guard !staged.isEmpty else { return }

        var existingNumbers = Set(cards.map(\.number))
        var addedCards: [TestCard] = []
        var repairedCount = 0
        var flaggedCount = 0
        var duplicateCount = 0
        var excludedInvalid = excludedNonCardCount

        addedCards.reserveCapacity(staged.count)

        for row in staged {
            guard Luhn.isValid(row.number) else {
                excludedInvalid += 1
                continue
            }
            // A duplicate reaching this point means the user chose to keep it, so it
            // is imported and counted rather than skipped.
            if existingNumbers.contains(row.number) { duplicateCount += 1 }
            existingNumbers.insert(row.number)

            if row.didRepairCheckDigit { repairedCount += 1 }
            if row.hasWarnings { flaggedCount += 1 }
            addedCards.append(row.makeCard(sourceName: sourceName))
        }

        stampImportOrder(addedCards)
        cards.insert(contentsOf: addedCards, at: 0)

        let totalParsed = parsedCardCount ?? addedCards.count
        var summary = "Imported \(addedCards.count) card(s) from \(sourceName) (\(totalParsed) parsed)"
        if excludedInvalid > 0 { summary += " \u{2022} \(excludedInvalid) non-card/non-Luhn excluded" }
        if repairedCount > 0 { summary += " \u{2022} \(repairedCount) repaired" }
        if flaggedCount > 0 { summary += " \u{2022} \(flaggedCount) flagged" }
        if duplicateCount > 0 { summary += " \u{2022} \(duplicateCount) duplicate" }
        log(summary, level: .success)

        if repairedCount > 0 {
            log(
                "\(repairedCount) card(s) had the last digit rebuilt after Excel zeroed it",
                level: .warning
            )
        }
        if flaggedCount > 0 {
            log("\(flaggedCount) card(s) imported with warnings \u{2014} check before testing", level: .warning)
        }

        fillBINDetails(for: addedCards)
        applyAutoDedupeIfEnabled()
        persistCards()
        testImportedIfAsked(addedCards.map(\.id), source: sourceName)
    }

    /// Stamps a freshly imported batch so the file's own order survives sorting.
    ///
    /// Two jobs in one pass. The batch is pushed to the front of `cards`, which
    /// settles the lists that read the array directly — but every date-ordered
    /// list sorts on `addedAt`, and cards built in one loop share a timestamp to
    /// the microsecond. That left any newest-first sort free to shuffle a
    /// five-hundred-row spreadsheet into an order the file never had. Giving each
    /// row a slightly older stamp than the one above it makes the sort agree with
    /// the array, so row one of the spreadsheet is row one on screen either way.
    ///
    /// The stamps themselves live in `ImportOrderStamp`, so the rule can be
    /// checked directly rather than inferred from what a list looks like after
    /// an import.
    private func stampImportOrder(_ imported: [TestCard], at moment: Date = Date()) {
        let stamps = ImportOrderStamp.dates(count: imported.count, from: moment)
        for (card, stamp) in zip(imported, stamps) {
            card.overrideAddedAt(stamp)
        }
    }

    /// Rolls a finished import straight into a run, when that was asked for.
    ///
    /// Deliberately only the cards that just arrived. Someone who imports twelve
    /// cards on top of four hundred untested ones asked for the twelve to be
    /// tested; quietly starting four hundred and twelve paid searches would be an
    /// expensive way to be helpful.
    ///
    /// Called after `persistCards()` on both paths, so the cards are saved before
    /// anything starts using them — and after the dedupe pass, so a card that was
    /// just removed as a duplicate is never queued. Ids that no longer resolve are
    /// dropped by `testCards(ids:)` rather than checked again here.
    private func testImportedIfAsked(_ ids: [String], source: String) {
        guard startsTestingAfterImport, !ids.isEmpty else { return }
        guard !isRunning else {
            log(
                "\(ids.count) card(s) imported from \(source) while a run was already going — they are in the queue, waiting",
                level: .warning
            )
            return
        }
        // Starting a run replaces whatever was parked, which is true of every run
        // but is worth saying out loud when the run was not started by a press.
        if hasParkedWork {
            log(
                "Testing the imported cards clears the \(parkedCardCount) card(s) parked from an earlier run — those cards stay in the queue",
                level: .warning
            )
        }
        log("Start testing on import is on — running \(ids.count) freshly imported card(s)", level: .info)
        testCards(ids: ids, description: "imported cards")
    }

    func deleteCard(_ card: TestCard) {
        moveToRemoved([card], reason: .userDeleted)
        log("Removed \(card.brand.rawValue) card: \(card.number)")
    }

    /// Removes several cards in one pass.
    func deleteCards(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        moveToRemoved(cards.filter { ids.contains($0.id) }, reason: .userDeleted)
        log("Removed \(ids.count) card(s)", level: .info)
    }

    // MARK: - The Removed list

    /// Takes cards out of the library and puts them on the Removed list.
    ///
    /// The one path out of the library. Nothing in this app deletes a card
    /// outright any more: a verdict can be wrong, and a card that is gone cannot
    /// be re-run to find out.
    private func moveToRemoved(_ leaving: [TestCard], reason: CardRemovalReason) {
        guard !leaving.isEmpty else { return }
        let ids = Set(leaving.map(\.id))
        cards.removeAll { ids.contains($0.id) }
        pruneQueueOrdering(afterRemoving: ids)

        let entries = leaving.map { RemovedCard(card: $0, reason: reason) }
        removedCards.insert(contentsOf: entries, at: 0)
        if removedCards.count > PersistenceService.removedCardLimit {
            removedCards = Array(removedCards.prefix(PersistenceService.removedCardLimit))
        }
        persistence.saveRemovedCards(removedCards)

        // Emptying the library on purpose is allowed; emptying it by accident is
        // what the storage guard exists to refuse.
        persistCards(allowingEmptyLibrary: true)
    }

    /// Puts a removed card back in the library, untested.
    func restoreRemovedCard(_ entry: RemovedCard) {
        guard !cards.contains(where: { CardDigits.sameNumber($0.number, entry.card.number) }) else {
            log("\(entry.card.brand.rawValue) \(entry.card.number) is already in the library", level: .warning)
            removedCards.removeAll { $0.id == entry.id }
            persistence.saveRemovedCards(removedCards)
            return
        }
        entry.card.status = .untested
        cards.insert(entry.card, at: 0)
        removedCards.removeAll { $0.id == entry.id }
        persistence.saveRemovedCards(removedCards)
        log("Restored \(entry.card.brand.rawValue) \(entry.card.number) from Removed", level: .success)
        persistCards()
    }

    /// Puts every removed card back.
    func restoreAllRemovedCards() {
        let entries = removedCards
        guard !entries.isEmpty else { return }
        for entry in entries.reversed() {
            guard !cards.contains(where: { CardDigits.sameNumber($0.number, entry.card.number) }) else { continue }
            entry.card.status = .untested
            cards.insert(entry.card, at: 0)
        }
        removedCards.removeAll()
        persistence.saveRemovedCards(removedCards)
        log("Restored \(entries.count) card(s) from Removed", level: .success)
        persistCards()
    }

    /// Deletes one removed card for good.
    func deleteRemovedCardPermanently(_ entry: RemovedCard) {
        removedCards.removeAll { $0.id == entry.id }
        persistence.saveRemovedCards(removedCards)
        log("Deleted \(entry.card.brand.rawValue) \(entry.card.number) permanently", level: .warning)
    }

    /// Empties the Removed list for good.
    func emptyRemovedCards() {
        let count = removedCards.count
        guard count > 0 else { return }
        removedCards.removeAll()
        persistence.saveRemovedCards(removedCards)
        log("Emptied the Removed list — \(count) card(s) deleted permanently", level: .warning)
    }

    /// Returns the given cards to the queue.
    func requeueCards(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var count = 0
        for card in cards where ids.contains(card.id) {
            card.status = .untested
            count += 1
        }
        log("Requeued \(count) card(s) for testing", level: .info)
        persistCards()
    }

    func restoreCard(_ card: TestCard) {
        card.status = .untested
        log("Restored \(card.brand.rawValue) \(card.number) to untested")
        persistCards()
    }

    func purgeDeadCards() {
        let leaving = deadCards
        guard !leaving.isEmpty else { return }
        moveToRemoved(leaving, reason: .deadSweep)
        log("Moved \(leaving.count) dead card(s) to Removed")
    }

    // MARK: - Duplicates

    /// Cards that share a number with another card, minus the copy worth keeping.
    ///
    /// The keeper is the copy with the most conclusive tests — that is where the
    /// paid searches went — and the oldest wins a tie, so the original entry
    /// survives rather than whichever import ran last.
    var duplicateCardIDsToRemove: Set<String> {
        var byNumber: [String: [TestCard]] = [:]
        for card in cards {
            byNumber[card.number, default: []].append(card)
        }

        var doomed = Set<String>()
        for (_, group) in byNumber where group.count > 1 {
            let ranked = group.sorted { lhs, rhs in
                if lhs.conclusiveCount != rhs.conclusiveCount {
                    return lhs.conclusiveCount > rhs.conclusiveCount
                }
                if lhs.totalTests != rhs.totalTests {
                    return lhs.totalTests > rhs.totalTests
                }
                return lhs.addedAt < rhs.addedAt
            }
            for card in ranked.dropFirst() {
                doomed.insert(card.id)
            }
        }
        return doomed
    }

    /// How many cards a Remove Duplicates would delete right now.
    var duplicateCardCount: Int {
        duplicateCardIDsToRemove.count
    }

    /// Removes every duplicate, keeping the copy with the most test history.
    ///
    /// - Returns: How many cards were removed.
    @discardableResult
    func removeDuplicateCards(silent: Bool = false) -> Int {
        let doomed = duplicateCardIDsToRemove
        guard !doomed.isEmpty else {
            if !silent { log("No duplicate cards found", level: .info) }
            return 0
        }

        // Soft-delete only (DeletePolicy): hard-delete skipped Removed and left
        // orphan IDs in double-check / death-certificate / manual queue order.
        let leaving = cards.filter { doomed.contains($0.id) }
        moveToRemoved(leaving, reason: DeletePolicy.duplicateRemovalReason)
        log("Removed \(doomed.count) duplicate card(s) — kept the copy with the most test history", level: .success)
        return doomed.count
    }

    /// Drops duplicates as they arrive, when the setting is on.
    ///
    /// Called at the end of both import paths so a spreadsheet and a paste behave
    /// identically, and anything that slipped through earlier is cleared too.
    private func applyAutoDedupeIfEnabled() {
        guard autoRemoveDuplicates else { return }
        let removed = removeDuplicateCards(silent: true)
        if removed > 0 {
            log("Auto Remove Duplicates: dropped \(removed) card(s) on import", level: .info)
        }
    }

    func clearDebugScreenshots() {
        let count = debugScreenshots.count
        debugScreenshots.removeAll()
        log("Cleared \(count) debug screenshots")
    }

    func correctResult(for screenshot: DebugScreenshot, override: UserResultOverride) {
        screenshot.userOverride = override

        guard screenshot.kind != .payment else { return }

        guard let card = cards.first(where: { $0.id == screenshot.cardId }) else {
            log("Correction: could not find card \(screenshot.cardDisplayNumber)", level: .warning)
            return
        }

        let isPass = override == .markedPass
        card.applyCorrection(success: isPass)

        let label = isPass ? "PASS" : "FAIL"
        log("Debug correction: \(card.brand.rawValue) \(card.number) marked as \(label) by user", level: isPass ? .success : .error)
        persistCards()

        // A manual fail is the same evidence a captured fail is: remove when asked.
        if !isPass {
            purgeVerifiedDeadCard(card, reason: .manualFail)
        }
    }

    /// Deletes a dead card whose screenshot has just confirmed a fail, when the
    /// setting is on. Working cards are never touched by this path.
    ///
    /// A fail only removes a card when its photo can stand behind it: either the
    /// origin record holds up, or you looked at the photo and marked it yourself.
    /// An unproven fail is left in place to be reviewed rather than acted on —
    /// deleting a card on the strength of a photo that cannot be traced to a real
    /// result page is the one mistake here that cannot be undone.
    private func purgeVerifiedDeadCard(for screenshot: DebugScreenshot) {
        guard autoPurgeVerifiedDead, screenshot.effectiveResult == .markedFail else { return }
        guard let card = cards.first(where: { $0.id == screenshot.cardId }) else { return }
        // While the card is still mid-check, queued for tokenise confirmation, or
        // waiting on a second-register death certificate, removal waits until the
        // verdict settles. Certain-dead (3/4) is required — a single screenshot
        // alone never removes a card forever.
        guard card.status == .dead,
              card.isCertainDead,
              !pendingDoubleCheckIDs.contains(card.id),
              !pendingDeathCertificateIDs.contains(card.id) else { return }
        guard screenshot.canJustifyCardRemoval else {
            log(
                "Kept \(card.brand.rawValue) \(card.number) — the fail photo could not be traced to a result page, so it needs your review",
                level: .warning
            )
            return
        }
        purgeVerifiedDeadCard(card)
    }

    private func purgeVerifiedDeadCard(_ card: TestCard, reason: CardRemovalReason = .verifiedFail) {
        guard autoPurgeVerifiedDead,
              card.status == .dead,
              card.isCertainDead,
              !pendingDoubleCheckIDs.contains(card.id),
              !pendingDeathCertificateIDs.contains(card.id) else { return }
        moveToRemoved([card], reason: reason)
        log(
            "Moved \(card.brand.rawValue) \(card.number) to Removed — \(DeathCertaintyPolicy.snapshot(for: card).summary)",
            level: .info
        )
    }

    /// Evaluates `autoPurgeVerifiedDead` after a fail verdict has settled onto the card.
    ///
    /// Requires DeathCertaintyPolicy (3/4 systems) plus a traceable fail screenshot.
    private func purgeDeadCardIfSettledWithProof(_ card: TestCard) {
        guard autoPurgeVerifiedDead,
              card.status == .dead,
              card.isCertainDead,
              // A card waiting in Verify is contradicted, not settled: the bank
              // accepted it after this very register failed it, so no screenshot
              // from this attempt is proof of anything.
              !card.needsPayWayVerify,
              !pendingDoubleCheckIDs.contains(card.id),
              !pendingDeathCertificateIDs.contains(card.id) else { return }
        guard let failShot = debugScreenshots.first(where: {
            $0.cardId == card.id && $0.kind != .payment && $0.effectiveResult == .markedFail
        }) else { return }
        purgeVerifiedDeadCard(for: failShot)
    }

    /// Moves cards that just crossed the 3/4 certain-dead bar to Removed when
    /// the setting is on.
    private func purgeCertainDeadIfReady(_ card: TestCard) {
        card.sealAsCertainDeadIfReady()
        guard card.isCertainDead else { return }
        pendingDeathCertificateIDs.remove(card.id)
        purgeVerifiedDeadCard(card)
    }

    func resetScreenshotOverride(_ screenshot: DebugScreenshot) {
        screenshot.userOverride = .none
        log("Reset override for screenshot at \(screenshot.formattedTime)")
    }

    func requeueCardFromScreenshot(_ screenshot: DebugScreenshot) {
        guard let card = cards.first(where: { $0.id == screenshot.cardId }) else {
            log("Requeue: could not find card \(screenshot.cardDisplayNumber)", level: .warning)
            return
        }
        card.status = .untested
        log("Requeued \(card.brand.rawValue) \(card.number) for retesting", level: .info)
        persistCards()
    }

    func testSingleCard(_ card: TestCard) {
        if tokeniseModeActive {
            // Tokenisation talks to an Australian payment service that does not
            // care where the phone is, so it is deliberately never gated on the
            // exit country — no check, no popup, no delay.
            tokeniseSingleCard(card)
            return
        }
        if boatFactsModeActive {
            // Same reasoning: the hull report is bought from an Australian
            // register, and a $15 spend has been asked for by name.
            startBoatFactsRun(on: [card], description: "single card")
            return
        }
        warnAboutExitCountry { [weak self] in
            self?.beginSingleCardTest(card)
        }
    }

    /// The row buttons' single entry: runs one card on its own through the
    /// system the button names, whatever mode the bars happen to be in.
    ///
    /// Every card row on every screen carries a PPSR button and a PayWay
    /// button; both land here. A one-card run behaves like any other run —
    /// same logs, same evidence, same guards — and a run already in progress
    /// is told to the user rather than silently swallowed.
    func runSingleCard(_ card: TestCard, mode: CardRunMode, amount: WayAmount? = nil) {
        guard !isBusyRunning else {
            log(
                "A run is already in progress — \(card.brand.rawValue) \(CardDigits.grouped(card.number)) waits for it to end",
                level: .warning
            )
            return
        }
        switch mode {
        case .ppsr:
            log(
                "Testing one card via PPSR: \(card.brand.rawValue) \(CardDigits.grouped(card.number))",
                level: .info
            )
            warnAboutExitCountry { [weak self] in
                self?.beginSingleCardTest(card)
            }
        case .tokenise:
            tokeniseSingleCard(card)
        case .way:
            let chosen = amount ?? wayAmount
            log(
                "Paying one card via PayWay (\(chosen.label)): \(card.brand.rawValue) \(CardDigits.grouped(card.number))",
                level: .info
            )
            startWayRun(on: [card], description: "single card", amount: amount)
        case .boatFacts:
            log(
                "Buying one BoatFacts report (\(BoatFactsRunner.amountLabel)): \(card.brand.rawValue) \(CardDigits.grouped(card.number))",
                level: .info
            )
            startBoatFactsRun(on: [card], description: "single card")
        }
    }

    /// Pays one card from the Needs PayWay Verify list, at the $20 the list
    /// defaults to.
    ///
    /// The amount is fixed here on purpose: a verify payment is a small
    /// confirm-or-deny charge, not the run amount the mode bar happens to
    /// show. What it settles — the return to Working, the remembered range —
    /// happens in `finishWayRun` when the records land. PayWay is strictly
    /// single-item on demand, so this is one card and only ever one card.
    func runVerifyPayWay(on card: TestCard) {
        guard !isBusyRunning else {
            log("A run is already in progress", level: .warning)
            return
        }
        let settlementNote: String
        switch card.verifyFailedRegister {
        case .ppsr:
            settlementNote = "a paid payment returns the card to Working and marks BIN \(card.binPrefix) not compatible with PPSR"
        case .boatFacts:
            settlementNote = "a paid payment returns the card to Working and marks BIN \(card.binPrefix) not compatible with BoatFacts"
        case nil:
            settlementNote = "a paid payment returns the card to Working"
        }
        log("PayWay verify at \(WayAmount.twenty.label): \(settlementNote)", level: .info)
        startWayRun(on: [card], description: "PayWay verify", amount: .twenty)
    }

    private func beginSingleCardTest(_ card: TestCard) {
        // The card is claimed first, before anything else can be decided.
        //
        // This used to ask "is one already running?", then set the card testing,
        // then increment the count inside a `Task` — so two taps a fraction of a
        // second apart both passed the guard and both paid for a check of the
        // same card. Claiming the card is the check now: the second tap finds it
        // already testing and stops.
        guard card.status != .testing else { return }
        guard !isDoubleChecking else {
            log("A tokenise confirmation pass is still running — wait for it to end", level: .warning)
            return
        }
        guard !isRunning || activeTestCount < runConcurrency else {
            log("Max concurrency reached", level: .warning)
            return
        }

        let vin = VINGenerator.generate()
        let email = resolveEmail()
        card.status = .testing
        // Counted here rather than inside the task, for the same reason: the
        // concurrency guard above has to see this check before the next tap
        // reaches it.
        activeTestCount += 1
        // Claim the run synchronously so PayWay / BoatFacts cannot start in the
        // gap before the Task body sets isRunning.
        isRunning = true
        backgroundActivity.setKeepScreenAwake(true)

        let check = VINCheck(
            vin: vin,
            email: email,
            card: card,
            // Placeholder only — the engine claims a lane from the pool and
            // writes the real slot onto the check before the navigation starts.
            sessionIndex: 0
        )
        check.batchPosition = checks.count + 1
        checks.insert(check, at: 0)

        singleCardTask = Task { [weak self] in
            guard let self else { return }
            configureEngine()
            let outcome = await engine.runCheck(check, timeout: testTimeout)
            activeTestCount -= 1

            // Only when there is no batch behind this check. Set before
            // `handleOutcome` so an immediate second opinion that rescues the
            // card finds `isRunning == false` and can start the re-check.
            if activeTestCount == 0, batchTask == nil {
                isRunning = false
                backgroundActivity.setKeepScreenAwake(false)
                // A lone check owns no batch, so its lane dies with it.
                engine.tearDownLanes()
            }

            // Stop Now cancels `singleCardTask`; the engine surfaces that as a
            // cut-off outcome, which `handleOutcome` records so the card is not
            // left stuck in `.testing`.
            handleOutcome(outcome, card: card, check: check, vin: vin)
            persistCards()
        }
    }

    private func configureEngine() {
        engine.maxConcurrency = maxConcurrency
        engine.debugMode = debugMode
        engine.screenshotCropRect = screenshotCropRect
        engine.stallPolicy = stallPolicy
        engine.freshSessionPerReport = freshSessionPerReport

        // Every erase reports itself here, awaited or detached, so the run log
        // can confirm the wipe happened. Counts only — no host, no card, no
        // page wording. Set on each configure because the receipt hook is the
        // single reporting path for all four endings.
        IncognitoShredder.shared.onReceipt = { [weak self] receipt in
            self?.log(receipt.summary, level: receipt.didConfirm ? .info : .warning)
        }
    }

    /// Applies one finished check to its card.
    ///
    /// - Returns: True when the card was put back into the queue of the run in
    ///   progress and will produce another attempt before the run ends.
    @discardableResult
    private func handleOutcome(_ outcome: CheckOutcome, card: TestCard, check: VINCheck, vin: String) -> Bool {
        let duration = check.duration ?? 0
        // What actually carried the attempt, not what the mode says now: the route
        // may well have recovered between the page load and this line.
        let route = check.route
        let timeline = check.timeline

        // A cut-off is the user's own doing and already registered as the hold
        // fired; a dozen requeue pulses on top of it would only be noise.
        if outcome != .cancelled {
            pulse(RunPulse.kind(for: outcome))
        }

        switch outcome {
        case .pass:
            // Read before the result lands: `recordResult` clears the verify
            // flag on a pass, and the settlement below needs to know it was up.
            let wasWaitingForVerify = card.needsPayWayVerify
            let failedRegister = card.verifyFailedRegister
            card.recordResult(success: true, vin: vin, duration: duration, error: nil, route: route, timeline: timeline, outcome: outcome.rawValue)
            settlePPSRVerifyLeg(card, wasWaitingForVerify: wasWaitingForVerify, failedRegister: failedRegister, success: true)
            settlePPSRDeathCertificateLeg(card, success: true)
            log("\(card.brand.rawValue) \(card.number) — PASSED (\(check.formattedDuration))", level: .success)
            consecutiveUnusualFailures = 0
            consecutiveConnectionFailures = 0
            // A pass gets the same second opinion a fail does — the bank's answer
            // is the confirmation either way, and a pass the bank declines is
            // exactly as worth doubting as a fail it accepts.
            notePassForConfirmation(card, startNow: batchTask == nil)

        case .failInstitution:
            // Read before the result lands, for the same reason the pass case
            // reads it: the flag is the card's membership of Verify.
            let wasWaitingForVerify = card.needsPayWayVerify
            let failedRegister = card.verifyFailedRegister
            card.recordResult(success: false, vin: vin, duration: duration, error: check.errorMessage, route: route, timeline: timeline, outcome: outcome.rawValue)
            settlePPSRVerifyLeg(card, wasWaitingForVerify: wasWaitingForVerify, failedRegister: failedRegister, success: false)
            settlePPSRDeathCertificateLeg(card, success: false)
            log("\(card.brand.rawValue) \(card.number) — FAILED: institution detected", level: .error)
            consecutiveUnusualFailures = 0
            consecutiveConnectionFailures = 0
            // A fail is exactly the verdict worth questioning, so it is noted for
            // a second opinion before anything else happens to the card — unless
            // it landed on a card already waiting in Verify: the bank's acceptance
            // that put it there is still the newest word, and one fail on the
            // alternative register does not overturn it. The $20 payment or the
            // user settles from here.
            if !wasWaitingForVerify {
                noteFailForDoubleCheck(card, startNow: batchTask == nil)
            }
            purgeDeadCardIfSettledWithProof(card)

        case .resultUnreadable, .connectionFailure, .forbiddenAccess, .rateLimited,
             .challengeRequired, .consentRequired, .maintenance, .serverError,
             .redirectBlocked, .changedForm, .fieldMissing, .fieldValueRejected,
             .submitNotSent, .routeUnavailable, .timeout, .cancelled:
            let reason: String
            switch outcome {
            case .timeout: reason = "timed out after \(Int(testTimeout))s"
            case .cancelled: reason = "cut off before finishing"
            case .connectionFailure:
                reason = "connection failure"
                consecutiveConnectionFailures += 1
                if consecutiveConnectionFailures >= 3 {
                    log("3+ consecutive connection failures — auto-running diagnostics", level: .error)
                    Task {
                        await runFullDiagnostic()
                    }
                }
            case .forbiddenAccess: reason = "PPSR refused the request"
            case .rateLimited: reason = "PPSR is rate-limiting requests"
            case .challengeRequired: reason = "a human check is required"
            case .consentRequired: reason = "a consent screen blocked the form"
            case .maintenance: reason = "PPSR is under maintenance"
            case .serverError: reason = "PPSR returned a server error"
            case .redirectBlocked: reason = "PPSR redirected somewhere the app will not follow"
            case .changedForm: reason = "the form layout changed"
            case .fieldMissing: reason = "a required field is missing"
            case .fieldValueRejected: reason = "the form rejected a value"
            case .submitNotSent: reason = "the submit button could not be pressed — nothing was sent"
            case .routeUnavailable: reason = "the chosen route was unavailable"
            default: reason = "result unreadable"
            }

            // Recorded rather than discarded. These attempts used to leave no trace,
            // so a card that had consumed six paid searches looked untouched and
            // there was no way to notice money being burned on it.
            card.recordRequeuedAttempt(vin: vin, duration: duration, reason: reason, route: route, timeline: timeline, outcome: outcome.rawValue)

            if outcome == .cancelled {
                // Not a verdict and not the card's fault. It goes to the front
                // of the saved place so Resume settles it first.
                cutOffWaveIDs.append(card.id)
                log("\(card.brand.rawValue) \(card.number) — cut off, it goes first when the run resumes", level: .warning)
                return false
            }

            log("\(card.brand.rawValue) \(card.number) — requeued (\(reason))", level: .warning)

            if card.isStuckInRequeueLoop {
                log("\(card.brand.rawValue) \(card.number) has been requeued \(card.requeueCount)× without ever reaching a verdict — consider removing it", level: .error)
            }

        case .stalled, .submitAmbiguous:
            // Written into the card's own history so the search it consumed stays
            // visible, but deliberately not onto the scoreboard: this run has not
            // finished with the card yet.
            let reason = outcome == .submitAmbiguous
                ? "submit state ambiguous — no second press was sent to avoid a duplicate charge"
                : "stopped responding on the last step"
            card.recordRequeuedAttempt(
                vin: vin,
                duration: duration,
                reason: reason,
                route: route,
                timeline: timeline,
                outcome: outcome.rawValue
            )
            if check.allowsStallRequeue, !rescuedCardIDs.contains(card.id) {
                rescuedCardIDs.insert(card.id)
                stallReturns.append(card)
                log(
                    "\(card.brand.rawValue) \(card.number) — back of the queue, it will be tried once more before this run ends",
                    level: .warning
                )
                return true
            }
            // Its one trip around this run was already spent earlier. The
            // attempt is recorded but the card stays in the queue for the
            // next run rather than circling this one.
            log(
                "\(card.brand.rawValue) \(card.number) has used its requeue for this run — left in the queue for the next one",
                level: .warning
            )
        }
        return false
    }

    func testAllUntested() {
        runBatch(on: orderedQueue, description: "untested cards")
    }

    /// Runs a batch over an explicit, ordered list of card ids.
    ///
    /// The order is the caller's, not a `Set`'s: selection in the list is a set and
    /// has no order at all, so a run built straight from it would work through the
    /// cards in an arbitrary sequence rather than the one on screen.
    func testCards(ids: [String], description: String = "selected cards") {
        // Duplicate ids would trap `uniqueKeysWithValues`, and a corrupt import is
        // not worth a crash.
        let byID = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let selected = ids.compactMap { byID[$0] }

        // A card already mid-check would otherwise be started a second time, paying
        // twice for one card and leaving two rows fighting over its result.
        let runnable = selected.filter { $0.status != .testing }
        let busy = selected.count - runnable.count
        if busy > 0 {
            log("Skipped \(busy) card(s) already being tested", level: .warning)
        }

        runBatch(on: runnable, description: description)
    }

    /// Runs a batch over an explicit set of cards.
    ///
    /// Split out so callers can target a subset. `requeueUncertainCards` used to
    /// delegate to `testAllUntested`, which quietly ran the entire queue rather
    /// than the cards its button had offered to retry.
    private func runBatch(on cardsToTest: [TestCard], description: String) {
        guard !cardsToTest.isEmpty else {
            log("No \(description) to run", level: .warning)
            return
        }
        guard !isBusyRunning else {
            log("A run is already in progress", level: .warning)
            return
        }

        // Tokenise and BoatFacts share PPSR's wave cap / Continue parking so
        // "Tokenise the first N" / "BoatFacts first N" actually mean a capped
        // wave rather than the whole queue in one unbroken run.
        if tokeniseModeActive {
            // Validate before parking a wave — otherwise a bad customer code
            // would trim the plan and never start the cards that were claimed.
            if let complaint = PayAdvantageStore.customerCodeComplaint(payCustomerCode) {
                log("Tokenisation not started — \(complaint)", level: .error)
                tokenisationBlockedReason = complaint
                return
            }
            beginCappedModeBatch(on: cardsToTest, description: description, kind: .tokenise)
            return
        }

        if boatFactsModeActive {
            if BINCompatibilityStore.shared.hasIncompatibleBINs(in: cardsToTest, for: .boatFacts) {
                ppsrBanPrompt = PPSRBanPrompt(cards: cardsToTest, description: description, target: .boatFacts)
                return
            }
            beginCappedModeBatch(on: cardsToTest, description: description, kind: .boatFacts)
            return
        }

        // One ask per batch, never one per card: ranges marked incompatible
        // with PPSR prompt once so the user can skip them or include anyway.
        if BINCompatibilityStore.shared.hasIncompatibleBINs(in: cardsToTest, for: .ppsr) {
            ppsrBanPrompt = PPSRBanPrompt(cards: cardsToTest, description: description, target: .ppsr)
            return
        }

        beginPPSRBatch(on: cardsToTest, description: description)
    }

    /// The exit-country warning, then the batch — the PPSR path's own tail,
    /// shared by the remembered-range prompt's two answers.
    private func beginPPSRBatch(on cardsToTest: [TestCard], description: String) {
        warnAboutExitCountry { [weak self] in
            self?.beginBatch(on: cardsToTest, description: description)
        }
    }

    /// Include — the batch runs as asked, incompatible BIN ranges and all.
    func acceptPPSRBanPrompt(_ prompt: PPSRBanPrompt) {
        ppsrBanPrompt = nil
        let bins = prompt.settledBINs.joined(separator: ", ")
        log(
            "\(prompt.matchingCards.count) card(s) with BINs marked incompatible with \(prompt.target.displayName) (\(bins)) are included in this run as asked.",
            level: .info
        )
        switch prompt.target {
        case .ppsr:
            beginPPSRBatch(on: prompt.cards, description: prompt.description)
        case .boatFacts:
            beginCappedModeBatch(on: prompt.cards, description: prompt.description, kind: .boatFacts)
        }
    }

    /// Runs only the cards whose BINs are compatible with the chosen register.
    func skipIncompatibleInBanPrompt(_ prompt: PPSRBanPrompt) {
        ppsrBanPrompt = nil
        let compatible = prompt.compatibleCards
        let bins = prompt.settledBINs.joined(separator: ", ")
        log(
            "Skipped \(prompt.matchingCards.count) card(s) whose BINs (\(bins)) are marked incompatible with \(prompt.target.displayName) — running \(compatible.count) compatible card(s).",
            level: .info
        )
        guard !compatible.isEmpty else { return }
        switch prompt.target {
        case .ppsr:
            beginPPSRBatch(on: compatible, description: prompt.description)
        case .boatFacts:
            beginCappedModeBatch(on: compatible, description: prompt.description, kind: .boatFacts)
        }
    }

    /// Dismisses the ask without running anything.
    func dismissPPSRBanPrompt() {
        let targetName = ppsrBanPrompt?.target.displayName ?? "register"
        ppsrBanPrompt = nil
        log("Run not started — the \(targetName) BIN compatibility prompt was dismissed", level: .info)
    }

    /// Marks or clears BIN compatibility for `card.binPrefix` across PPSR and
    /// BoatFacts, reconciling cards of that BIN whose conflicting failure came
    /// from an incompatible test.
    func setBINIncompatibility(for card: TestCard, tests: Set<RegisterTest>) {
        let bin = card.binPrefix
        guard !bin.isEmpty else { return }
        BINCompatibilityStore.shared.setIncompatibility(for: bin, tests: tests)

        var restoredCount = 0
        var didMutate = false
        for candidate in cards where candidate.binPrefix == bin {
            if pendingDeathCertificateIDs.contains(candidate.id) {
                let owesBoatFacts = !candidate.hasBoatFactsDecline && tests.contains(.boatFacts)
                let owesPPSR = candidate.hasBoatFactsDecline && !candidate.hasConclusivePPSRFail && tests.contains(.ppsr)
                if owesBoatFacts || owesPPSR {
                    pendingDeathCertificateIDs.remove(candidate.id)
                    didMutate = true
                }
            }

            let ppsrProvedAndBoatBanned = candidate.lastTestSuccess == true && tests.contains(.boatFacts)
            let boatProvedAndPPSRBanned = candidate.lastBoatFactsSuccess == true && tests.contains(.ppsr)
            if ppsrProvedAndBoatBanned || boatProvedAndPPSRBanned {
                if candidate.status == .dead || candidate.needsPayWayVerify || candidate.failSettlement != nil {
                    candidate.status = .working
                    candidate.failSettlement = nil
                    candidate.needsPayWayVerify = false
                    candidate.retestMark = nil
                    candidate.recordLedgerVerdict(
                        .passed,
                        source: ppsrProvedAndBoatBanned ? .ppsr : .boatFacts,
                        note: "Restored Working after BIN \(bin) incompatibility update"
                    )
                    pendingDeathCertificateIDs.remove(candidate.id)
                    restoredCount += 1
                    didMutate = true
                }
            }
        }

        if didMutate {
            persistCards()
        }

        if tests.isEmpty {
            log("BIN \(bin) restriction cleared — compatible with both PPSR and BoatFacts.", level: .info)
        } else {
            let phrase = BINCompatibilityStore.summaryPhrase(for: tests)
            let suffix = restoredCount > 0 ? " — \(restoredCount) card(s) restored to Working." : "."
            log("BIN \(bin) marked \(phrase)\(suffix)", level: .info)
        }
    }

    /// Lays out the waves and starts the first one.
    ///
    /// Split from `runBatch` so the exit-country warning has something to hold
    /// and then release. Every later wave comes back through `runWave` rather
    /// than here, which is what stops a long run stopping to ask again halfway.
    private func beginBatch(on cardsToTest: [TestCard], description: String) {
        beginCappedModeBatch(on: cardsToTest, description: description, kind: .ppsr)
    }

    /// Parks a multi-wave plan for any batchable mode and starts the first wave.
    private func beginCappedModeBatch(
        on cardsToTest: [TestCard],
        description: String,
        kind: BatchWaveKind
    ) {
        // A fresh run replaces anything parked. Merging the two would produce a run
        // the user never asked for, made of cards from two different decisions.
        if let parked = wavePlan, !parked.isEmpty {
            log("A new run replaces the saved one — its \(parked.remaining.count) card(s) stay in the queue", level: .info)
        }
        let plan = BatchWavePlan(
            remaining: cardsToTest.map(\.id),
            wavesDone: 0,
            originalTotal: cardsToTest.count,
            label: description,
            cap: batchCap.rawValue,
            kind: kind
        )
        runWave(from: plan)
    }

    // MARK: - Tokenisation runs

    /// Tokenises exactly one card, sequentially, when the mode is on.
    ///
    /// The one path `testSingleCard` takes while tokenise mode is on, so every
    /// single-card surface — the card page, the swipe action — behaves like a
    /// run of one.
    func tokeniseSingleCard(_ card: TestCard) {
        guard !isBusyRunning else {
            log("A run is already in progress", level: .warning)
            return
        }
        log(
            "Tokenising one card: \(card.brand.rawValue) \(CardDigits.grouped(card.number))",
            level: .info
        )
        startTokenisationRun(on: [card], description: "single card")
    }

    /// Runs a tokenisation over an explicit, ordered list of cards.
    ///
    /// The same machine the batch run uses — pause, stop, background grace,
    /// progress — but the work inside is the sequential tokenisation runner,
    /// and no PPSR pill, wave plan or batch history is touched. Deliberately
    /// no waves: a sequential run has no concurrency to bound.
    private func startTokenisationRun(on cardsToTest: [TestCard], description: String) {
        guard !cardsToTest.isEmpty else {
            log("No \(description) to run", level: .warning)
            return
        }
        // Refuse to start rather than condemn a library. A customer code of the
        // wrong shape is refused by the service on every request, and those
        // refusals used to be filed against the cards as declines.
        if let complaint = PayAdvantageStore.customerCodeComplaint(payCustomerCode) {
            log("Tokenisation not started — \(complaint)", level: .error)
            tokenisationBlockedReason = complaint
            return
        }
        tokenisationBlockedReason = nil
        isPaused = false
        isStopping = false
        isRunning = true
        runCoordinator.noteStarted()
        isTokenisationRun = true
        tokenTally = TokenisationRunner.Tally()
        tokenisationRunRecords = []
        batchTotal = cardsToTest.count
        batchStartedAt = Date()
        backgroundActivity.setKeepScreenAwake(true)
        // Wave-owned runs track unfinished cards so Stop can rebuild the plan.
        if activePlanFrame?.kind == .tokenise {
            unstartedWaveIDs = cardsToTest.map(\.id)
            inFlightWaveIDs = []
            cutOffWaveIDs = []
        } else {
            unstartedWaveIDs = []
            inFlightWaveIDs = []
            cutOffWaveIDs = []
        }

        log(
            "Starting tokenisation: \(cardsToTest.count) card(s), one at a time, zero amount, no capture, no fees, customer \(payCustomerCode)",
            level: .info
        )

        batchTask = Task { [weak self] in
            guard let self else { return }
            let runner = self.tokenisationRunner
            runner.onLog = { [weak self] message, level in
                self?.log(message, level: level)
            }
            runner.onCardStarted = { [weak self] card in
                guard let self else { return }
                self.unstartedWaveIDs.removeAll { $0 == card.id }
                if !self.inFlightWaveIDs.contains(card.id) {
                    self.inFlightWaveIDs.append(card.id)
                }
            }
            runner.onCardFinished = { [weak self] card in
                guard let self else { return }
                self.unstartedWaveIDs.removeAll { $0 == card.id }
                self.inFlightWaveIDs.removeAll { $0 == card.id }
                if let record = card.tokenisation {
                    self.tokenisationRunRecords.append(record)
                    self.tokenisationRecords.insert(record, at: 0)
                }
                self.tokenTally = runner.tally
                self.persistCards()
            }
            let tally = await runner.run(
                cards: cardsToTest,
                service: self.makeTokenisationService(),
                customerCode: self.payCustomerCode,
                isPaused: { self.isPaused },
                isStopped: { self.isStopping }
            )
            self.finishTokenisationRun(tally: tally)
        }
    }

    /// Lands a finished tokenisation run: summary, records, notification.
    ///
    /// Deliberately not the PPSR `finishBatch`: nothing about this run belongs
    /// in the PPSR batch history, the last-run widget or the run pill.
    private func finishTokenisationRun(tally: TokenisationRunner.Tally) {
        tokenTally = tally
        let abortReason = tokenisationRunner.abortReason
        let stoppedEarly = isStopping || Task.isCancelled || abortReason != nil
        tokenisationBlockedReason = abortReason

        let storedLines = tokenisationRunRecords
            .filter { $0.outcome == .tokenised }
            .map {
                TokenisationSummary.StoredCardLine(
                    number: $0.number,
                    brand: $0.brand,
                    accountCode: $0.accountCode ?? ""
                )
            }
        lastTokenisationSummary = TokenisationSummary(
            stored: tally.stored,
            declined: tally.declined,
            failed: tally.failed,
            undetermined: tally.undetermined,
            finishedAt: Date(),
            stoppedEarly: stoppedEarly,
            storedCards: storedLines,
            abortReason: abortReason
        )

        advanceParkedWaveAfterModeRun(stoppedEarly: stoppedEarly, kind: .tokenise)

        isRunning = false
        runCoordinator.noteStopped(reason: stoppedEarly ? "stopped early" : nil)
        isPaused = false
        isStopping = false
        isTokenisationRun = false
        batchTask = nil
        backgroundActivity.endGracePeriod()
        backgroundActivity.setKeepScreenAwake(false)
        // The run's most expensive work is done; write the card statuses out
        // now rather than waiting on the debounce.
        persistence.flushCardSaves()

        let summaryText = "\(tally.stored) stored, \(tally.declined) declined, \(tally.failed) failed, \(tally.undetermined) unclear"
        log("Tokenisation complete: \(summaryText)", level: stoppedEarly ? .warning : .success)
        pulse(.runFinished)
        passStreak = 0
        present(.tokenisationResult)
        notifications.sendTokenisationComplete(
            stored: tally.stored,
            declined: tally.declined,
            unsettled: tally.failed + tally.undetermined
        )
        persistCards()
    }

    /// Parks or clears the shared wave plan after a Tokenise/BoatFacts wave.
    ///
    /// Mirrors PPSR `finishBatch` checkpoint behaviour so Continue Next Wave
    /// works for every batchable mode — including mid-wave Stop, which must
    /// put unfinished current-wave cards back ahead of later waves.
    private func advanceParkedWaveAfterModeRun(stoppedEarly: Bool, kind: BatchWaveKind) {
        let modeName = kind == .tokenise ? "Tokenise" : "BoatFacts"
        if stoppedEarly {
            if let plan = resumePlan(halt: .stopped), plan.kind == kind {
                wavePlan = plan
                BatchWaveStore.save(plan)
                log(
                    "\(modeName) stopped — \(plan.remaining.count) card(s) saved to resume from",
                    level: .warning
                )
            } else if var plan = wavePlan, plan.kind == kind, !plan.isEmpty {
                plan.halt = .stopped
                wavePlan = plan
                BatchWaveStore.save(plan)
                log(
                    "\(modeName) stopped — \(plan.remaining.count) card(s) saved to continue",
                    level: .warning
                )
            }
            activePlanFrame = nil
            unstartedWaveIDs = []
            inFlightWaveIDs = []
            cutOffWaveIDs = []
            return
        }
        if var plan = wavePlan, plan.kind == kind, !plan.isEmpty {
            plan.wavesDone += 1
            plan.waveRemainder = 0
            plan.waveCompleted = 0
            plan.waveTotal = 0
            plan.halt = nil
            wavePlan = plan
            BatchWaveStore.save(plan)
            log(
                "\(modeName) wave \(plan.wavesDone) finished — \(plan.remaining.count) card(s) parked for Continue",
                level: .info
            )
        } else {
            wavePlan = nil
            BatchWaveStore.clear()
        }
        activePlanFrame = nil
        unstartedWaveIDs = []
        inFlightWaveIDs = []
        cutOffWaveIDs = []
    }

    // MARK: - $Way runs

    /// Runs a $Way payment pass over an explicit, ordered list of cards.
    ///
    /// The same machinery the batch run uses — pause, stop, background grace,
    /// progress — but the work inside is the sequential PayWay runner, and no
    /// PPSR wave plan, batch history or tokenisation summary is touched.
    /// Deliberately no waves: a payment is one page, one press, one answer at
    /// a time.
    /// - Parameters:
    ///   - amount: what each card is charged. Defaults to the chosen amount;
    ///     a proving payment passes its own so it can never be changed out
    ///     from under the warning the user just agreed to.
    ///   - isProving: marks every record this run writes as a deliberate
    ///     proving payment.
    ///   - onFinished: called when the run lands, whatever it did.
    private func startWayRun(
        on cardsToTest: [TestCard],
        description: String,
        amount: WayAmount? = nil,
        isProving: Bool = false,
        onFinished: (() -> Void)? = nil
    ) {
        guard !cardsToTest.isEmpty else {
            log("No \(description) to run", level: .warning)
            onFinished?()
            return
        }
        guard !isBusyRunning else {
            log("A run is already in progress", level: .warning)
            onFinished?()
            return
        }
        isPaused = false
        isStopping = false
        isRunning = true
        runCoordinator.noteStarted()
        isWayRun = true
        wayTally = PayWayRunner.Tally()
        wayRunRecords = []
        wayPhase = ""
        isWayLivePageReady = false
        present(.wayLiveWatch)
        batchTotal = cardsToTest.count
        batchStartedAt = Date()
        backgroundActivity.setKeepScreenAwake(true)
        // The pill follows a payment run exactly as it follows a PPSR one:
        // started here, refreshed per card, landed with the final tally.
        runActivity.start(total: cardsToTest.count, label: description.localizedCapitalized)
        // The card or cards a PayWay check is working through right now, so
        // their own PayWay buttons can show the work instead of a dead tap.
        wayInFlightCardIDs = Set(cardsToTest.map(\.id))

        let chargeEach = amount ?? wayAmount
        wayRunAmount = chargeEach
        lastDoubleCheckTally = nil

        log(
            "Starting PayWay: \(cardsToTest.count) card(s) at \(chargeEach.label) each, one at a time",
            level: .info
        )
        batchTask = Task { [weak self] in
            guard let self else { return }
            let runner = self.wayRunner
            runner.isProvingRun = isProving
            runner.onLog = { [weak self] message, level in
                self?.log(message, level: level)
            }
            runner.onCardFinished = { [weak self] _ in
                guard let self else { return }
                self.wayTally = runner.tally
                self.persistCards()
                self.pushPaymentStyleRunActivity(
                    self.currentRunPhase,
                    paid: runner.tally.paid,
                    declined: runner.tally.declined,
                    failed: runner.tally.failed,
                    undetermined: runner.tally.undetermined
                )
            }
            runner.onPhase = { [weak self] phase in
                self?.wayPhase = phase
            }
            runner.onProofScreenshot = { [weak self] shot in
                self?.storeScreenshot(shot)
            }
            runner.onHandoffReturned = { [weak self] id in
                self?.requestWorkingCardsReturn(cardID: id)
            }
            // The payment page is fully drawn — the global live watch may pop
            // up now, on whatever tab the user is looking at.
            runner.onPageReady = { [weak self] in
                self?.isWayLivePageReady = true
            }
            // The store keeps the record; the list here mirrors it so the
            // results screen updates as each payment lands, not on next launch.
            runner.recordSink = { [weak self] record in
                WayPaymentRecordStore.shared.append(record)
                self?.wayPaymentRecords.insert(record, at: 0)
                self?.wayRunRecords.insert(record, at: 0)
            }
            let tally = await runner.run(
                cards: cardsToTest,
                amount: chargeEach,
                isPaused: { self.isPaused },
                isStopped: { self.isStopping }
            )
            runner.isProvingRun = false
            let runStoppedEarly = self.isStopping || Task.isCancelled || runner.abortReason != nil
            self.finishWayRun(tally: tally)
            if isProving || !runStoppedEarly {
                onFinished?()
            }
        }
    }

    /// Lands a finished $Way run: tallies, logs, flags.
    ///
    /// Deliberately not the PPSR `finishBatch` or the tokenisation ending:
    /// nothing about a payment run belongs in the PPSR batch history, the
    /// last-run widget or the tokenisation summary sheet. The payments keep
    /// their own records in their own store.
    ///
    /// Two things the run does settle, here at the landing rather than on the
    /// runner, so every path shares them: a paid payment on a card waiting in
    /// Needs PayWay Verify is the verdict that list exists for, and a declined
    /// payment gets the same tokenise confirmation a PPSR verdict does.
    private func finishWayRun(tally: PayWayRunner.Tally) {
        wayTally = tally
        wayInFlightCardIDs = []
        let abortReason = wayRunner.abortReason
        let stoppedEarly = isStopping || Task.isCancelled || abortReason != nil

        lastWaySummary = WayRunSummary(
            amountEach: wayRunAmount.amountValue,
            stoppedEarly: stoppedEarly,
            abortReason: abortReason,
            records: wayRunRecords,
            // Passed only to be checked against the records. The summary
            // counts the records themselves, so its totals can never
            // disagree with the list it prints underneath them.
            reportedTally: tally,
            conditions: PayWayRunConditions.current()
        )
        if let disagreement = lastWaySummary?.tallyDisagreementLine {
            log("PayWay run report: \(disagreement)", level: .warning)
        }

        let settledVerifyCount = settleVerifyOutcomes(records: wayRunRecords)

        isRunning = false
        runCoordinator.noteStopped()
        isPaused = false
        isStopping = false
        isWayRun = false
        wayPhase = ""
        // The live watch lives and dies with the run it is watching.
        isWayLivePageReady = false
        wayLiveWatchMinimised = false
        moneyCoordinator.wayLiveWatchMinimised = false
        batchTask = nil
        backgroundActivity.endGracePeriod()
        backgroundActivity.setKeepScreenAwake(false)
        // The run's most expensive work is done; write the card statuses out
        // now rather than waiting on the debounce.
        persistence.flushCardSaves()

        if !runActivity.isFrozen {
            runActivity.finish(
                completed: tally.paid + tally.declined + tally.failed + tally.undetermined,
                total: batchTotal,
                passed: tally.paid,
                dead: tally.declined + tally.failed,
                requeued: tally.undetermined
            )
        }

        let summaryText = "\(tally.paid) paid, \(tally.declined) declined, \(tally.failed) failed, \(tally.undetermined) unclear"
        let spent = lastWaySummary?.spentLabel ?? "$0.00"
        let atRisk = lastWaySummary?.atRisk ?? 0
        let riskLine = atRisk > 0
            ? " \(lastWaySummary?.atRiskLabel ?? "") is unconfirmed and may also have gone through."
            : ""
        let ordinaryPaid = wayRunRecords.filter { $0.outcome == .paid && !$0.isProvingPayment }.count
        let statusOutcomeLine: String
        if settledVerifyCount > 0 {
            statusOutcomeLine =
                "\(settledVerifyCount) Verify card\(settledVerifyCount == 1 ? "" : "s") answered; "
                + "ordinary paid charges also promote to Working."
        } else if ordinaryPaid > 0 {
            statusOutcomeLine =
                "\(ordinaryPaid) paid card\(ordinaryPaid == 1 ? "" : "s") moved to Working / Passed."
        } else {
            statusOutcomeLine = "No Working promotions this run."
        }
        log(
            "PayWay complete: \(summaryText) at \(wayRunAmount.label) each — \(spent) confirmed spent.\(riskLine) \(statusOutcomeLine)",
            level: stoppedEarly ? .warning : .success
        )
        pulse(.runFinished)
        passStreak = 0
        // Only when the run actually did something. A run that refused to start
        // has already said why in the log, and a sheet repeating it would be a
        // second dismissal for one piece of news.
        if lastWaySummary?.total ?? 0 > 0 || abortReason != nil {
            present(.wayResult)
        }
        persistCards()

        if !stoppedEarly {
            confirmDeclinedPayments(records: wayRunRecords)
        }
    }

    // MARK: - What a payment settles

    /// Settles every Needs PayWay Verify card this run answered.
    ///
    /// Paid → Working + BIN mark. Declined → leave Verify (status unchanged)
    /// per locked `VerifyPolicy.failClearsMembership`.
    @discardableResult
    private func settleVerifyOutcomes(records: [WayPaymentRecord]) -> Int {
        var settled = 0
        var returnedToWorking = 0
        for record in records {
            guard let card = cards.first(where: { $0.id == record.cardID }),
                  card.needsPayWayVerify else { continue }
            let shown = "\(card.brand.rawValue) \(CardDigits.grouped(card.number))"
            switch record.outcome {
            case .paid:
                let failedRegister = card.verifyFailedRegister
                card.settleVerification(passed: true)
                settled += 1
                returnedToWorking += 1
                switch failedRegister {
                case .ppsr:
                    PPSRBanStore.mark(bin: card.binPrefix)
                    log(
                        "\(shown) — PayWay paid, settling Verify: back to Working. BIN \(card.binPrefix) is marked not compatible with PPSR.",
                        level: .success
                    )
                case .boatFacts:
                    BINCompatibilityStore.shared.markIncompatible(bin: card.binPrefix, with: .boatFacts)
                    log(
                        "\(shown) — PayWay paid, settling Verify: back to Working. BIN \(card.binPrefix) is marked not compatible with BoatFacts.",
                        level: .success
                    )
                case nil:
                    log("\(shown) — PayWay paid, settling Verify: back to Working.", level: .success)
                }
            case .declined:
                card.settleVerification(passed: false)
                settled += 1
                let snap = DeathCertaintyPolicy.snapshot(for: card)
                if snap.isCertainDead {
                    log(
                        "\(shown) — PayWay declined Verify. \(snap.summary) — sealed certain-dead.",
                        level: .warning
                    )
                    purgeCertainDeadIfReady(card)
                } else {
                    log(
                        "\(shown) — PayWay declined the Verify charge. Left Verify; \(snap.summary).",
                        level: .warning
                    )
                }
            case .undetermined, .failed:
                break
            }
        }
        if settled > 0 {
            if returnedToWorking > 0 {
                log(
                    "\(returnedToWorking) verified card\(returnedToWorking == 1 ? "" : "s") returned to Working.",
                    level: .success
                )
            }
            persistCards()
        }
        return settled
    }

    /// Puts every payment this run declined to the tokenise test, like any
    /// other verdict that could be wrong.
    ///
    /// A paid payment is final — the money moved. A decline is the bank's
    /// word at one amount over one route, so the zero-dollar confirmation asks
    /// whether it was really the card; a bank that accepts the card sends it
    /// to Needs PayWay Verify via the confirmation pass.
    private func confirmDeclinedPayments(records: [WayPaymentRecord]) {
        guard doubleCheckFailedWithTokenise else { return }
        var queued = false
        for record in records where record.outcome == .declined {
            guard let card = cards.first(where: { $0.id == record.cardID }) else { continue }
            pendingDoubleCheckSubjects[card.id] = .payWayDecline
            if !pendingDoubleCheckIDs.contains(card.id) {
                pendingDoubleCheckIDs.append(card.id)
            }
            queued = true
        }
        if queued {
            startDoubleCheckPass()
        }
    }

    // MARK: - BoatFacts runs

    /// Buys the $15 hull report for each card in an explicit, ordered list.
    ///
    /// The same machinery a payment run uses — pause, stop, keep-screen-awake,
    /// live tallies — and the same lane-pool shape as the PPSR engine: the
    /// BoatFacts runner drives the hull-report page across up to
    /// `runConcurrency` concurrent lanes, each an isolated page session. A
    /// paid report is still one page, one press, one answer — just more than
    /// one at a time.
    private func startBoatFactsRun(
        on cardsToTest: [TestCard],
        description: String,
        isProving: Bool = false,
        onFinished: (() -> Void)? = nil
    ) {
        guard !cardsToTest.isEmpty else {
            log("No \(description) to run", level: .warning)
            onFinished?()
            return
        }
        guard !isBusyRunning else {
            log("A run is already in progress", level: .warning)
            onFinished?()
            return
        }
        // Collapse duplicate ids up front — the runner also dedupes, but the
        // batch total / Live Activity must match the real charge count.
        var seenIDs = Set<String>()
        let uniqueCards = cardsToTest.filter { seenIDs.insert($0.id).inserted }
        if uniqueCards.count != cardsToTest.count {
            log(
                "BoatFacts ignored \(cardsToTest.count - uniqueCards.count) duplicate card(s) — only one report per card",
                level: .warning
            )
        }
        isPaused = false
        isStopping = false
        isCuttingOff = false
        isRunning = true
        runCoordinator.noteStarted()
        isBoatFactsRun = true
        boatFactsTally = BoatFactsRunner.Tally()
        boatFactsRunRecords = []
        boatFactsPhase = ""
        boatFactsTrace = []
        boatFactsInFlightCardIDs = []
        boatFactsCardPhases = [:]
        // The live watch lives and dies with the run it is watching.
        isBoatFactsLivePageReady = false
        present(.boatFactsLiveWatch)
        boatFactsTestCheckCard = isProving ? uniqueCards.first : nil
        batchTotal = uniqueCards.count
        batchStartedAt = Date()
        backgroundActivity.setKeepScreenAwake(true)
        lastDoubleCheckTally = nil
        // Wave-owned runs track unfinished cards so Stop can rebuild the plan.
        if !isProving, activePlanFrame?.kind == .boatFacts {
            unstartedWaveIDs = uniqueCards.map(\.id)
            inFlightWaveIDs = []
            cutOffWaveIDs = []
        } else {
            unstartedWaveIDs = []
            inFlightWaveIDs = []
            cutOffWaveIDs = []
        }
        // The pill follows a hull-report run exactly as it follows a PayWay
        // one: started here, refreshed per card, landed with the final tally.
        runActivity.start(total: uniqueCards.count, label: description.localizedCapitalized)

        // Single-card / proving / verify starts always use one session — the
        // "one BoatFacts triggered five more" bug was concurrency fan-out on
        // a one-card ask. Batch waves keep the PPSR-style lane count.
        let singleCardAsk = isProving || uniqueCards.count == 1
            || description == "single card"
            || description == "BoatFacts verify"
            || description == "test check"
        let boatFactsConcurrency = singleCardAsk
            ? 1
            : max(1, min(maxConcurrency, BoatFactsRunner.maxLanes))
        log(
            "Starting BoatFacts: \(uniqueCards.count) report(s) at \(BoatFactsRunner.amountLabel) each"
                + (boatFactsConcurrency > 1
                    ? ", up to \(boatFactsConcurrency) isolated sessions at once"
                    : ", one isolated session"),
            level: .info
        )
        batchTask = Task { [weak self] in
            guard let self else { return }
            let runner = self.boatFactsRunner
            runner.isProvingRun = isProving
            runner.formTimeout = self.testTimeout
            runner.stallPolicy = self.stallPolicy
            runner.screenshotCropRect = self.screenshotCropRect
            // Single-card asks pin concurrency to 1; batch waves share the
            // PPSR dial so each card still gets its own page session.
            runner.maxConcurrency = boatFactsConcurrency
            runner.onCardInFlightChanged = { [weak self] inFlight in
                guard let self else { return }
                if inFlight {
                    self.activeTestCount += 1
                } else {
                    self.activeTestCount = max(0, self.activeTestCount - 1)
                }
            }
            runner.onCardFlight = { [weak self] card, inFlight in
                guard let self else { return }
                if inFlight {
                    self.boatFactsInFlightCardIDs.insert(card.id)
                    // Match PPSR wave bookkeeping: leave "never started" the
                    // moment work begins so Stop rebuilds from in-flight first.
                    self.unstartedWaveIDs.removeAll { $0 == card.id }
                    if !self.inFlightWaveIDs.contains(card.id) {
                        self.inFlightWaveIDs.append(card.id)
                    }
                } else {
                    self.boatFactsInFlightCardIDs.remove(card.id)
                    self.boatFactsCardPhases.removeValue(forKey: card.id)
                }
            }
            runner.onCardPhase = { [weak self] card, phase in
                guard let self else { return }
                if phase.isEmpty {
                    self.boatFactsCardPhases.removeValue(forKey: card.id)
                } else {
                    self.boatFactsCardPhases[card.id] = phase
                }
            }
            runner.onLog = { [weak self] message, level in
                self?.log(message, level: level)
            }
            runner.makeEmail = { [weak self] in self?.resolveEmail() ?? "" }
            // The page trace lands here as it happens: the test-check sheet
            // reads it live, and the flow log exports it whole.
            runner.onTrace = { [weak self] line in
                guard let self else { return }
                self.boatFactsTrace.append(line)
                let overflow = self.boatFactsTrace.count - Self.flowLogEntryLimit
                if overflow > 0 {
                    self.boatFactsTrace.removeFirst(overflow)
                }
            }
            runner.onCardFinished = { [weak self] card in
                guard let self else { return }
                self.unstartedWaveIDs.removeAll { $0 == card.id }
                self.inFlightWaveIDs.removeAll { $0 == card.id }
                self.boatFactsTally = runner.tally
                self.persistCards()
                self.pushPaymentStyleRunActivity(
                    self.currentRunPhase,
                    paid: runner.tally.paid,
                    declined: runner.tally.declined,
                    failed: runner.tally.failed,
                    undetermined: runner.tally.undetermined
                )
            }
            runner.onPhase = { [weak self] phase in
                self?.boatFactsPhase = phase
            }
            // The report form is fully drawn — the headful live watch may pop
            // up now, on whatever tab the user is looking at.
            runner.onPageReady = { [weak self] in
                self?.isBoatFactsLivePageReady = true
            }
            runner.onProofScreenshot = { [weak self] shot in
                self?.storeScreenshot(shot)
            }
            // The store keeps the record; the list here mirrors it so the run
            // summary updates as each report lands, not on next launch.
            runner.recordSink = { [weak self] record in
                BoatFactsRecordStore.shared.append(record)
                self?.boatFactsRecords.insert(record, at: 0)
                self?.boatFactsRunRecords.insert(record, at: 0)
                self?.applyBoatFactsRecord(record)
            }
            let tally = await runner.run(
                cards: uniqueCards,
                isPaused: { self.isPaused },
                isStopped: { self.isStopping }
            )
            runner.isProvingRun = false
            let runStoppedEarly = self.isStopping || Task.isCancelled || runner.abortReason != nil
            self.finishBoatFactsRun(tally: tally, isProving: isProving)
            if isProving || !runStoppedEarly {
                onFinished?()
            }
        }
    }

    /// Lands a finished BoatFacts run: tallies, logs, and the settlements a
    /// result earns. A paid report is the answer a Needs PayWay Verify card
    /// was waiting on. A declined one is PPSR's equal — it writes the card
    /// dead — and then gets the same tokenise second opinion any other
    /// verdict does, which is what settles whether it stays dead.
    private func finishBoatFactsRun(tally: BoatFactsRunner.Tally, isProving: Bool = false) {
        boatFactsTally = tally
        let abortReason = boatFactsRunner.abortReason
        let stoppedEarly = isStopping || Task.isCancelled || abortReason != nil

        if !isProving {
            advanceParkedWaveAfterModeRun(stoppedEarly: stoppedEarly, kind: .boatFacts)
        }

        isRunning = false
        runCoordinator.noteStopped(reason: stoppedEarly ? "stopped early" : nil)
        isPaused = false
        isStopping = false
        isCuttingOff = false
        isBoatFactsRun = false
        boatFactsPhase = ""
        boatFactsInFlightCardIDs = []
        boatFactsCardPhases = [:]
        // The live watch lives and dies with the run it is watching.
        isBoatFactsLivePageReady = false
        batchTask = nil
        backgroundActivity.endGracePeriod()
        backgroundActivity.setKeepScreenAwake(activeTestCount > 0)
        persistence.flushCardSaves()

        let completedCount = tally.paid + tally.declined + tally.failed + tally.undetermined
        let runTotal = batchTotal > 0 ? batchTotal : completedCount
        let requeuedEquivalent = tally.failed + tally.undetermined

        if !runActivity.isFrozen {
            runActivity.finish(
                completed: completedCount,
                total: runTotal,
                passed: tally.paid,
                dead: tally.declined + tally.failed,
                requeued: tally.undetermined
            )
        }

        if !isProving {
            recordBatchRecord(
                passed: tally.paid,
                dead: tally.declined,
                requeued: requeuedEquivalent,
                total: runTotal,
                stoppedEarly: stoppedEarly
            )
            LastRunStore.save(
                LastRunSnapshot(
                    passed: tally.paid,
                    dead: tally.declined,
                    requeued: requeuedEquivalent,
                    total: runTotal,
                    finishedAt: Date(),
                    stoppedEarly: stoppedEarly
                )
            )
            WidgetCenter.shared.reloadTimelines(ofKind: "PPSRLastRunWidget")
            notifications.sendBatchComplete(
                working: tally.paid,
                dead: tally.declined,
                requeued: requeuedEquivalent
            )
        }

        let summaryText = "\(tally.paid) paid, \(tally.declined) declined, \(tally.failed) failed, \(tally.undetermined) unclear"
        let spent = Double(tally.paid) * BoatFactsRunner.amount
        let abortSuffix = abortReason.map { " Stopped early: \($0)" } ?? ""
        log(
            "BoatFacts complete: \(summaryText) at \(BoatFactsRunner.amountLabel) each — \(String(format: "%.2f", spent)) spent.\(abortSuffix) "
                + "A paid report proves the card; a declined one is a verdict, and the tokenise second opinion settles it.",
            level: stoppedEarly ? .warning : .success
        )
        pulse(.runFinished)
        passStreak = 0
        persistCards()

        if stoppedEarly || isProving {
            if stoppedEarly {
                let boatDeclineIDs = pendingDoubleCheckIDs.filter { pendingDoubleCheckSubjects[$0] == .boatFactsDecline }
                for id in boatDeclineIDs {
                    pendingDoubleCheckIDs.removeAll { $0 == id }
                    pendingDoubleCheckSubjects.removeValue(forKey: id)
                }
            }
            return
        }

        if doubleCheckFailedWithTokenise {
            if !pendingDoubleCheckIDs.isEmpty {
                log(
                    "\(pendingDoubleCheckIDs.count) declined report(s) go to the tokenise second opinion — BoatFacts is argued exactly as PPSR is",
                    level: .info
                )
                startDoubleCheckPass()
            }
        } else {
            for record in boatFactsRunRecords where record.outcome == .declined && !record.isProvingRun {
                if let card = cards.first(where: { $0.id == record.cardID }) {
                    purgeDeadCardIfSettledWithProof(card)
                }
            }
        }
        // A finished run may have completed a death certificate with its own
        // verdict — certify that here. Nothing else starts automatically: one
        // register's verdict never launches the other register on its own.
        runDeathCertificates()
    }

    /// Queues one non-proving BoatFacts decline for the tokenise second opinion,
    /// starting the pass immediately when `doubleCheckTiming == .immediately`.
    private func noteBoatFactsDeclineForDoubleCheck(_ card: TestCard) {
        guard doubleCheckFailedWithTokenise else { return }
        pendingDoubleCheckSubjects[card.id] = .boatFactsDecline
        if !pendingDoubleCheckIDs.contains(card.id) {
            pendingDoubleCheckIDs.append(card.id)
        }
        if doubleCheckTiming == .immediately {
            startDoubleCheckPass()
        }
    }

    /// Applies one BoatFacts record to its card, and settles a death
    /// certificate with it when one is open.
    ///
    /// A decline on a card awaiting its certificate is the second register
    /// agreeing — the certificate is complete and the card leaves the library.
    /// Its tokenise confirmation already happened; that is what opened the
    /// certificate. A paid report is the opposite: real money accepted after
    /// another register called the card dead, so the certificate is torn up
    /// and the contradiction is said out loud.
    private func applyBoatFactsRecord(_ record: BoatFactsRecord) {
        guard let card = cards.first(where: { $0.id == record.cardID }) else { return }
        let wasWaitingForVerify = card.needsPayWayVerify
        let hadPPSRFail = card.hasConclusivePPSRFail
        card.applyBoatFacts(record)
        guard !record.isProvingRun else { return }

        let shown = "\(card.brand.rawValue) \(CardDigits.grouped(card.number))"
        if record.outcome == .paid && wasWaitingForVerify {
            if hadPPSRFail {
                PPSRBanStore.mark(bin: card.binPrefix)
                log(
                    "\(shown) — BoatFacts paid, settling Verify: back to Working, and BIN \(card.binPrefix) is marked not compatible with PPSR.",
                    level: .success
                )
            } else {
                log("\(shown) — BoatFacts paid, settling Verify: back to Working.", level: .success)
            }
        }
        if record.outcome == .declined && wasWaitingForVerify {
            log(
                "\(shown) — BoatFacts declined it too, but the bank accepted the tokenise test, so the card is not written off. It stays in Needs PayWay Verify for the $20 payment.",
                level: .warning
            )
        }

        if pendingDeathCertificateIDs.contains(card.id) {
            switch record.outcome {
            case .declined:
                let snap = DeathCertaintyPolicy.snapshot(for: card)
                card.sealAsCertainDeadIfReady(note: snap.summary)
                if card.isCertainDead {
                    pendingDeathCertificateIDs.remove(card.id)
                    if autoPurgeVerifiedDead {
                        moveToRemoved([card], reason: .verifiedFail)
                        log("\(shown) — \(snap.summary): certain-dead, card moved to Removed.", level: .error)
                    } else {
                        log("\(shown) — \(snap.summary): certain-dead. Remove Verified Fails is off, so the card stays in Dead.", level: .error)
                    }
                } else {
                    log("\(shown) — BoatFacts declined; \(snap.summary) still short of \(DeathCertaintyPolicy.requiredFailVotes)/\(DeathCertaintyPolicy.systemsCount).", level: .warning)
                }
            case .paid:
                pendingDeathCertificateIDs.remove(card.id)
                log("\(shown) — BoatFacts paid \(BoatFactsRunner.amountLabel) for a report after the other register called it dead. The death certificate is torn up; the card is Working and the conflict badge lets you mark its BIN compatibility if needed.", level: .success)
            case .failed, .undetermined:
                break
            }
            return
        }

        // A decline is queued for the tokenise second opinion — unless it
        // landed on a card already waiting in Verify: the bank's acceptance
        // that put it there is still the newest word, and one decline on the
        // alternative register does not overturn it. The $20 payment or the
        // user settles from here.
        if record.outcome == .declined && !wasWaitingForVerify {
            noteBoatFactsDeclineForDoubleCheck(card)
        }
    }

    /// Every BoatFacts attempt ever made with one card, newest first.
    func boatFactsChecks(for card: TestCard) -> [BoatFactsRecord] {
        let digits = CardDigits.plain(card.number)
        return boatFactsRecords.filter {
            $0.cardID == card.id || (!digits.isEmpty && CardDigits.plain($0.number) == digits)
        }
    }

    /// Runs one genuine $15.00 BoatFacts hull report on a chosen card to prove
    /// the live BoatFacts flow completes end to end, leaving the card's status
    /// untouched.
    func proveBoatFactsCompletes(with card: TestCard, onFinished: @escaping () -> Void) {
        guard !isBusyRunning else {
            log("A run is already in progress — nothing was sent", level: .warning)
            onFinished()
            return
        }
        log(
            "Proving BoatFacts can complete: one real \(BoatFactsRunner.amountLabel) hull report on "
                + "\(card.brand.rawValue) \(CardDigits.grouped(card.number)). This is real money.",
            level: .warning
        )
        startBoatFactsRun(
            on: [card],
            description: "proving check",
            isProving: true,
            onFinished: onFinished
        )
    }

    /// Runs exactly one card through the BoatFacts page as a marked proving
    /// attempt — the "Run Test Check" action. The point is not the report;
    /// it is watching the new fill path and the approval detection work on
    /// a real page, which the trace shows live and the flow log exports.
    func startBoatFactsTestCheck(on card: TestCard) {
        guard !isBusyRunning else {
            log("A run is already in progress", level: .warning)
            return
        }
        log(
            "BoatFacts test check: \(card.brand.rawValue) \(CardDigits.grouped(card.number)) — one card, every fill and the verdict reading traced",
            level: .info
        )
        startBoatFactsRun(on: [card], description: "test check", isProving: true)
    }

    /// Clears the kept test-check trace and record reference, so the sheet
    /// returns to its picker. Does not touch any records — those are kept
    /// with every other BoatFacts attempt.
    func resetBoatFactsTestCheck() {
        boatFactsTrace = []
        boatFactsTestCheckCard = nil
    }

    /// Builds the exportable text of the whole BoatFacts flow: what was
    /// recorded, every page action in the trace, and the run log around it —
    /// the raw material a fill strategy or a verdict wording is corrected from.
    func makeBoatFactsFlowReport() -> String {
        var lines: [String] = []
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"

        lines.append("BOATFACTS FLOW REPORT")
        lines.append("Generated: \(stamp.string(from: Date()))")
        lines.append("Mode: \(boatFactsRunner.isProvingRun || boatFactsTestCheckCard != nil || boatFactsRunRecords.contains(where: \.isProvingRun) ? "test check (proving)" : "run")")
        if let card = boatFactsTestCheckCard {
            lines.append("Card: \(card.brand.rawValue) \(CardDigits.grouped(card.number))")
        }
        lines.append("")

        // MARK: Records
        lines.append("=== RECORDS (newest first) ===")
        if boatFactsRunRecords.isEmpty {
            lines.append("(none recorded)")
        }
        for record in boatFactsRunRecords {
            lines.append(
                "[\(record.outcome.rawValue.capitalized)] \(record.brand) \(record.number) — hull \(record.hin) — ref \(record.reference) — \(BoatFactsRunner.amountLabel) — \(Int(record.milliseconds)) ms"
            )
            if let detail = record.detail {
                lines.append("        \(detail)")
            }
        }
        lines.append("")

        // MARK: Page trace
        lines.append("=== PAGE TRACE (per attempt, oldest first) ===")
        if boatFactsTrace.isEmpty {
            lines.append("(no trace — run never reached the page)")
        }
        for line in boatFactsTrace {
            lines.append(line.reportLine)
        }
        lines.append("")

        // MARK: Run log
        lines.append("=== RUN LOG (oldest first, most recent \(min(globalLogs.count, Self.flowLogEntryLimit))) ===")
        for entry in globalLogs.prefix(Self.flowLogEntryLimit).reversed() {
            lines.append("\(entry.formattedTime) [\(entry.level.rawValue)] \(entry.message)")
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// How many run-log entries the flow report carries. The log is capped
    /// upstream as well; this keeps a report readable when it is not.
    nonisolated static let flowLogEntryLimit = 300

    /// Empties the in-memory mirror of the BoatFacts history after the store
    /// itself was cleared. Only ever after a confirmed clear.
    func clearBoatFactsRecordsMirror() {
        boatFactsRecords = []
        log("Cleared the BoatFacts record history", level: .info)
    }

    // MARK: - Proving a payment can complete

    /// The cards a proving payment may be made with.
    ///
    /// Every card in the library, in the order they are held. Deliberately not
    /// filtered by result: a card's PPSR result says nothing about whether its
    /// bank will authorise $50, and narrowing the list by one would be the app
    /// deciding which of somebody's own cards they may spend money with.
    var provingCandidates: [TestCard] {
        cards.filter { $0.status != .testing }
    }

    /// Puts one genuine payment through, to prove a payment can complete.
    ///
    /// The amount is fixed at $50 and the path is the ordinary one — the same
    /// runner, the same routes, the same fallback rules. A proving payment that
    /// took a shortcut would prove only that the shortcut works, which is the
    /// mistake the whole diagnostic was making.
    ///
    /// - Parameter onFinished: called once the payment has landed, so the
    ///   screen that asked can re-read the proof.
    func provePaymentCompletes(with card: TestCard, onFinished: @escaping () -> Void) {
        guard !isBusyRunning else {
            log("A run is already in progress — nothing was sent", level: .warning)
            onFinished()
            return
        }
        log(
            "Proving a payment can complete: one real \(WayAmount.fifty.label) payment on "
                + "\(card.brand.rawValue) \(CardDigits.grouped(card.number)). This is real money.",
            level: .warning
        )
        startWayRun(
            on: [card],
            description: "proving payment",
            amount: .fifty,
            isProving: true,
            onFinished: onFinished
        )
    }

    /// Every payment ever made with one card, newest first.
    func wayPayments(for card: TestCard) -> [WayPaymentRecord] {
        let digits = CardDigits.plain(card.number)
        return wayPaymentRecords.filter {
            $0.cardID == card.id || (!digits.isEmpty && CardDigits.plain($0.number) == digits)
        }
    }

    // MARK: - Double-checking failed PPSR reports

    /// Notes a failed card as needing a second opinion, and starts one if due.
    ///
    /// Called from every path that can produce a PPSR fail. Deliberately exempt
    /// from the exit-country warning: the payment service is Australian and does
    /// not care where the phone is, so a second opinion never raises a popup and
    /// never waits on one.
    private func noteFailForDoubleCheck(_ card: TestCard, startNow: Bool = false) {
        guard doubleCheckFailedWithTokenise else { return }
        // A fail that has already been argued out is never re-offered. Without
        // this a card the bank always accepts would loop between the queue and
        // the fail list forever, buying a paid report every time round.
        guard card.isEligibleForSecondOpinion else {
            if card.isFailConfirmed {
                log(
                    "\(card.brand.rawValue) \(CardDigits.grouped(card.number)) — not double-checked again: "
                        + "this fail was already confirmed by a second PPSR check.",
                    level: .info
                )
            }
            return
        }
        pendingDoubleCheckSubjects[card.id] = .ppsrFail
        guard !pendingDoubleCheckIDs.contains(card.id) else { return }
        pendingDoubleCheckIDs.append(card.id)
        if startNow || doubleCheckTiming == .immediately {
            startDoubleCheckPass()
        }
    }

    /// Notes a passed card as needing a tokenise confirmation, and starts one if due.
    ///
    /// The mirror of `noteFailForDoubleCheck`. A pass is confirmed by the bank
    /// accepting the card; a bank decline contradicts it, and the contradiction
    /// is logged and re-tested rather than trusted blindly.
    private func notePassForConfirmation(_ card: TestCard, startNow: Bool = false) {
        guard doubleCheckFailedWithTokenise else { return }
        guard card.isEligibleForConfirmation else { return }
        pendingDoubleCheckSubjects[card.id] = .ppsrPass
        guard !pendingDoubleCheckIDs.contains(card.id) else { return }
        pendingDoubleCheckIDs.append(card.id)
        if startNow || doubleCheckTiming == .immediately {
            startDoubleCheckPass()
        }
    }

    /// Drains the waiting fails, one card at a time.
    ///
    /// One worker, never two: a second opinion is a real request against a real
    /// payment service, and running a handful of them at once is how a rate limit
    /// turns a queue of honest answers into a queue of shrugs.
    private func startDoubleCheckPass() {
        guard doubleCheckFailedWithTokenise else { return }
        guard doubleCheckTask == nil else { return }
        guard !pendingDoubleCheckIDs.isEmpty else { return }

        if let complaint = PayAdvantageStore.customerCodeComplaint(payCustomerCode) {
            log(
                "No fails were double-checked — \(complaint). Every failed card is exactly as the report left it.",
                level: .warning
            )
            pendingDoubleCheckIDs.removeAll()
            pendingDoubleCheckSubjects.removeAll()
            return
        }

        isDoubleChecking = true
        doubleCheckTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.doubleCheckTask = nil
                self.isDoubleChecking = false
            }

            var total = DoubleCheckRunner.Tally()
            var confirmed: [TestCard] = []

            // Drained in a loop rather than in one shot: with the immediate
            // timing, more fails land while this pass is running, and they
            // belong to the same pass rather than to a second one queued behind.
            while !self.pendingDoubleCheckIDs.isEmpty, !Task.isCancelled {
                let batch = self.pendingDoubleCheckIDs
                let batchSubjects = self.pendingDoubleCheckSubjects
                self.pendingDoubleCheckIDs.removeAll()
                for id in batch {
                    self.pendingDoubleCheckSubjects.removeValue(forKey: id)
                }

                let byID = Dictionary(
                    self.cards.map { ($0.id, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                let due = batch.compactMap { id -> TestCard? in
                    guard let card = byID[id], card.status != .testing else { return nil }
                    switch batchSubjects[id] {
                    case .ppsrPass:
                        return card.isEligibleForConfirmation ? card : nil
                    case .ppsrFail, .boatFactsDecline:
                        return card.isEligibleForSecondOpinion ? card : nil
                    case .payWayDecline:
                        return card
                    case nil:
                        return card.isEligibleForConfirmation ? card : nil
                    }
                }
                guard !due.isEmpty else { continue }

                self.log(
                    "Double-checking \(due.count) failed card\(due.count == 1 ? "" : "s") with the payment service — zero amount, no capture, no fees",
                    level: .info
                )

                let runner = DoubleCheckRunner()
                runner.onLog = { [weak self] message, level in
                    self?.log(message, level: level)
                }
                runner.onConfirmedDead = { card in
                    confirmed.append(card)
                }
                // Nothing to do beyond the card's own flag: membership of the
                // Verify list reads straight off the card.
                runner.onNeedsPayWayVerify = { _ in }
                runner.onCardFinished = { [weak self] _ in
                    self?.persistCards()
                }
                let tally = await runner.run(
                    cards: due,
                    subjects: batchSubjects,
                    service: self.makeTokenisationService(),
                    isStopped: { self.isStopping }
                )
                total.checked += tally.checked
                total.revived += tally.revived
                total.confirmed += tally.confirmed
                total.unclear += tally.unclear

                self.tokenisationRecords = TokenisationRecordStore.shared.load()
                if runner.blockedReason != nil {
                    // Every card behind this one would be refused the same way.
                    self.pendingDoubleCheckIDs.removeAll()
                    self.pendingDoubleCheckSubjects.removeAll()
                    break
                }
            }

            self.finishDoubleCheckPass(tally: total, confirmed: confirmed)
        }
    }

    /// Lands a finished pass: removals, the tally, one plain summary line, and
    /// the second PPSR check every rescued card is now owed.
    private func finishDoubleCheckPass(tally: DoubleCheckRunner.Tally, confirmed: [TestCard]) {
        guard tally.didAnything || !confirmed.isEmpty else { return }
        lastDoubleCheckTally = tally

        if !confirmed.isEmpty {
            certifyDeathCertificateCandidates(confirmed)
        }

        var parts: [String] = ["\(tally.checked) result\(tally.checked == 1 ? "" : "s") confirmed by the tokenise test"]
        if tally.revived > 0 { parts.append("\(tally.revived) contradicted by the bank") }
        if tally.confirmed > 0 { parts.append("\(tally.confirmed) agreed with by the bank") }
        if tally.unclear > 0 { parts.append("\(tally.unclear) could not be told either way") }
        log(
            "Second opinion: \(parts.joined(separator: ", "))",
            level: tally.revived > 0 ? .success : .info
        )
        persistCards()
        requeueRescuedCards()
    }

    // MARK: - Death certificates

    /// What a tokenise-confirmed fail still owes before it can remove a card:
    /// enough independent fail votes (DeathCertaintyPolicy: ≥3 of 4 systems).
    ///
    /// `confirmed` holds cards the bank just agreed were dead. Certain-dead
    /// cards (PPSR / PayWay / BoatFacts / Tokenise — any three) seal and move
    /// to Removed. Fewer votes keep the card in the library and open a
    /// certificate for the missing systems.
    private func certifyDeathCertificateCandidates(_ confirmed: [TestCard]) {
        var certified: [TestCard] = []
        for card in confirmed {
            let shown = "\(card.brand.rawValue) \(CardDigits.grouped(card.number))"
            let snap = DeathCertaintyPolicy.snapshot(for: card)
            card.sealAsCertainDeadIfReady(note: snap.summary)
            if snap.isCertainDead {
                certified.append(card)
                continue
            }
            // Still short of 3/4 — ask for whichever register has not spoken.
            if !card.hasConclusivePPSRFail {
                if BINCompatibilityStore.shared.isIncompatible(bin: card.binPrefix, with: .ppsr) {
                    log("\(shown) — PPSR death-certificate check skipped because BIN \(card.binPrefix) is marked not compatible with PPSR. \(snap.summary).", level: .info)
                } else {
                    pendingDeathCertificateIDs.insert(card.id)
                    log("\(shown) — \(snap.summary). Death certificate open: a PPSR check adds a vote before removal.", level: .info)
                }
            } else if !card.hasBoatFactsDecline {
                if BINCompatibilityStore.shared.isIncompatible(bin: card.binPrefix, with: .boatFacts) {
                    log("\(shown) — BoatFacts death-certificate check skipped because BIN \(card.binPrefix) is marked not compatible with BoatFacts. \(snap.summary).", level: .info)
                } else {
                    pendingDeathCertificateIDs.insert(card.id)
                    log("\(shown) — \(snap.summary). Death certificate open: a \(BoatFactsRunner.amountLabel) BoatFacts report adds a vote before removal.", level: .info)
                }
            } else if !card.hasPayWayDecline {
                pendingDeathCertificateIDs.insert(card.id)
                log("\(shown) — \(snap.summary). Death certificate open: a PayWay charge (or Verify) adds the third fail vote before removal.", level: .info)
            } else {
                pendingDeathCertificateIDs.insert(card.id)
                log("\(shown) — \(snap.summary). Still short of \(DeathCertaintyPolicy.requiredFailVotes) fail votes — card stays in library.", level: .info)
            }
        }
        if !certified.isEmpty {
            if autoPurgeVerifiedDead {
                moveToRemoved(certified, reason: .verifiedFail)
                log(
                    "Moved \(certified.count) certain-dead card\(certified.count == 1 ? "" : "s") to Removed — \(DeathCertaintyPolicy.requiredFailVotes)/\(DeathCertaintyPolicy.systemsCount) systems failed",
                    level: .info
                )
            } else {
                log(
                    "Sealed \(certified.count) certain-dead card\(certified.count == 1 ? "" : "s") (\(DeathCertaintyPolicy.requiredFailVotes)/\(DeathCertaintyPolicy.systemsCount) systems) — kept in Dead because Remove Verified Fails is off",
                    level: .info
                )
            }
        }
        runDeathCertificates()
    }

    /// Certifies whatever death certificates are complete, whenever a verdict
    /// lands.
    ///
    /// It never starts a run. A PPSR fail never buys a BoatFacts report on its
    /// own, and a BoatFacts decline never starts a PPSR check on its own — the
    /// registers only ever run when you start them. A certificate opened by the
    /// tokenise pass waits for you to run the other register on the card
    /// yourself (the manual "Verify via BoatFacts / PPSR" actions), and settles
    /// the moment that verdict lands. Cards already failed by both registers
    /// certify on the spot; legs a card's BIN rules out are closed for good.
    private func runDeathCertificates() {
        guard !pendingDeathCertificateIDs.isEmpty else { return }
        let byID = Dictionary(
            cards.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let pending = pendingDeathCertificateIDs.compactMap { byID[$0] }
        guard !pending.isEmpty else { return }

        // Re-read each card rather than trusting why it was queued: legs land
        // out of order, and a card both registers have failed by now is
        // certified however it got here.
        for card in pending {
            card.sealAsCertainDeadIfReady()
        }
        let certified = pending.filter(\.isCertainDead)
        let stillPending = pending.filter { !$0.isCertainDead }
        let rawOwedBoatFacts = stillPending.filter { !$0.hasBoatFactsDecline }
        let rawOwedPPSR = stillPending.filter { $0.hasBoatFactsDecline && !$0.hasConclusivePPSRFail }

        let skippedBoatFacts = rawOwedBoatFacts.filter {
            BINCompatibilityStore.shared.isIncompatible(bin: $0.binPrefix, with: .boatFacts)
        }
        let skippedPPSR = rawOwedPPSR.filter {
            BINCompatibilityStore.shared.isIncompatible(bin: $0.binPrefix, with: .ppsr)
        }

        for card in certified {
            pendingDeathCertificateIDs.remove(card.id)
        }
        for card in skippedBoatFacts + skippedPPSR {
            pendingDeathCertificateIDs.remove(card.id)
        }
        if !skippedBoatFacts.isEmpty {
            log("Skipped \(skippedBoatFacts.count) BoatFacts death-certificate check(s) for BINs marked incompatible with BoatFacts.", level: .info)
        }
        if !skippedPPSR.isEmpty {
            log("Skipped \(skippedPPSR.count) PPSR death-certificate check(s) for BINs marked incompatible with PPSR.", level: .info)
        }
        if !certified.isEmpty {
            if autoPurgeVerifiedDead {
                moveToRemoved(certified, reason: .verifiedFail)
                log(
                    "Moved \(certified.count) certain-dead card\(certified.count == 1 ? "" : "s") to Removed — \(DeathCertaintyPolicy.requiredFailVotes)/\(DeathCertaintyPolicy.systemsCount) systems failed",
                    level: .info
                )
            } else {
                log(
                    "Sealed \(certified.count) certain-dead card\(certified.count == 1 ? "" : "s") — kept in Dead because Remove Verified Fails is off",
                    level: .info
                )
            }
        }
        // Certificates still short of 3/4 stay open for a run you start yourself.
    }

    /// Settles a PPSR verdict that ran as a verify leg, when one is open.
    ///
    /// The mirror of `applyBoatFactsRecord`'s paid leg. A pass is the second
    /// register contradicting the first: the card returns to Working (the
    /// pass itself does that), and the register whose fail the bank and PPSR
    /// both just overturned earns its permanent BIN mark. A fail is NOT the
    /// second register agreeing the way a death certificate's would — the
    /// bank accepted this card at zero dollars, so it is never written off
    /// here; it stays in Needs PayWay Verify for the $20 payment.
    private func settlePPSRVerifyLeg(_ card: TestCard, wasWaitingForVerify: Bool, failedRegister: RegisterTest?, success: Bool) {
        guard wasWaitingForVerify else { return }
        let shown = "\(card.brand.rawValue) \(CardDigits.grouped(card.number))"
        if success {
            switch failedRegister {
            case .boatFacts:
                BINCompatibilityStore.shared.markIncompatible(bin: card.binPrefix, with: .boatFacts)
                log(
                    "\(shown) — PPSR passed it, settling Verify: back to Working. BIN \(card.binPrefix) is marked not compatible with BoatFacts.",
                    level: .success
                )
            case .ppsr, nil:
                log("\(shown) — PPSR passed it, settling Verify: back to Working.", level: .success)
            }
        } else {
            log(
                "\(shown) — PPSR failed it too, but the bank accepted the tokenise test, so the card is not written off. It stays in Needs PayWay Verify for the $20 payment.",
                level: .warning
            )
        }
    }

    /// Settles a death certificate with a PPSR verdict, when one is open.
    ///
    /// The PPSR leg of a certificate runs through the ordinary queue, so its
    /// verdict is read where every PPSR verdict is read. A fail is the second
    /// register agreeing — the certificate is complete and the card leaves the
    /// library. A pass tears the certificate up: the bank and BoatFacts both
    /// accepted this card, and the contradiction is said out loud.
    private func settlePPSRDeathCertificateLeg(_ card: TestCard, success: Bool) {
        guard pendingDeathCertificateIDs.contains(card.id) else { return }
        let shown = "\(card.brand.rawValue) \(CardDigits.grouped(card.number))"
        if success {
            pendingDeathCertificateIDs.remove(card.id)
            log("\(shown) — PPSR passed it, contradicting a BoatFacts decline the bank had confirmed. The death certificate is torn up; the card is Working and the disagreement is yours to judge.", level: .success)
        } else if card.hasBoatFactsDecline {
            let snap = DeathCertaintyPolicy.snapshot(for: card)
            card.sealAsCertainDeadIfReady(note: snap.summary)
            if card.isCertainDead {
                pendingDeathCertificateIDs.remove(card.id)
                if autoPurgeVerifiedDead {
                    moveToRemoved([card], reason: .verifiedFail)
                    log("\(shown) — \(snap.summary): certain-dead, card moved to Removed.", level: .error)
                } else {
                    log("\(shown) — \(snap.summary): certain-dead. Remove Verified Fails is off, so the card stays in Dead.", level: .error)
                }
            } else {
                log("\(shown) — PPSR failed; \(snap.summary) still short of \(DeathCertaintyPolicy.requiredFailVotes)/\(DeathCertaintyPolicy.systemsCount).", level: .warning)
            }
        }
    }

    /// Runs the second PPSR check every rescued card is waiting for.
    ///
    /// The half of the second opinion that was missing. A rescued card used to
    /// be put back in the queue and left there: the bank's contradiction was
    /// recorded, and then nothing settled it unless somebody happened to start
    /// another run. Now the argument finishes itself — and because a fail that
    /// lands on a rescued card settles that card for good (see
    /// `TestCard.recordResult`), it finishes exactly once.
    private func requeueRescuedCards() {
        guard !isRunning, !isStopping else { return }
        // Never while the app is mid-anything else that spends money, and never
        // on a card the queue rules would not have picked up anyway — an
        // expired card is a paid search with a known answer, rescue or no.
        let due = cards.filter { $0.needsRetest && $0.isWaitingInQueue }
        guard !due.isEmpty else { return }
        log(
            "Re-checking \(due.count) card\(due.count == 1 ? "" : "s") the bank contradicted — "
                + "a second PPSR report settles \(due.count == 1 ? "it" : "them") either way",
            level: .info
        )
        startRun(on: due, description: "second-opinion re-checks", wave: 1, of: 1)
    }

    /// Builds the payment service from the current settings and Keychain login.
    private func makeTokenisationService() -> PayAdvantageService {
        PayAdvantageService(
            baseURLString: payBaseURL,
            credentials: PayAdvantageStore.credentials,
            customerCode: payCustomerCode
        )
    }

    /// The same service, for the actions that move money.
    ///
    /// Built fresh per action rather than held, so a login or address edited in
    /// Settings takes effect on the very next charge instead of the next launch.
    func makeMoneyService() -> any MoneyServicing {
        makeTokenisationService()
    }

    /// Asks the payment service what really happened to an unclear attempt.
    ///
    /// The only place a tokenisation is ever re-asked about, and it never
    /// re-sends a card — it asks by the attempt's own reference. A conclusive
    /// answer moves the card; an unclear one only annotates the record.
    func checkUndeterminedTokenisation(_ record: TokenisationRecord) async {
        let service = makeTokenisationService()
        // Asked by the service's own code when the attempt got far enough to
        // produce one: that is the identifier the by-code lookup accepts.
        let result = await service.checkStatus(
            externalID: record.externalID,
            authorizationCode: record.authorizationCode
        )

        let updated: TokenisationRecord
        switch result {
        case .tokenised(let authorizationCode, let accountCode, let cvnResponse, let status):
            updated = record.updated(
                outcome: .tokenised,
                authorizationCode: authorizationCode ?? record.authorizationCode,
                accountCode: accountCode,
                cvnResponse: cvnResponse,
                status: status,
                errorMessage: nil
            )
            if let card = cards.first(where: { $0.id == record.cardID }) {
                card.applyTokenisation(updated)
                log(
                    "\(updated.brand) \(updated.number) — status check stored it as \(accountCode). "
                        + "Moved to Working / Passed.",
                    level: .success
                )
            }

        case .declined(let reason, let failCode, let cvnResponse):
            updated = record.updated(
                outcome: .declined,
                authorizationCode: record.authorizationCode,
                accountCode: nil,
                cvnResponse: cvnResponse,
                status: nil,
                errorMessage: reason ?? failCode ?? "Declined."
            )
            if let card = cards.first(where: { $0.id == record.cardID }) {
                card.applyTokenisation(updated)
                log(
                    "\(updated.brand) \(updated.number) — status check: declined. Kept as a badge, not a result.",
                    level: .error
                )
            }

        case .undetermined(let reason, _):
            updated = record.updated(
                outcome: .undetermined,
                authorizationCode: record.authorizationCode,
                accountCode: nil,
                cvnResponse: nil,
                status: nil,
                errorMessage: reason
            )
            log("\(updated.brand) \(updated.number) — status check still unclear: \(reason)", level: .warning)

        case .notAttempted(let reason):
            updated = record.updated(
                outcome: .undetermined,
                authorizationCode: record.authorizationCode,
                accountCode: nil,
                cvnResponse: nil,
                status: nil,
                errorMessage: reason
            )
            log("\(updated.brand) \(updated.number) — status check could not run: \(reason)", level: .warning)

        case .requestRejected(let reason, let statusCode):
            // The lookup itself was refused, which says nothing at all about
            // the card. The attempt stays unclear, exactly as it was.
            updated = record.updated(
                outcome: .undetermined,
                authorizationCode: record.authorizationCode,
                accountCode: nil,
                cvnResponse: nil,
                status: nil,
                errorMessage: reason
            )
            log(
                "\(updated.brand) \(updated.number) — the payment service refused the status "
                    + "check (HTTP \(statusCode)): \(reason)",
                level: .error
            )
        }

        TokenisationRecordStore.shared.replace(updated)
        tokenisationRecords = TokenisationRecordStore.shared.load()
        persistCards()
    }

    // MARK: - Deleting tokenisation history

    /// Deletes every trace of tokenisation history, end to end.
    ///
    /// Clears the attempt log, the record on every card and removed card, the
    /// Tokenised status those cards carry, and the permanent history rows that
    /// came out of a tokenisation — then writes all of it to disk in one go.
    ///
    /// Money history is deliberately left alone. A charge, hold or capture is a
    /// record of money that actually moved, and that is an account nobody
    /// should be able to delete by tidying up a card list. With the stored-card
    /// codes gone, no further money action can run against those cards until
    /// they are tokenised again, which is the safe way round.
    @discardableResult
    func purgeTokenisationHistory() -> TokenisationPurgeReport {
        // Never mid-run: the runner is holding records it is about to write, and
        // deleting the store underneath it would put them straight back.
        guard !isTokenisationRun else {
            log("Tokenisation history not deleted — a tokenise run is in progress", level: .warning)
            return TokenisationPurgeReport()
        }

        let report = TokenisationHistoryPurge.purge(cards: cards, removedCards: removedCards)
        tokenisationRecords = []
        tokenisationRunRecords = []
        lastTokenisationSummary = nil
        showTokenisationResultSheet = false
        tokenTally = TokenisationRunner.Tally()
        lastTokenisationPurge = report

        guard !report.isEmpty else { return report }
        // Written out now rather than on the next change: the point of the purge
        // is that nothing survives a relaunch.
        persistence.saveCardsNow(cards)
        persistence.saveRemovedCards(removedCards)
        CardLedger.shared.flush()
        refreshStandbyActivity()
        publishQuickState()
        log(report.summary, level: report.didClearEverything ? .info : .warning)
        return report
    }

    /// The one-time clear-out on the first launch of this build.
    ///
    /// Every stored verdict recorded before now came from the reader that could
    /// file an unclear answer as a working card, and nothing in a finished
    /// record says which ones those were. They are indistinguishable after the
    /// fact, so they all go rather than some of them being trusted.
    private func purgeTokenisationHistoryOnceIfNeeded() {
        guard TokenisationHistoryPurge.needsFirstRun() else { return }
        let report = purgeTokenisationHistory()
        // Only marked done once a read-back confirms nothing is left. If a store
        // could not be written the pass runs again next launch.
        if report.didClearEverything {
            TokenisationHistoryPurge.markFirstRunDone()
        }
        guard !report.isEmpty else { return }
        log(
            "Cleared every tokenisation recorded before this update — they were read by the old code, which could report an unclear answer as a working card. \(report.summary).",
            level: .warning
        )
    }

    /// The one-time move onto the rule that only PPSR decides a result.
    ///
    /// Runs once, reports what it did, and is deliberately loud about it: a
    /// card silently changing status between launches is the sort of thing that
    /// makes an app impossible to trust, so this says exactly how many moved
    /// and why.
    private func migrateCardResultsOnceIfNeeded() {
        guard CardResultMigration.needsFirstRun() else { return }
        let report = CardResultMigration.migrate(cards: cards, removedCards: removedCards)
        lastResultMigration = report

        // The permanent history, swept again on its own terms.
        //
        // The tokenise purge above will not do it on a device that has already
        // run it: it is marked done for good, and it never dropped a *payment*
        // decline in the first place. Those rows are the ones that quietly keep
        // a number out of every future import on a bank's say-so, so the sweep
        // is repeated here under the rule that now governs the store — PPSR
        // only — rather than left to a pass that has already been and gone.
        let historyRows = CardLedger.shared.forgetTokenisationHistory()

        CardResultMigration.markFirstRunDone()

        if historyRows > 0 {
            CardLedger.shared.flush()
            log(
                "Cleared \(historyRows) permanent-history row\(historyRows == 1 ? "" : "s") that came from a bank rather than a PPSR report. "
                    + "Those numbers are no longer held out of imports — only a real PPSR fail does that now.",
                level: .warning
            )
        }

        guard !report.isEmpty else { return }
        persistence.saveCardsNow(cards)
        persistence.saveRemovedCards(removedCards)
        log(
            "Only a PPSR check decides a card's result now. \(report.summary). "
                + "Cards judged by a real report were left exactly as they were (\(report.leftAlone)).",
            level: .warning
        )
    }

    /// Runs one wave. Everything below here is the batch machinery as it was.
    ///
    /// - Parameter resumedFrom: Set when this wave is the unfinished rest of a
    ///   wave that stopped mid-way: how many of it had finished, and how many it
    ///   had to begin with. Only the wording changes; the cards passed in are
    ///   already just the ones left.
    private func startRun(
        on cardsToTest: [TestCard],
        description: String,
        wave: Int,
        of totalWaves: Int,
        resumedFrom: (completed: Int, total: Int)? = nil
    ) {
        guard !cardsToTest.isEmpty else {
            log("No \(description) to run", level: .warning)
            return
        }
        guard !isBusyRunning else {
            log("A run is already in progress", level: .warning)
            return
        }
        isPaused = false
        isStopping = false
        isCuttingOff = false
        currentWave = wave
        currentWaveCount = totalWaves
        // The rescue budget is per card per run, so both of these belong to the
        // wave about to start rather than to the session.
        rescuedCardIDs = []
        stallReturns = []
        // The resume point starts as the whole wave and shrinks card by card.
        unstartedWaveIDs = cardsToTest.map(\.id)
        inFlightWaveIDs = []
        cutOffWaveIDs = []

        let waveNote = totalWaves > 1 ? " (wave \(wave) of \(totalWaves))" : ""
        if let resumedFrom {
            log("Resuming\(waveNote.isEmpty ? "" : " wave \(wave) of \(totalWaves)") — \(cardsToTest.count) card\(cardsToTest.count == 1 ? "" : "s") left of \(resumedFrom.total), \(resumedFrom.completed) already finished", level: .info)
        }
        log("Starting batch test: \(cardsToTest.count) cards\(waveNote), max \(maxConcurrency) concurrent, budget \(Int(testTimeout))s per card, route \(network.mode.displayName)")
        isRunning = true
        runCoordinator.noteStarted()
        batchTally = BatchTally()
        lastDoubleCheckTally = nil
        batchTotal = cardsToTest.count
        batchStartedAt = Date()
        backgroundActivity.setKeepScreenAwake(true)
        // One isolated browser lane per concurrency slot, built once for the
        // whole run rather than a cold private browser per card.
        engine.prepareLanes()
        let pillLabel = totalWaves > 1
            ? "\(description.localizedCapitalized) \(wave)/\(totalWaves)"
            : description.localizedCapitalized
        runActivity.start(total: cardsToTest.count, label: pillLabel)

        batchTask = Task { [weak self] in
            guard let self else { return }
            configureEngine()

            await withTaskGroup(of: Void.self) { group in
                var running = 0
                var position = 0
                // The queue can grow while it is being worked through: a card that
                // stops responding on the last step is handed back and appended
                // here, which is what "moved to the back of the run" actually means.
                // Written as an index over a mutable list rather than `for card in`
                // for exactly that reason — a `for` loop over the original array
                // could never see the additions.
                var queue = cardsToTest
                var index = 0
                // When the last "cooling down" note went out. A cooldown can run
                // for ten minutes, and the wait loop turns over every 400ms —
                // which was fifteen hundred identical Live Activity updates for
                // a message that never changed.
                var lastCooldownNoteAt: ContinuousClock.Instant?

                while true {
                    if isStopping || Task.isCancelled { break }

                    if index >= queue.count {
                        // Nothing left to start. Anything still in flight may yet
                        // hand a card back, so the group is drained one task at a
                        // time and the queue re-checked, rather than assumed final.
                        guard running > 0 else { break }
                        await group.next()
                        running -= 1
                        queue.append(contentsOf: takeStallReturns())
                        continue
                    }

                    while isPaused && !isStopping && !Task.isCancelled {
                        do {
                            try await Task.sleep(for: .milliseconds(300))
                        } catch {
                            break
                        }
                    }

                    if isStopping || Task.isCancelled { break }

                    // Pacing from evidence: during a rate limit, challenge,
                    // maintenance or connection cooldown, no new paid check
                    // starts. In-flight work keeps running; the queue stays
                    // intact and resumes the moment the cooldown ends.
                    if CooldownController.shared.isActive {
                        if running >= runConcurrency {
                            await group.next()
                            running -= 1
                            queue.append(contentsOf: takeStallReturns())
                        } else {
                            let now = ContinuousClock.now
                            if lastCooldownNoteAt.map({ now - $0 >= .seconds(5) }) ?? true {
                                lastCooldownNoteAt = now
                                pushRunActivity(currentRunPhase, note: "Cooling down — resuming shortly")
                            }
                            do {
                                try await Task.sleep(for: .milliseconds(400))
                            } catch {
                                break
                            }
                        }
                        continue
                    }

                    if running >= runConcurrency {
                        await group.next()
                        running -= 1
                        queue.append(contentsOf: takeStallReturns())
                    }

                    let card = queue[index]
                    index += 1
                    running += 1
                    position += 1
                    let vin = VINGenerator.generate()
                    let email = resolveEmail()
                    card.status = .testing
                    // The card has left the "never started" list and joined the
                    // in-flight one; the saved place moves with it, so a kill
                    // between here and its verdict resumes with this card first.
                    unstartedWaveIDs.removeAll { $0 == card.id }
                    inFlightWaveIDs.append(card.id)
                    persistResumePoint()

                    let check = VINCheck(
                        vin: vin,
                        email: email,
                        card: card,
                        // Placeholder only — the engine claims a lane from the
                        // pool and writes the real slot onto the check.
                        sessionIndex: 0
                    )
                    // Numbered by place in the run. Lane numbers repeat as checks
                    // reuse slots, so `batchPosition` is the stable row identity.
                    check.batchPosition = position
                    // One trip to the back of the queue per card per run. The second
                    // attempt still gets its automatic second press; what it does not
                    // get is another place in the queue, which is how a card ends up
                    // circling a run forever.
                    check.allowsStallRequeue = !rescuedCardIDs.contains(card.id)
                    checks.insert(check, at: 0)
                    activeTestCount += 1

                    group.addTask { [engine, testTimeout] in
                        let outcome = await engine.runCheck(check, timeout: testTimeout)
                        await MainActor.run {
                            self.activeTestCount -= 1
                            self.inFlightWaveIDs.removeAll { $0 == card.id }
                            let willRetry = self.handleOutcome(outcome, card: card, check: check, vin: vin)
                            self.batchTally.record(
                                outcome,
                                duration: check.duration ?? 0,
                                route: check.route,
                                category: check.responseCategory,
                                certainty: check.submitCertainty,
                                willRetryInThisRun: willRetry
                            )
                            self.refreshRunActivity()
                            // A card that just passed is a new line to copy, and
                            // persisting is what carries that to the standby pill.
                            self.persistCards()
                            // One card further along: written down before the
                            // next one starts, so nothing between here and there
                            // can lose it.
                            self.persistResumePoint()
                        }
                    }
                }

                await group.waitForAll()
            }

            finishBatch()
        }
    }

    /// Hands over any cards a stall gave back, emptying the letterbox.
    ///
    /// The run loop and the checks it starts cannot share a list directly, so the
    /// child tasks drop cards here and the loop collects them at the two points
    /// where it is already waiting.
    private func takeStallReturns() -> [TestCard] {
        guard !stallReturns.isEmpty else { return [] }
        let returned = stallReturns
        stallReturns = []
        // Back in the run, so back in the saved place too.
        unstartedWaveIDs.append(contentsOf: returned.map(\.id))
        return returned
    }

    private func finishBatch() {
        let tally = batchTally
        let stoppedEarly = isStopping || Task.isCancelled

        if stoppedEarly {
            // A stop keeps the run's place rather than throwing it away. The
            // cards never started, any that were cut off, and every later wave
            // are written down in the order they were going to run, so Resume
            // is one button and does exactly what it says.
            //
            // Named for what happened, not for which button was used: a hold
            // with nothing in flight cut nothing off, and a run the system
            // ended was interrupted rather than stopped.
            let halt: BatchHalt
            if stoppedBySuspension {
                halt = .interrupted
            } else if isCuttingOff, tally.cutOff > 0 {
                halt = .cutOff
            } else {
                halt = .stopped
            }
            if let plan = resumePlan(halt: halt) {
                wavePlan = plan
                BatchWaveStore.save(plan)
                let cutNote = tally.cutOff > 0 ? ", \(tally.cutOff) cut off" : ""
                log("Run stopped at \(tally.total) of \(batchTotal)\(cutNote) — \(plan.remaining.count) card(s) saved to resume from", level: .warning)
            } else {
                wavePlan = nil
                BatchWaveStore.clear()
            }
        } else if var plan = wavePlan, !plan.isEmpty {
            plan.wavesDone += 1
            plan.waveRemainder = 0
            plan.waveCompleted = 0
            plan.waveTotal = 0
            plan.halt = nil
            wavePlan = plan
            BatchWaveStore.save(plan)
        } else {
            // The run is over. The per-card place written during it would
            // otherwise offer to resume a run with nothing left in it.
            wavePlan = nil
            BatchWaveStore.clear()
        }
        activePlanFrame = nil
        unstartedWaveIDs = []
        inFlightWaveIDs = []
        cutOffWaveIDs = []

        previousBatchResult = lastBatchResult
        let finished = BatchResult(
            working: tally.working,
            dead: tally.dead,
            requeued: tally.requeued,
            total: tally.total,
            stoppedEarly: stoppedEarly,
            cutOff: tally.cutOff,
            medianSeconds: Self.median(of: tally.durations),
            slowestSeconds: tally.durations.max(),
            preferredCount: tally.preferredCount,
            fallbackCount: tally.fallbackCount,
            categoryCounts: tally.categoryCounts,
            ambiguousSubmits: tally.ambiguousSubmits
        )
        lastBatchResult = finished
        recordInHistory(finished)
        recordExitIPFailureIfNeeded(tally: tally)

        isRunning = false
        runCoordinator.noteStopped(reason: stoppedEarly ? "stopped early" : nil)
        isPaused = false
        isStopping = false
        isCuttingOff = false
        stoppedBySuspension = false
        batchTask = nil
        // A run is the most expensive thing this app does and the worst thing to
        // lose, so its results are written out now rather than left waiting on the
        // debounce that normally covers ordinary edits.
        persistence.flushCardSaves()
        backgroundActivity.endGracePeriod()
        // A one-press check may still be in flight — it was allowed to start
        // alongside the batch and owns its lane until it lands. Zeroing the
        // counter here would make its completion tear down lanes twice.
        let loneCheckInFlight = activeTestCount > 0
        backgroundActivity.setKeepScreenAwake(loneCheckInFlight)
        if loneCheckInFlight {
            engine.tearDownIdleLanes()
        } else {
            // All browsing data dies with the lanes: the run is over.
            engine.tearDownLanes()
        }

        let cutOffNote = tally.cutOff > 0 ? ", \(tally.cutOff) cut off" : ""
        let summary = "\(tally.working) working, \(tally.dead) dead, \(tally.requeued) requeued\(cutOffNote)"
        if stoppedEarly {
            log("Batch stopped: \(summary)", level: .warning)
        } else {
            log("Batch complete: \(summary)", level: .success)
        }

        // A wave that has more behind it feels different from a run that is over,
        // because the decision waiting at the end of each is different.
        pulse(hasParkedWork ? .waveCheckpoint : .runFinished)
        passStreak = 0

        present(.batchResult)
        notifications.sendBatchComplete(working: tally.working, dead: tally.dead, requeued: tally.requeued)
        persistCards()
        publishRunSnapshot(tally: tally, stoppedEarly: stoppedEarly)

        // A stop is an instruction about the whole run, and that includes what
        // the run was about to do next.
        guard !stoppedEarly else { return }

        // The run is over, so the fails it produced can be put to the payment
        // service without competing with it for time or for the network.
        startDoubleCheckPass()

        // With the immediate timing the second opinions already happened, mid
        // run — which means `finishDoubleCheckPass` asked for the re-checks
        // while a run was still going and was refused, and the call above finds
        // nothing left to drain. Without this, a card the bank contradicted
        // would sit in the queue wearing its badge and never actually be
        // re-checked, which is the half of the second opinion that settles it.
        if doubleCheckTask == nil {
            requeueRescuedCards()
        }

        // A finished run may have completed a death certificate with its own
        // verdict — certify that here. Nothing else starts automatically: a
        // PPSR verdict never launches a BoatFacts run on its own, and a
        // BoatFacts verdict never launches a PPSR run on its own.
        runDeathCertificates()
    }

    /// Files a finished run in the trend the front page reads.
    ///
    /// A run that settled nothing at all is not recorded. Twenty timeouts is a
    /// network problem, and letting it land as a 0% batch would drag the rolling
    /// rate down over something that says nothing about a single card.
    private func recordInHistory(_ result: BatchResult) {
        recordBatchRecord(
            passed: result.working,
            dead: result.dead,
            requeued: result.requeued,
            total: result.total,
            stoppedEarly: result.stoppedEarly,
            finishedAt: result.finishedAt
        )
    }

    private func recordBatchRecord(
        passed: Int,
        dead: Int,
        requeued: Int,
        total: Int,
        stoppedEarly: Bool,
        finishedAt: Date = Date()
    ) {
        guard passed + dead > 0 else { return }
        batchHistory.insert(
            BatchRecord(
                finishedAt: finishedAt,
                passed: passed,
                dead: dead,
                requeued: requeued,
                total: total,
                stoppedEarly: stoppedEarly
            ),
            at: 0
        )
        if batchHistory.count > BatchHistoryStore.limit {
            batchHistory.removeLast(batchHistory.count - BatchHistoryStore.limit)
        }
        BatchHistoryStore.save(batchHistory)
    }

    /// Hands the finished run to the home screen widget and settles the pill.
    ///
    /// A frozen pill is deliberately left alone: the run only ended because the app
    /// was being suspended, so replacing "tap to resume" with a final tally would
    /// throw away the one useful thing it was offering.
    private func publishRunSnapshot(tally: BatchTally, stoppedEarly: Bool) {
        LastRunStore.save(
            LastRunSnapshot(
                passed: tally.working,
                dead: tally.dead,
                requeued: tally.requeued,
                total: batchTotal > 0 ? batchTotal : tally.total,
                finishedAt: Date(),
                stoppedEarly: stoppedEarly
            )
        )
        WidgetCenter.shared.reloadTimelines(ofKind: "PPSRLastRunWidget")

        if !runActivity.isFrozen {
            runActivity.finish(
                completed: tally.total,
                total: batchTotal > 0 ? batchTotal : tally.total,
                passed: tally.working,
                dead: tally.dead,
                requeued: tally.requeued
            )
        }
    }

    func pauseQueue() {
        guard isRunning, !isStopping else { return }
        isPaused = true
        pushRunActivityForCurrentRun(.paused)
        if activeTestCount > 0 {
            log("Queue paused — \(activeTestCount) check(s) already paid for will finish first", level: .warning)
        } else {
            log("Queue paused", level: .warning)
        }
    }

    func resumeQueue() {
        guard isRunning, isPaused else { return }
        isPaused = false
        pushRunActivityForCurrentRun(.running)
        log("Queue resumed", level: .info)
    }

    /// Stops the run without wasting the checks already paid for.
    ///
    /// No new card starts. Every check in flight is allowed to land and record
    /// its real verdict, and the run ends when the last of them has. The place
    /// is saved either way, so Resume picks up with the cards that never began.
    /// Holding Stop — `stopQueueNow()` — is the way to cut the in-flight checks
    /// off instead.
    func stopQueue() {
        guard isRunning, !isStopping else { return }
        isStopping = true
        isPaused = false
        pushRunActivityForCurrentRun(.stopping)
        if activeTestCount > 0 {
            log("Stopping — no new cards start, \(activeTestCount) paid check\(activeTestCount == 1 ? "" : "s") finishing first", level: .warning)
        } else {
            log("Stopping — nothing in flight", level: .warning)
        }
    }

    /// Stops the run and cuts off every check in flight, right now.
    ///
    /// The interrupted attempts are written into each card's history because a
    /// search may already have been charged, but they count against nothing and
    /// those cards go first when the run resumes. Can escalate a gentle stop
    /// that is taking too long. The lanes are torn down when the task group
    /// drains, in `finishBatch`.
    func stopQueueNow() {
        guard isRunning, !isCuttingOff else { return }
        isStopping = true
        isCuttingOff = true
        isPaused = false
        pushRunActivityForCurrentRun(.stopping, note: activeTestCount > 0 ? "Cutting off \(activeTestCount) check\(activeTestCount == 1 ? "" : "s")" : nil)
        log("Stopping now — cutting off \(activeTestCount) in-flight check\(activeTestCount == 1 ? "" : "s")", level: .warning)
        if isBoatFactsRun {
            boatFactsRunner.abortCurrentAttempt()
        }
        batchTask?.cancel()
        singleCardTask?.cancel()
        waveAuthorizeTask?.cancel()
    }

    /// Cuts off any in-flight run and waits for its tasks to drain before lock
    /// replaces this ViewModel. Flushes the card library and sealed ledger so
    /// a cancelled batch cannot race a freshly loaded snapshot on unlock.
    func haltForLock() async {
        if isRunning || isStartingRun {
            if isRunning {
                stopQueueNow()
            } else {
                isStopping = true
                isCuttingOff = true
                batchTask?.cancel()
                singleCardTask?.cancel()
                waveAuthorizeTask?.cancel()
            }
        }
        // Double-check tokenise runs on its own Task and must drain before the
        // automation graph is replaced — otherwise it keeps mutating / persisting
        // against a ViewModel that is no longer on screen.
        doubleCheckTask?.cancel()
        waveAuthorizeTask?.cancel()
        await waveAuthorizeTask?.value
        await batchTask?.value
        await singleCardTask?.value
        await doubleCheckTask?.value
        waveAuthorizeTask = nil
        batchTask = nil
        singleCardTask = nil
        doubleCheckTask = nil
        persistCards(allowingEmptyLibrary: true)
        CardLedger.shared.flush()
    }

    /// Runs the card again in whatever mode the app is currently in.
    ///
    /// Only a PPSR retest returns the card to the queue first. A payment or a
    /// tokenisation deliberately leaves `status` alone: those two are not
    /// verdicts, and this line used to be how a working card quietly left the
    /// Working tab — tapping Pay on a passed card demoted it to untested
    /// before PayWay had sent anything, so a successful payment landed its
    /// badge on a card that was no longer in the list drawing badges.
    func retestCard(_ card: TestCard) {
        // A card waiting in Verify is never re-tested on the register that
        // failed it — that answer is the one the bank already contradicted.
        // "Test it again" on such a card means the alternative register.
        if card.needsPayWayVerify, card.verifyFailedRegister != nil {
            verifyByAlternativeRegister(on: card)
            return
        }
        // Neither a payment nor a hull report is a verdict, so neither may
        // demote a card before its run has even started.
        if !tokeniseModeActive && !boatFactsModeActive {
            card.status = .untested
        }
        testSingleCard(card)
    }

    /// Verifies one Needs PayWay Verify card on the register that did not
    /// fail it.
    ///
    /// The alternative to the $20 PayWay verify: a pass from the register
    /// that never spoke against the card returns it to Working — the ordinary
    /// run machinery settles that — and the register whose fail the bank and
    /// this pass both overturned earns its permanent BIN mark. A fail or a
    /// decline never writes the card off: the bank accepted it at zero
    /// dollars, so the card stays in Verify for the $20 payment.
    func verifyByAlternativeRegister(on card: TestCard) {
        guard !isBusyRunning else {
            log("A run is already in progress — \(card.brand.rawValue) \(CardDigits.grouped(card.number)) waits for it to end", level: .warning)
            return
        }
        guard card.needsPayWayVerify else {
            // Not contradicted, so nothing to verify: an ordinary retest is
            // exactly what was asked for.
            retestOrdinary(card)
            return
        }
        // PayWay-only contradiction (no register failed it): offer PPSR — the
        // register that has not spoken — matching the Verify UI affordance.
        let alternative: RegisterTest
        if let failed = card.verifyFailedRegister {
            alternative = failed.alternative
        } else {
            alternative = .ppsr
        }
        guard !BINCompatibilityStore.shared.isIncompatible(bin: card.binPrefix, with: alternative) else {
            log(
                "\(card.brand.rawValue) \(CardDigits.grouped(card.number)) — \(alternative.displayName) verify skipped because BIN \(card.binPrefix) is marked not compatible with \(alternative.displayName). The $20 PayWay verify settles it instead.",
                level: .warning
            )
            return
        }
        switch alternative {
        case .boatFacts:
            log(
                "Verify via \(alternative.displayName) (\(BoatFactsRunner.amountLabel)): \(card.brand.rawValue) \(CardDigits.grouped(card.number)) — a paid report returns it to Working and marks BIN \(card.binPrefix) not compatible with PPSR",
                level: .info
            )
            startBoatFactsRun(on: [card], description: "BoatFacts verify")
        case .ppsr:
            log(
                "Verify via \(alternative.displayName): \(card.brand.rawValue) \(CardDigits.grouped(card.number)) — a pass returns it to Working\(card.verifyFailedRegister == .boatFacts ? " and marks BIN \(card.binPrefix) not compatible with BoatFacts" : "")",
                level: .info
            )
            runSingleCard(card, mode: .ppsr)
        }
    }

    /// The plain retest `retestCard` used to be, before verify routing.
    private func retestOrdinary(_ card: TestCard) {
        if !tokeniseModeActive && !boatFactsModeActive {
            card.status = .untested
        }
        testSingleCard(card)
    }

    /// Runs one queued card straight away, ahead of everything else waiting.
    func testCardNow(_ card: TestCard) {
        promoteCardToFrontOfQueue(card)
        testSingleCard(card)
    }

    /// Moves one card to the front of the queue without running it.
    ///
    /// The mirror of `skipCardToBackOfQueue`, and it has to clear the skip list
    /// as well as the manual order: a card explicitly skipped once would
    /// otherwise be dragged back behind everything else by the very rule that
    /// makes a skip stick.
    func promoteCardToFrontOfQueue(_ card: TestCard) {
        var skipped = skippedQueueIDs
        if skipped.contains(card.id) {
            skipped.removeAll { $0 == card.id }
            skippedQueueIDs = skipped
        }
        guard queueSort == .manual else { return }
        var order = manualQueueOrder.isEmpty ? orderedQueue.map(\.id) : manualQueueOrder
        order.removeAll { $0 == card.id }
        order.insert(card.id, at: 0)
        manualQueueOrder = order
    }

    /// Puts a removed card back in the library and sends it straight for testing.
    func restoreRemovedCardAndTest(_ entry: RemovedCard) {
        restoreRemovedCard(entry)
        // Looked up again rather than reusing `entry.card`: a restore whose
        // number is already in the library drops the entry without inserting
        // anything, and testing the orphan would spend money on a card no list
        // is showing.
        guard let live = cards.first(where: { CardDigits.sameNumber($0.number, entry.card.number) }) else {
            log("Restored card could not be found in the library, so nothing was tested", level: .warning)
            return
        }
        retestCard(live)
    }

    // MARK: - Where this connection leaves from

    /// Records wave failures against the current exit IP for ban heuristics.
    private func recordExitIPFailureIfNeeded(tally: BatchTally) {
        // Requeues (connection / stall / infra) used to be invisible here, so a
        // wave that only bounced never fed the ban heuristic. Count them with
        // dead institution fails; working passes still dilute the rate.
        let attempts = tally.working + tally.dead + tally.requeued
        guard attempts > 0 else { return }
        let failures = tally.dead + tally.requeued
        let reading = ExitCountryGuard.shared.freshReading
        let ip = reading?.ip ?? ""
        guard !ip.isEmpty else { return }
        ExitIPFailureStore.recordWave(
            ip: ip,
            countryCode: reading?.countryCode ?? "",
            attempts: attempts,
            failures: failures
        )
        if let snap = ExitIPFailureStore.snapshot(for: ip),
           snap.looksLikeIPBan,
           !snap.isAustralia {
            log(
                "Exit IP \(ip) has \(snap.failures)/\(snap.attempts) fails — this address may be banned. Switch to an Australian VPN (Mullvad → Australia).",
                level: .warning
            )
            vpnSuggestionMessage =
                "Exit IP \(ip) failed every recent PPSR check (\(snap.failures)/\(snap.attempts)). This IP may be banned — connect an Australian Mullvad relay."
        }
    }

    /// Soft banner copy when the phone is not on Mullvad or an IP looks banned.
    var vpnSuggestionMessage: String? = nil

    /// Refreshes the soft AU-VPN suggestion (non-blocking).
    func refreshVPNSuggestion() {
        if let ban = ExitIPFailureStore.banSuggestion() {
            vpnSuggestionMessage =
                "Exit IP \(ban.ip) failed every recent check (\(ban.failures)/\(ban.attempts)). This IP may be banned — use an Australian VPN."
            return
        }
        if network.mode != .mullvad {
            vpnSuggestionMessage =
                "Not using Mullvad. PPSR fails on non-Australian exits — connect an Australian VPN before long runs."
            return
        }
        if let reading = ExitCountryGuard.shared.freshReading, !reading.isAustralia {
            vpnSuggestionMessage =
                "Exit looks like \(reading.locationLine). Use an Australian Mullvad relay before burning more PPSR reports."
            return
        }
        vpnSuggestionMessage = nil
    }

    /// Warns about a non-Australian exit, then runs `action`.
    ///
    /// Never refuses. The only question this settles is whether the user sees
    /// the warning before the work starts or not at all — `action` runs either
    /// way, the moment they say so.
    private func warnAboutExitCountry(_ action: @escaping () -> Void) {
        // A run already going is never interrupted. The user accepted once for
        // this run, and every later card and wave belongs to that decision.
        if isRunning {
            action()
            return
        }

        let guardService = ExitCountryGuard.shared
        if let reading = guardService.freshReading, !guardService.needsWarning(reading) {
            noteExitCountry(reading)
            action()
            return
        }

        Task { [weak self] in
            guard let self else { return }
            let reading = await guardService.read()
            guard guardService.needsWarning(reading) else {
                self.noteExitCountry(reading)
                action()
                return
            }
            self.exitCountryPrompt = ExitCountryPrompt(reading: reading, proceed: action)
        }
    }

    /// Records a non-Australian exit against the run about to start.
    ///
    /// Written to the log rather than shown, so a page of odd results a week
    /// later still has the explanation attached to it.
    private func noteExitCountry(_ reading: ExitCountryReading) {
        guard !reading.isAustralia else { return }
        log(reading.logLine, level: .warning)
    }

    /// Continue Anyway.
    ///
    /// Takes the prompt rather than reading it back off this object: the alert
    /// clears its own binding as it closes, so by the time this runs the stored
    /// prompt may already be gone.
    func acceptExitCountry(_ prompt: ExitCountryPrompt) {
        exitCountryPrompt = nil
        ExitCountryGuard.shared.accept(prompt.reading)
        noteExitCountry(prompt.reading)
        prompt.proceed?()
    }

    /// Check Again — re-reads the exit, ignoring anything cached.
    ///
    /// An Australian answer closes the matter and lets the held work start.
    /// Anything else puts the warning back up with what it actually found.
    func recheckExitCountry(from prompt: ExitCountryPrompt) {
        exitCountryPrompt = nil
        Task { [weak self] in
            guard let self else { return }
            let reading = await ExitCountryGuard.shared.read(maxAge: 0)
            guard ExitCountryGuard.shared.needsWarning(reading) else {
                self.noteExitCountry(reading)
                prompt.proceed?()
                return
            }
            self.exitCountryPrompt = ExitCountryPrompt(reading: reading, proceed: prompt.proceed)
        }
    }

    /// Cancel — drops the warning and whatever it was holding.
    func dismissExitCountryWarning() {
        exitCountryPrompt = nil
    }

    /// The warning shown on opening the app and on every return to it.
    ///
    /// Always a fresh look, never the cached answer: the usual reason to leave
    /// this app is to go and change the VPN, so a two-minute-old reading is
    /// exactly the one that cannot be trusted here.
    func checkExitCountryOnForeground() {
        Task { [weak self] in
            guard let self else { return }
            let reading = await ExitCountryGuard.shared.read(maxAge: 0)
            guard ExitCountryGuard.shared.needsWarning(reading) else { return }
            // Never stacked on top of a warning already up, which would leave a
            // second one holding work behind a first one that does not.
            guard self.exitCountryPrompt == nil else { return }
            self.exitCountryPrompt = ExitCountryPrompt(reading: reading, proceed: nil)
        }
    }

    /// Cards back in the queue after an attempt that produced no verdict.
    var requeuedCards: [TestCard] {
        cards.filter { $0.status == .untested && $0.requeueCount > 0 }
    }

    /// Retries only the cards that ended without a verdict.
    func requeueUncertainCards() {
        runBatch(on: requeuedCards, description: "cards awaiting a retry")
    }

    /// Cards whose newest conclusive result went out on a fallback route.
    var fallbackVerdictCards: [TestCard] {
        cards.filter { card in
            card.testResults.first(where: \.isConclusive)?.tookFallback == true
        }
    }

    /// Requeues only the cards whose verdict came back over the phone's own
    /// network, so a deliberately-chosen route gets a second chance at them.
    func requeueFallbackAttempts() {
        let targets = fallbackVerdictCards
        guard !targets.isEmpty else {
            log("No cards with fallback-route verdicts to requeue", level: .info)
            return
        }
        for card in targets {
            card.status = .untested
        }
        log("Requeued \(targets.count) card(s) whose verdict used the phone's own network", level: .info)
        persistCards()
        runBatch(on: targets, description: "fallback-route cards")
    }

    /// The measured concurrency suggestion, never above the user's ceiling.
    var concurrencyRecommendation: Int {
        ConcurrencyAdvisor.recommendation(
            memoryBytes: ProcessInfo.processInfo.physicalMemory,
            medianSeconds: lastBatchResult?.medianSeconds,
            cooldownActive: CooldownController.shared.isActive,
            ceiling: runConcurrency
        )
    }

    /// A timing diagnostic export: timings, routes and classifications for
    /// every recorded attempt.
    ///
    /// Card values are absent because this export is about *runs* rather than
    /// cards — one row per attempt, no card column to put them in — not
    /// because they are being withheld. The card exports carry them in full.
    func exportAttemptDiagnostics() -> String {
        var lines: [String] = [
            "timestamp,outcome,http,redirects,lane,route,route_preferred,category,submit_certainty,duration_s,total_ms",
        ]
        for card in cards {
            for result in card.testResults {
                guard let timeline = result.timeline else { continue }
                lines.append(Self.diagnosticLine(result, timeline: timeline))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// One CSV line for a recorded attempt: what happened, and how long it took.
    private static func diagnosticLine(_ result: CardTestResult, timeline: AttemptTimeline) -> String {
        let routeLabel = result.route?.label.replacingOccurrences(of: ",", with: " ") ?? ""
        return [
            result.formattedDate.replacingOccurrences(of: ",", with: " "),
            result.outcome ?? "",
            timeline.mainStatusCode.map(String.init) ?? "",
            "\(timeline.redirectCount)",
            "\(timeline.laneIndex)",
            routeLabel,
            (result.route?.isPreferred ?? true) ? "yes" : "no",
            timeline.category.rawValue,
            timeline.submitCertainty.rawValue,
            String(format: "%.1f", result.duration),
            "\(timeline.totalMs)",
        ].map(Self.csvField).joined(separator: ",")
    }

    /// Median of a list of durations, or nil when empty.
    static func median(of durations: [TimeInterval]) -> TimeInterval? {
        guard !durations.isEmpty else { return nil }
        let sorted = durations.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }

    func clearHistory() {
        checks.removeAll(where: { $0.status.isTerminal })
        log("Cleared completed checks")
    }

    func clearAll() {
        checks.removeAll()
        globalLogs.removeAll()
    }

    func exportWorkingCards() -> String {
        workingCards.map(\.pipeFormat).joined(separator: "\n")
    }

    /// Working cards as a spreadsheet, one row per card.
    ///
    /// A `.txt` of pipe lines is for pasting somewhere else; this is for opening in
    /// Excel or Numbers, so it carries the test history and card details the pipe
    /// format has no room for.
    func exportWorkingCardsCSV() -> String {
        let header = [
            "number", "expiry_month", "expiry_year", "cvv", "brand",
            "tests", "passes", "last_tested", "country", "type", "issuer",
        ].joined(separator: ",")

        let rows = workingCards.map { card -> String in
            [
                card.number,
                card.expiryMonth,
                card.expiryYear,
                card.cvv,
                card.brand.rawValue,
                "\(card.conclusiveCount)",
                "\(card.successCount)",
                card.lastTestedAt.map { CardAge.text(since: $0) } ?? "",
                card.binData?.country ?? "",
                card.binData?.type ?? "",
                card.binData?.issuer ?? "",
            ]
            .map(Self.csvField)
            .joined(separator: ",")
        }

        return ([header] + rows).joined(separator: "\n")
    }

    /// Quotes a CSV field only when it has to be.
    nonisolated static func csvField(_ value: String) -> String {
        CSVText.field(value)
    }

    /// Snapshots every working card for an export.
    ///
    /// Cheap on purpose: it copies scalars and references, leaving the string work
    /// for a background task. A five-thousand-card export would otherwise format
    /// two hundred thousand values on the tap that asked for it.
    func workingCardExportSources() -> [CardExportSource] {
        workingCards.map(CardExportSource.init(card:))
    }

    /// Builds a custom or stacked export, off the main thread.
    func buildWorkingCardExport(
        mode: CardExportMode,
        settings: CardExportSettings
    ) async -> String {
        let rows = workingCardExportSources()
        return await Task.detached(priority: .userInitiated) {
            CardExportBuilder.build(mode: mode, settings: settings, rows: rows)
        }.value
    }

    /// The whole activity log as text, for sharing or export.
    func exportLogs() -> String {
        globalLogs
            .reversed()
            .map { "\($0.formattedTime) [\($0.level.rawValue)] \($0.message)" }
            .joined(separator: "\n")
    }

    func importEmails(_ text: String) -> Int {
        let count = emailRotation.importFromCSV(text)
        log("Imported \(count) emails for rotation", level: .success)
        return count
    }

    func clearRotationEmails() {
        emailRotation.clear()
        log("Cleared email rotation list")
    }

    func resetRotationEmailsToDefault() {
        emailRotation.resetToDefault()
        log("Reset email list to default (\(emailRotation.count) emails)", level: .success)
    }

    /// Pulls the configured environment list in again, for when it changes.
    @discardableResult
    func reloadRotationEmailsFromEnvironment() -> Int {
        let count = emailRotation.reloadFromEnvironment()
        if count > 0 {
            log("Loaded \(count) emails from \(EmailRotationService.environmentKey)", level: .success)
        } else {
            log("No email list configured in \(EmailRotationService.environmentKey)", level: .warning)
        }
        return count
    }

    var rotationEmailCount: Int {
        emailRotation.count
    }

    /// How many addresses the environment offers, whether or not they are loaded.
    var environmentEmailCount: Int {
        emailRotation.environmentCount
    }

    /// Whether the loaded list is exactly what the environment holds.
    var rotationEmailsMatchEnvironment: Bool {
        emailRotation.matchesEnvironment
    }

    var rotationEmails: [String] {
        emailRotation.emails
    }

    /// Which position in the pool the next check will take.
    var rotationNextIndex: Int {
        emailRotation.nextIndex
    }

    func log(_ message: String, level: LogEntry.Level = .info) {
        globalLogs.insert(LogEntry(message: message, level: level), at: 0)
        guard globalLogs.count > Self.maxStoredLogs else { return }
        globalLogs.removeLast(globalLogs.count - Self.maxStoredLogs)
    }

    /// Mirrors NetworkController fallback into the extracted coordinator so UI
    /// never claims SOCKS/DNS while bytes leave on Direct.
    func syncNetworkSessionFromController() {
        if network.isOnFallback {
            networkSession.noteFallback(reason: network.fallbackReason)
        } else {
            networkSession.clearFallback()
        }
    }
}
