import Foundation

/// One reading of what the response page is doing.
///
/// Deliberately a value with no WebKit in it, so the decision logic below can be
/// exercised without a browser. The engine takes these readings; `StallWatch`
/// decides what they mean.
nonisolated struct PageActivity: Sendable, Hashable {
    /// Where the page currently is.
    let url: String
    /// How much text the page is showing.
    let textLength: Int
    /// A cheap hash of that text, so a rewrite of the same length still counts.
    let textDigest: Int
    /// True while WebKit still has a request in flight.
    let isLoading: Bool
    /// True once wording that settles the check is on the page.
    let statesOutcome: Bool
    /// True when a field-level error is being shown under the form.
    let showsFieldError: Bool

    /// True when the page has said something — a verdict, or a complaint.
    ///
    /// The one condition that must never be answered with another submit: the
    /// page has already responded, so pressing again would spend a second search
    /// to overwrite an answer that is sitting right there.
    var isAnswering: Bool { statesOutcome || showsFieldError }

    /// Whether this reading shows the same page as another, ignoring traffic.
    ///
    /// `isLoading` is deliberately excluded: it is a separate signal with its own
    /// meaning, and folding it in here would make every flicker of network
    /// activity look like the page had changed.
    func showsSamePage(as other: PageActivity) -> Bool {
        url == other.url && textLength == other.textLength && textDigest == other.textDigest
    }
}

/// How patient the app is with a card that has stopped responding.
///
/// Both waits are the user's to set, because the right numbers depend on a
/// connection this app cannot see. The defaults are the ones the feature was
/// designed around.
nonisolated struct StallPolicy: Sendable, Equatable {
    /// Whether a stalled card is rescued at all.
    var isEnabled: Bool
    /// Seconds after the submit before the button is pressed a second time.
    var resubmitAfter: TimeInterval
    /// Further seconds of genuine silence before the card goes to the back.
    var requeueAfter: TimeInterval

    static let `default` = StallPolicy(isEnabled: true, resubmitAfter: 10, requeueAfter: 6)

    /// What Settings offers for the first wait.
    static let resubmitChoices: [TimeInterval] = [6, 8, 10, 12, 15, 20]
    /// What Settings offers for the second.
    static let requeueChoices: [TimeInterval] = [4, 6, 8, 10, 15]

    /// A stored value snapped back into range, for a payload written by hand.
    static func sanitised(resubmitAfter: TimeInterval, requeueAfter: TimeInterval) -> StallPolicy {
        StallPolicy(
            isEnabled: true,
            resubmitAfter: min(max(resubmitAfter, 4), 30),
            requeueAfter: min(max(requeueAfter, 3), 30)
        )
    }
}

/// What one reading means for the check in flight.
nonisolated enum StallVerdict: Equatable, Sendable {
    /// The page changed, or is still talking to the server.
    case moving
    /// The page has stated something. Stop watching and read it.
    case answered
    /// Nothing is happening yet, and it is not time to act.
    case waiting(idle: TimeInterval)
    /// Press the submit once more.
    case pressAgain
    /// Give up on this attempt and send the card to the back of the queue.
    case sendToBack
}

/// Watches a submitted page and says when it has stopped responding.
///
/// At the ten-second mark the button is pressed again, unless the page has
/// actually answered or WebKit still has a request in flight. That second
/// exception is the fix: a request in flight is an answer that may be a second
/// away, and pressing over the top of it abandons a search the user has already
/// paid for and starts another.
///
/// The patience is bounded rather than unlimited, because the original case
/// still has to be caught: a page that keeps rewriting a spinner, or holds a
/// connection open behind a screen that never changes, looks busy forever and
/// used to consume a card's whole budget and then time out. Once the wait has
/// run a further `requeueAfter` with the request still open, the press happens
/// anyway.
///
/// The second stage is stricter, because it costs the user their place in the
/// queue rather than a keystroke: the card is only moved to the back after a
/// further stretch in which the page genuinely does not change *and* WebKit has
/// nothing in flight.
nonisolated struct StallWatch {
    private let policy: StallPolicy
    private let allowsSendToBack: Bool

    private var previous: PageActivity?
    /// When the page was last seen to do anything, in seconds since the submit.
    private var quietSince: TimeInterval = 0
    private(set) var didPressAgain: Bool = false

    /// - Parameters:
    ///   - policy: The user's waits, and whether the rescue is on at all.
    ///   - allowsSendToBack: False for a card that has already been rescued once
    ///     in this run. It still gets its second press; what it does not get is a
    ///     second trip to the back of the queue, which is how a card ends up
    ///     circling a run forever.
    init(policy: StallPolicy, allowsSendToBack: Bool) {
        self.policy = policy
        self.allowsSendToBack = allowsSendToBack
    }

    /// Takes one reading and says what to do about it.
    ///
    /// - Parameter elapsed: Seconds since the submit was clicked.
    mutating func observe(_ activity: PageActivity, at elapsed: TimeInterval) -> StallVerdict {
        // Checked before anything else, and before the policy switch: a page that
        // has answered is never pressed again, whether or not the rescue is on.
        if activity.isAnswering {
            previous = activity
            return .answered
        }

        let changed = previous.map { !$0.showsSamePage(as: activity) } ?? true
        previous = activity
        if changed || activity.isLoading {
            quietSince = elapsed
        }

        guard policy.isEnabled else {
            return changed ? .moving : .waiting(idle: elapsed - quietSince)
        }

        if !didPressAgain {
            guard elapsed >= policy.resubmitAfter else {
                return changed ? .moving : .waiting(idle: elapsed - quietSince)
            }
            // Still mid-request. The answer may be moments away, and pressing
            // over the top of it throws away a search that has been paid for.
            // Bounded, so a connection held open forever is still rescued.
            if activity.isLoading, elapsed < policy.resubmitAfter + policy.requeueAfter {
                return .waiting(idle: elapsed - quietSince)
            }
            didPressAgain = true
            // The clock for the second stage starts here, so the six seconds are
            // six seconds of silence *after* the second press rather than a
            // continuation of the first wait.
            quietSince = elapsed
            return .pressAgain
        }

        let idle = elapsed - quietSince
        if allowsSendToBack, idle >= policy.requeueAfter {
            return .sendToBack
        }
        return changed ? .moving : .waiting(idle: idle)
    }
}
