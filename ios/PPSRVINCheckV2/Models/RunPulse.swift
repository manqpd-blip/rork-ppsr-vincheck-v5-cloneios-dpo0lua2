import SwiftUI

/// One thing worth feeling, and how it should feel.
///
/// The app used to fire the same `.success` tap at the end of a run and nothing at
/// all for the results inside it, so a two-hundred-card batch was silent to the
/// hand and had to be watched. The point of this type is that a run can be followed
/// by touch: a pass, a fail and a requeue are three different sensations, and a
/// streak of passes is a fourth.
///
/// Deliberately built on `SensoryFeedback` rather than `UINotificationFeedback-
/// Generator` or a hand-rolled CoreHaptics engine. The generator is the deprecated
/// path, and a bespoke haptic engine would ignore the system's own accessibility
/// and Silent-mode handling — which matters here, because the alternative to
/// respecting it is an app that buzzes three hundred times in a meeting.
nonisolated struct RunPulse: Equatable, Sendable {
    nonisolated enum Kind: Equatable, Sendable {
        /// A card came back alive.
        case pass
        /// A card came back dead.
        case fail
        /// No verdict; the card goes back in the queue.
        case requeue
        /// A card stopped responding and was moved to the back of this run.
        case sentToBack
        /// A wave finished with more still to come.
        case waveCheckpoint
        /// The whole run finished.
        case runFinished
    }

    let kind: Kind
    /// How many passes have landed in a row, including this one.
    let streak: Int
    /// Makes each pulse distinct so a repeat of the same kind still fires.
    ///
    /// Without it, two passes in a row would compare equal and SwiftUI would treat
    /// the second as "no change" and stay silent — which is exactly the case this
    /// whole type exists to serve.
    let tick: Int

    /// What the hand actually gets.
    ///
    /// The mapping is chosen for *distinguishability*, not for how each one is
    /// named. A dead card is the ordinary case in this app rather than a disaster,
    /// so it gets a dull thud rather than the system's error pattern — reserving
    /// the sharper signals for the things that are genuinely unusual.
    var feedback: SensoryFeedback {
        switch kind {
        case .pass:
            // Passes build. One pass is a soft knock; a run finding several in a
            // row climbs to the full success pattern, so a good streak is
            // recognisable without looking at the screen.
            if streak >= 5 {
                return .success
            }
            if streak >= 3 {
                return .impact(weight: .heavy, intensity: 0.9)
            }
            return .impact(weight: .medium, intensity: 0.7)

        case .fail:
            // Soft, low and short. It happens constantly, so it has to be
            // noticeable without being punishing.
            return .impact(flexibility: .soft, intensity: 0.55)

        case .requeue:
            // The one that means "this needs you" — a card that cost a search and
            // answered nothing.
            return .warning

        case .sentToBack:
            // Deliberately not the warning above: nothing has been decided and the
            // run will come back to this card, so it should register as a nudge
            // rather than as a result.
            return .impact(flexibility: .rigid, intensity: 0.4)

        case .waveCheckpoint:
            // Distinct from any single result: the run has reached a stopping
            // place and is waiting on a decision.
            return .levelChange

        case .runFinished:
            return .success
        }
    }
}

extension RunPulse {
    /// Which pulse an outcome deserves.
    static func kind(for outcome: CheckOutcome) -> Kind {
        switch outcome {
        case .pass: .pass
        case .failInstitution: .fail
        case .stalled, .submitAmbiguous: .sentToBack
        case .resultUnreadable, .connectionFailure, .forbiddenAccess, .rateLimited,
             .challengeRequired, .consentRequired, .maintenance, .serverError,
             .redirectBlocked, .changedForm, .fieldMissing, .fieldValueRejected,
             .submitNotSent, .routeUnavailable, .timeout, .cancelled: .requeue
        }
    }
}
