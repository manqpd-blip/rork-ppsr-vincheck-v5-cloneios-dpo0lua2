import ActivityKit
import Foundation

/// The Live Activity payload for a batch run.
///
/// Compiled into both the app and the widget extension, so it deliberately depends
/// on nothing but Foundation and ActivityKit. Anything app-specific referenced here
/// would fail to build on the extension side.
nonisolated struct RunActivityAttributes: ActivityAttributes, Sendable {
    /// What stage the run is at, which decides the wording the pill uses.
    nonisolated enum Phase: String, Codable, Hashable, Sendable, CaseIterable {
        /// Actively working through the queue with the app open.
        case running
        /// Held by the user with the app still open.
        case paused
        /// Stop requested; checks already paid for are being allowed to land.
        case stopping
        /// The app left the foreground and the queue wound down.
        case wounddown
        /// The run reached its end while the app was open.
        case finished
    }

    nonisolated struct ContentState: Codable, Hashable, Sendable {
        var completed: Int
        var total: Int
        var passed: Int
        var dead: Int
        var requeued: Int
        var phase: Phase
        /// When the counts stopped moving, set only once wound down or finished.
        ///
        /// The elapsed timer reads live from `startedAt` while running; freezing it
        /// needs an explicit end point, because a Live Activity cannot be updated
        /// once the app is suspended.
        var settledAt: Date?

        /// Changes whenever the look of the pill changes; never drawn.
        ///
        /// ActivityKit compares the incoming content state with the one it already
        /// holds and does nothing when they are equal. The style refresh re-sent
        /// exactly the same figures, so the system had every reason to discard it
        /// and a pill already on the Lock Screen kept its old style — for a
        /// finished run, permanently. Carrying `NotchRedraw.token` makes the update
        /// genuinely different, which is the only thing the system acts on.
        ///
        /// Optional so a state encoded by an older build still decodes.
        var revision: Int?

        /// One line about something the run just did to a single card.
        ///
        /// Exists for the stuck-card rescue: a run that silently pauses for sixteen
        /// seconds on one card looks broken, so the pill says what is happening
        /// instead of leaving the counts standing still with no explanation. Cleared
        /// on the next ordinary update, so it never outlives the moment it describes.
        ///
        /// Defaulted explicitly so the four ordinary construction sites do not have
        /// to mention it at all.
        var note: String? = nil

        /// The whole look this pill is to be drawn in.
        ///
        /// Carried in the payload rather than read from shared storage by the
        /// process that draws — see `NotchLook`. Optional so a pill raised by an
        /// older build still decodes and falls back to shared storage.
        var look: NotchLook? = nil

        /// The look to draw with: the one carried, else whatever shared storage says.
        var resolvedLook: NotchLook { look ?? .stored }

        var progress: Double {
            guard total > 0 else { return 0 }
            return min(1, Double(completed) / Double(total))
        }

        /// Short status line, honest about the difference between paused and done.
        var headline: String {
            switch phase {
            case .running:
                // Clamped so the moment between the last result landing and the run
                // ending does not read "checking 101 of 100".
                return "Checking \(min(completed + 1, total)) of \(total)"
            case .paused, .wounddown:
                return "Paused at \(completed) of \(total)"
            case .stopping:
                return "Stopping at \(completed) of \(total)"
            case .finished:
                return stoppedShort ? "Stopped at \(completed) of \(total)" : "Finished \(total) cards"
            }
        }

        /// Secondary line: what the user can do about the state above.
        ///
        /// A hand-paused run and a wound-down one read the same on the first line
        /// because both are genuinely stopped; they differ here, because only one of
        /// them is waiting on the user coming back to the app.
        var subheadline: String {
            // A note wins the line while it lasts. Folded in here rather than added
            // as a second property so all three pill styles and the spoken
            // description pick it up without any of them having to know it exists —
            // and so a rescue can never be shown by one style and swallowed by
            // another.
            if let note, !note.isEmpty { return note }
            switch phase {
            case .running: return "\(remaining) to go"
            case .paused: return "Resume in the app"
            case .stopping: return "Finishing paid checks"
            case .wounddown: return "Tap to resume"
            case .finished: return "\(passed) passed"
            }
        }

        var remaining: Int { max(0, total - completed) }

        var stoppedShort: Bool { completed < total }

        /// True while the counts are standing still but the run is not over.
        ///
        /// Both held states are drawn the same way, so the pill's views ask this
        /// rather than testing for one phase and quietly mis-drawing the other.
        var isHeld: Bool { phase == .paused || phase == .wounddown }
    }

    /// Fixed for the life of the activity.
    var runLabel: String
    var startedAt: Date
}
