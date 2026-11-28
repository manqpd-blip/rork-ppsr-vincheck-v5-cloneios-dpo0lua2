import ActivityKit
import Foundation

/// Hands the current look to every pill this app has on screen.
///
/// Every pill carries its whole look inside its content state — see `NotchLook`
/// — so restyling one is a matter of sending it a new state with the new look in
/// it. That is also what makes the update land: ActivityKit compares the incoming
/// content state with the one it holds and does nothing when they are equal, and
/// a look that has genuinely changed is genuinely different. `NotchRedraw` is
/// bumped as well, so the same look sent twice — "send it again, please" from the
/// Pill Health screen — is still acted on rather than discarded.
///
/// Not a single reported figure changes. The token is never drawn.
@MainActor
enum NotchStyleRefresh {
    /// When the look was last pushed to the pills, for the Pill Health screen.
    private(set) static var lastPushedAt: Date?

    /// Sends `look` to every pill currently up.
    ///
    /// Defaults to the look in shared storage, which in this process is the one
    /// the user chose — the view model writes its mirror there before calling this.
    static func apply(look: NotchLook = .stored) {
        let token = NotchRedraw.bump()
        // The book is read here, in the process that can, and sent with the pill
        // that needs it. Only the four looks that draw more than one card get one.
        let book = look.cardFit.readsCardBook ? NotchCardBook.current : nil
        lastPushedAt = Date()

        Task {
            for activity in Activity<RunActivityAttributes>.activities {
                var state = activity.content.state
                state.revision = token
                state.look = look
                // The stale date is carried across rather than cleared: a running
                // pill has one for a reason, and dropping it here would stop the
                // system crossing out figures that stopped being true.
                await activity.update(
                    ActivityContent(state: state, staleDate: activity.content.staleDate)
                )
            }

            for activity in Activity<ScreenCheckActivityAttributes>.activities {
                var state = activity.content.state
                state.revision = token
                state.look = look
                await activity.update(
                    ActivityContent(state: state, staleDate: activity.content.staleDate)
                )
            }

            for activity in Activity<StandbyActivityAttributes>.activities {
                var state = activity.content.state
                state.revision = token
                state.look = look
                // Genuinely new: these figures were confirmed true just now.
                state.updatedAt = Date()
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }

            // The pill most likely to *be* up when someone is trying styles: it is
            // raised by copying a card, it stays for five minutes, and the card
            // looks are the reason people open the picker at all.
            //
            // Its stale date is carried across rather than cleared: it marks the
            // moment the card stops being on the clipboard, and inventing a new one
            // here would tell the system the card lives longer than it does.
            for activity in Activity<CopiedCardActivityAttributes>.activities {
                var state = activity.content.state
                state.revision = token
                state.look = look
                state.book = book
                await activity.update(
                    ActivityContent(state: state, staleDate: activity.content.staleDate)
                )
            }
        }
    }

    /// Corrects any pill that is not carrying the current look.
    ///
    /// Called on every return to the foreground. A pill raised while the app was
    /// closed — by the Action Button, a Control Centre control, Siri — was given the
    /// best look that process could read, which may have been the defaults; and a
    /// pill from an older build carries no look at all. Neither is disturbed if it
    /// already matches, so an ordinary foreground costs nothing.
    static func reconcile() {
        let look = NotchLook.stored
        guard hasPillOutOfStep(with: look) else { return }
        apply(look: look)
    }

    /// True when any pill on screen would draw differently from `look`.
    static func hasPillOutOfStep(with look: NotchLook) -> Bool {
        Activity<RunActivityAttributes>.activities.contains { $0.content.state.look != look }
            || Activity<ScreenCheckActivityAttributes>.activities.contains { $0.content.state.look != look }
            || Activity<StandbyActivityAttributes>.activities.contains { $0.content.state.look != look }
            || Activity<CopiedCardActivityAttributes>.activities.contains { $0.content.state.look != look }
    }
}
