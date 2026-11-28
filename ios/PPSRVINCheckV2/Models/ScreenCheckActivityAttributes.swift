import ActivityKit
import Foundation

/// The Live Activity payload for a one-press screen check.
///
/// Compiled into both the app and the widget extension, so — like
/// `RunActivityAttributes` — it deliberately depends on nothing but Foundation and
/// ActivityKit. Anything app-specific referenced here would fail to build on the
/// extension side.
///
/// This pill is deliberately a separate activity from `RunActivityAttributes`
/// rather than a new phase on it. A screen check is a single card triggered from
/// outside the app while a batch run may already be on screen, and the two must be
/// able to coexist without one overwriting the other's state.
nonisolated struct ScreenCheckActivityAttributes: ActivityAttributes, Sendable {
    /// Where the press came from, fixed for the life of the activity.
    nonisolated enum Trigger: String, Codable, Hashable, Sendable {
        case actionButton
        case sharedScreenshot
        /// No screenshot at all: the next untested card, straight from the queue.
        ///
        /// What the Continue button on a settled pill and the Lock Screen control
        /// both use. Named for what it does rather than where it was pressed, because
        /// two different surfaces reach it and neither is the point — the point is
        /// that there is nothing to read, so the chain starts at the form.
        case nextInQueue

        var label: String {
            switch self {
            case .actionButton: "Screen check"
            case .sharedScreenshot: "Shared screenshot"
            case .nextInQueue: "Next card"
            }
        }

        /// True when this trigger began with a picture of somebody else's page.
        var readsTheScreen: Bool { self != .nextInQueue }
    }

    /// How far the reader had to escalate to find the card.
    ///
    /// Surfaced on the pill because it is the honest explanation for why one press
    /// took longer than another, and because tier three is the only one that leaves
    /// the device — which the user is entitled to see rather than have hidden.
    nonisolated enum ReadTier: Int, Codable, Hashable, Sendable {
        case pending = 0
        /// Apple's on-device structure-aware document reader.
        case document = 1
        /// The on-device language model, for awkward layouts.
        case onDeviceModel = 2
        /// A full vision model over the network, for genuinely hard images.
        case cloudVision = 3

        var label: String {
            switch self {
            case .pending: "Reading"
            case .document: "Read on device"
            case .onDeviceModel: "On-device AI"
            case .cloudVision: "Cloud vision"
            }
        }

        /// True when finding the card required sending the image off the phone.
        var leftTheDevice: Bool { self == .cloudVision }
    }

    /// What the chain is doing right now.
    nonisolated enum Stage: String, Codable, Hashable, Sendable, CaseIterable {
        /// Screenshot received, first-tier reading under way.
        case reading
        /// The fast read did not settle it; a smarter tier is running.
        case escalating
        /// A valid card was found and saved.
        case cardFound
        /// Filling the PPSR form.
        case filling
        /// Submitted, waiting on the verdict.
        case submitting
        /// The card worked.
        case passed
        /// The card was declined, or the run failed for a stated reason.
        case failed
        /// Nothing on the screen read as a card.
        case noCard
        /// A card was read, but only by correcting a digit nothing could confirm.
        ///
        /// Deliberately its own outcome rather than folded into `noCard`. Something
        /// was found and the user is entitled to see what it was; what stopped the
        /// chain is that spending a paid search on a guess is the one failure that
        /// costs money, so it stops here and says so.
        case doubtful
        /// Cancelled from the pill.
        case stopped
        /// Ran out of background time before a verdict arrived.
        case parked

        /// True once nothing further will happen without the user.
        var isSettled: Bool {
            switch self {
            case .passed, .failed, .noCard, .doubtful, .stopped, .parked: true
            case .reading, .escalating, .cardFound, .filling, .submitting: false
            }
        }

        /// True when the outcome is a genuine verdict about the card.
        var isVerdict: Bool { self == .passed || self == .failed }

        /// True when carrying on to the next card makes sense from here.
        ///
        /// A verdict, or a screen that had no card on it — in both cases the chain is
        /// done and the queue is untouched. Not `stopped`, which was a decision to
        /// stop, and not `parked`, which means there is no background time left to
        /// spend on another card.
        var offersContinue: Bool {
            switch self {
            case .passed, .failed, .noCard, .doubtful: true
            case .reading, .escalating, .cardFound, .filling, .submitting, .stopped, .parked: false
            }
        }

        /// One word for this stage, for the tight spaces a headline will not fit.
        ///
        /// Lives on the stage rather than on the state because it depends on nothing
        /// else. It was on the state, which meant anything holding only a stage — the
        /// last-run record, for one — had to invent its own wording and drift.
        var word: String {
            switch self {
            case .reading, .escalating: "Reading"
            case .cardFound: "Found"
            case .filling: "Filling"
            case .submitting: "Sent"
            case .passed: "Passed"
            case .failed: "Failed"
            case .noCard: "No card"
            case .doubtful: "Unsure"
            case .stopped: "Stopped"
            case .parked: "Parked"
            }
        }

        /// Position along the five-step chain, for the progress track.
        ///
        /// Settled-but-not-a-verdict stages report where they actually stopped
        /// rather than jumping to full, so a parked run does not look complete.
        var stepIndex: Int {
            switch self {
            case .reading: 1
            case .escalating: 1
            case .noCard: 1
            case .doubtful: 1
            case .cardFound: 2
            case .filling: 3
            case .submitting: 4
            case .stopped, .parked: 4
            case .passed, .failed: 5
            }
        }

        static let totalSteps = 5
    }

    nonisolated struct ContentState: Codable, Hashable, Sendable {
        var stage: Stage
        var tier: ReadTier
        /// The card, named in full — e.g. `VISA 4242424242424242`.
        ///
        /// This used to be abbreviated to brand and last four on the grounds that
        /// the pill is visible on the Lock Screen. That reasoning has been dropped
        /// at the owner's instruction: nothing in this app hides a card from the
        /// person who put it there. The pill's budget shrinks the type to fit; it
        /// never drops digits.
        var cardLabel: String
        /// The plain-words explanation under the headline.
        var detail: String
        /// When the chain stopped moving; freezes the elapsed timer.
        var settledAt: Date?

        /// Changes whenever the look of the pill changes; never drawn.
        ///
        /// See `RunActivityAttributes.ContentState.revision` — an update carrying
        /// an unchanged state is discarded by ActivityKit, which is why re-sending
        /// the same figures never restyled a pill that was already up.
        var revision: Int?

        /// The whole look this pill is to be drawn in.
        ///
        /// Carried in the payload rather than read from shared storage by the
        /// process that draws — see `NotchLook`. Optional so a pill raised by an
        /// older build still decodes and falls back to shared storage.
        var look: NotchLook?

        /// The look to draw with: the one carried, else whatever shared storage says.
        var resolvedLook: NotchLook { look ?? .stored }

        var progress: Double {
            Double(stage.stepIndex) / Double(Stage.totalSteps)
        }

        /// The main line on the pill.
        var headline: String {
            switch stage {
            case .reading: "Reading the screen"
            case .escalating: "Looking harder"
            case .cardFound: cardLabel.isEmpty ? "Card found" : cardLabel
            case .filling: "Filling the form"
            case .submitting: "Submitting"
            case .passed: "Passed"
            case .failed: "Failed"
            case .noCard: "No card on screen"
            case .doubtful: "Not sure enough to spend"
            case .stopped: "Stopped"
            case .parked: "Still working"
            }
        }

        /// The secondary line: what it means, or what to do about it.
        var subheadline: String {
            if !detail.isEmpty { return detail }
            switch stage {
            case .reading: return "Finding the card details"
            case .escalating: return tier.label
            case .cardFound: return "Starting the report"
            case .filling: return cardLabel
            case .submitting: return "Waiting on the verdict"
            case .passed: return cardLabel
            case .failed: return cardLabel
            case .noCard: return "Nothing here read as a card"
            case .doubtful: return "A digit was corrected and nothing confirmed it"
            case .stopped: return "Cancelled by you"
            case .parked: return "Open the app to finish"
            }
        }

        /// One word, for the tight spaces the headline will not fit.
        var stageWord: String { stage.word }

        // MARK: - Carrying on

        /// True when the pill should offer to run the next untested card.
        ///
        /// Two conditions, and both matter. The chain has to have *finished* — an
        /// offer to start another card while one is in flight would fight the run
        /// already going. And there has to be a next card: a button reading "check
        /// the next one" with an empty queue behind it is a button that lies, so the
        /// count is read out of shared storage at draw time rather than assumed.
        ///
        /// Deliberately not offered after `.stopped` or `.parked`. Stopping is a
        /// decision to stop, and parking means the system took the background time
        /// away — starting another card there would spend a paid search on a run that
        /// is about to be killed.
        var offersContinue: Bool {
            guard stage.offersContinue else { return false }
            guard AppLockState.isUnlocked else { return false }
            return NotchQuickStore.current.hasNextCard
        }
    }

    var trigger: Trigger
    var startedAt: Date
}
