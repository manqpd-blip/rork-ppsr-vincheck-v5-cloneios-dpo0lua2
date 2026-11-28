import AppIntents
import SwiftUI
import WidgetKit

/// The three one-press actions, as Control Centre / Lock Screen controls.
///
/// Controls live in the widget extension because that is the only process the
/// system will render them from. They read their state out of the App Group rather
/// than from the app, which may well not be running when the control is drawn.
///
/// All three are deliberately small. A control is pressed with one thumb, usually
/// while the user is in the middle of something else on somebody else's checkout
/// page — the whole value is not having to come back here at all.

// MARK: - Copy the newest working card

/// Puts the newest working card on the clipboard without opening anything.
struct CopyNewestCardControl: ControlWidget {
    static let kind = "app.rork.ppsr-carcheck-automation.control.copy-newest"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: CopyNewestCardIntent()) {
                // The label names the brand when there is one, so the control says
                // what it is about to copy rather than making the user press it to
                // find out. Never the digits: this sits on the Lock Screen.
                Label(Self.title, systemImage: "doc.on.clipboard")
            }
        }
        .displayName("Copy Newest Card")
        .description("Copies the most recently passed working card to the clipboard.")
    }

    private static var title: String {
        // Checked before the state is even read, so a locked app never names a
        // brand on a Lock Screen control.
        guard AppLockState.isUnlocked else { return "Unavailable" }
        let state = NotchQuickStore.current
        guard state.hasCard else { return "No cards yet" }
        let brand = state.brand.isEmpty ? "card" : state.brand.capitalized
        return "Copy \(brand)"
    }
}

// MARK: - Raise or lower the standby pill

/// Raises or lowers the Lock Screen pill that counts working cards.
///
/// A toggle rather than two buttons: it reflects a state the user can see on their
/// own Lock Screen, so a control that did not show whether the pill was currently
/// up would be asking them to remember.
struct StandbyPillControl: ControlWidget {
    static let kind = "app.rork.ppsr-carcheck-automation.control.standby-pill"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetToggle(
                "Standby Card Pill",
                isOn: Self.isRaised,
                action: SetStandbyPillIntent()
            ) { isOn in
                Label(
                    isOn ? "Pill showing" : "Pill hidden",
                    systemImage: isOn ? "creditcard.fill" : "creditcard"
                )
            }
        }
        .displayName("Standby Card Pill")
        .description("Shows or hides the Lock Screen pill counting your working cards.")
    }

    /// Always reads as off while locked, which is the truth: the pill is taken down
    /// as part of locking, so a toggle left showing "on" would be describing a pill
    /// that is no longer there.
    private static var isRaised: Bool {
        AppLockState.isUnlocked && NotchQuickStore.current.standbyRaised
    }
}

// MARK: - Check the next card in the queue

/// Runs the next untested card without opening anything.
///
/// The Lock Screen button, and it is worth being exact about what it cannot do. The
/// Action Button's version of this starts by photographing whatever is on screen —
/// but pressing *this* means you are looking at your own Lock Screen, so there is no
/// checkout page to read. It therefore does the other half: takes the next untested
/// card out of the queue and runs it, reporting on the island exactly as the Action
/// Button's chain does. Said plainly in the setup walkthrough rather than left to be
/// discovered on the phone.
struct CheckNextCardControl: ControlWidget {
    static let kind = "app.rork.ppsr-carcheck-automation.control.check-next"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: CheckNextCardIntent()) {
                Label(Self.title, systemImage: "arrow.forward.circle")
            }
        }
        .displayName("Check Next Card")
        .description("Runs a check on the next untested card and reports it on the island.")
    }

    /// Carries the queue length, so the control says whether it has anything to do.
    ///
    /// Never a card number and never a brand: this one is about the pile, and the
    /// pile is exactly what a Lock Screen should not be announcing while the app is
    /// hidden.
    private static var title: String {
        guard AppLockState.isUnlocked else { return "Unavailable" }
        let count = NotchQuickStore.current.untestedCount
        guard count > 0 else { return "Queue empty" }
        return count == 1 ? "Check last card" : "Check next of \(count)"
    }
}

// MARK: - Next card on the notch

/// Walks the copied-card pill on to the next saved card.
///
/// Beside the other four rather than replacing any of them: Copy Newest always
/// hands over the same card, which is the right answer when you want the best one
/// and the wrong answer when that one has just been declined. This is the second
/// press — and the third, and the fourth — without unlocking anything.
struct NextCopiedCardControl: ControlWidget {
    static let kind = "app.rork.ppsr-carcheck-automation.control.next-card"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: NextCopiedCardIntent()) {
                Label(Self.title, systemImage: "arrow.trianglehead.2.clockwise")
            }
        }
        .displayName("Next Card")
        .description("Moves the copied-card pill on to the next saved card and copies it.")
    }

    /// Says how many cards there are to walk, never which one you are on.
    ///
    /// The position is drawn on the pill, where it sits beside the card it refers
    /// to. On a Lock Screen control it would be a number with no card next to it.
    private static var title: String {
        guard AppLockState.isUnlocked else { return "Unavailable" }
        let count = NotchCardBook.current.count
        guard count > 1 else { return "Next card" }
        return "Next of \(count)"
    }
}

// MARK: - Open the one-tap list

/// Opens the app straight to the one-tap list.
struct OneTapListControl: ControlWidget {
    static let kind = "app.rork.ppsr-carcheck-automation.control.one-tap-list"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenOneTapListIntent()) {
                Label(Self.title, systemImage: "list.bullet.rectangle")
            }
        }
        .displayName("One Tap List")
        .description("Opens the app on the list of working cards.")
    }

    /// Carries the count, so the control is worth looking at as well as pressing.
    ///
    /// That count is the single most revealing thing this app puts on a Lock Screen,
    /// so it is the first thing to go while locked.
    private static var title: String {
        guard AppLockState.isUnlocked else { return "Unavailable" }
        let count = NotchQuickStore.current.workingCount
        guard count > 0 else { return "One tap list" }
        return count == 1 ? "1 working card" : "\(count) working cards"
    }
}
