import ActivityKit
import Foundation

/// The Live Activity payload for the standby one-tap pill.
///
/// A separate activity type from `RunActivityAttributes` on purpose: this one is
/// about the pile of working cards, which outlives any single run, so the two can be
/// raised and lowered independently. Compiled into the widget extension as well, so
/// it depends on nothing but Foundation and ActivityKit.
nonisolated struct StandbyActivityAttributes: ActivityAttributes, Sendable {
    nonisolated struct ContentState: Codable, Hashable, Sendable {
        /// How many cards are currently working.
        var workingCount: Int

        /// The newest working card's line, in full.
        ///
        /// It used to be reduced here, before anything reached ActivityKit, under
        /// a privacy setting that has since been retired — the owner asked for the
        /// card to be readable on every surface, and a pill that hides it is a pill
        /// that fails at its one job. Still routed through the parser, because a
        /// line the app cannot read is a line it should not publish.
        var newestLine: String

        /// The card's brand word.
        ///
        /// Carried alongside the line rather than re-derived in the widget
        /// process, so the drawn pill and the spoken sentence cannot disagree
        /// about which card this is. VoiceOver says both.
        var brand: String?

        /// True while the app is in the foreground and the figures can still move.
        var isLive: Bool

        /// When these figures were last true.
        var updatedAt: Date

        var headline: String {
            workingCount == 1 ? "1 card ready to copy" : "\(workingCount) cards ready to copy"
        }

        /// Honest about the difference between a live count and a parked one.
        ///
        /// iOS cannot let a suspended app update its own activity, so once the app is
        /// closed this figure is the last one known rather than a running total.
        var subheadline: String {
            isLive ? "Tap to open the one tap list" : "Last seen when you left the app"
        }

        var hasLine: Bool { !newestLine.isEmpty }

        /// Changes whenever the look of the pill changes; never drawn.
        ///
        /// See `RunActivityAttributes.ContentState.revision`.
        var revision: Int?

        /// The whole look this pill is to be drawn in.
        ///
        /// Carried in the payload rather than read from shared storage by the
        /// process that draws — see `NotchLook`. Optional so a pill raised by an
        /// older build still decodes and falls back to shared storage.
        var look: NotchLook?

        /// The look to draw with: the one carried, else whatever shared storage says.
        var resolvedLook: NotchLook { look ?? .stored }
    }

    /// Fixed for the life of the activity.
    var title: String
}
