import ActivityKit
import Foundation
import UIKit
import WidgetKit

/// Puts the app's other surfaces to sleep while the cover screen is up.
///
/// The cover screen only guards the app's own window. This app also speaks through
/// a home screen widget, three Control Centre controls, Siri phrases and up to
/// three kinds of Lock Screen pill — every one of which draws from shared storage
/// in a separate process and keeps working perfectly well with the app closed.
/// Without this, locking the front door would leave the working card count on
/// display to anyone who so much as woke the phone.
enum AppLockService {
    /// Takes down everything currently on show and tells the widget to redraw.
    ///
    /// Called when the user re-locks, and again on every launch that lands on the
    /// cover screen — the second one matters because a pill can outlive the app
    /// that raised it, so a crash or a force quit mid-run could otherwise leave one
    /// sitting there after a lock.
    static func silenceEverySurface() async {
        await endAll(StandbyActivityAttributes.self)
        await endAll(RunActivityAttributes.self)
        await endAll(ScreenCheckActivityAttributes.self)
        // The most important of the four to take down, because it is the only pill
        // that carries a readable card. Locking the app has to remove it even
        // though its own five-minute timer has not run out.
        await endAll(CopiedCardActivityAttributes.self)
        ClipboardWatch.clear()

        // The four card-book looks read whole cards — names, banks, billing
        // addresses — out of shared storage so a pill can fill itself in with the
        // app closed. That is exactly the thing a cover screen exists to take away,
        // so locking empties the book rather than leaving six cards sitting in a
        // store the widget process can still read.
        //
        // `AutomationViewModel.publishCardBook()` checks the lock before it writes,
        // so a check settling in the background cannot fill this back in behind the
        // cover screen. Both halves are needed: this one for what is already there,
        // that one for what would otherwise arrive next.
        NotchCardBook.clear()
        // Card lines in App Group are as sensitive as the book — wipe them with
        // the cover so Control Centre / widgets cannot paste CHD while locked.
        NotchQuickStore.clearCardLines()
        // Screen-check last-run stores a full brand+PAN label in the App Group.
        ScreenCheckLastRunStore.clear()
        // Shared import files are plaintext card lists in the App Group — wipe
        // them with the cover the same way card-book lines are wiped. Count is
        // remembered so unlock can say so instead of vanishing them silently.
        SharedImportInbox.clearAllForLock()
        // Drop anything sitting on the system pasteboard while the cover is up.
        UIPasteboard.general.string = nil

        // The controls read this to decide whether to offer anything, and the
        // toggle would otherwise stay switched on with no pill behind it.
        NotchQuickStore.setStandbyRaised(false)

        // A one-press action fired just before locking would otherwise be waiting
        // in storage and fire on the next unlock, opening a screen nobody asked for.
        _ = NotchPendingDestination.take()

        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Brings the widget and controls back in step after unlocking.
    ///
    /// Only a redraw: the figures themselves were never removed, so they reappear
    /// as they were rather than having to be rebuilt.
    static func restoreEverySurface() {
        WidgetCenter.shared.reloadAllTimelines()
    }

    private static func endAll<T: ActivityAttributes>(_ type: T.Type) async {
        for activity in Activity<T>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
