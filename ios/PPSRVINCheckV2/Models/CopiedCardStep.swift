import ActivityKit
import AppIntents
import Foundation
import UIKit

/// Walking the little book of cards from the pill itself.
///
/// The copied-card pill has always been a dead end: it shows the card you copied
/// and nothing else, so moving to the next one meant unlocking the phone, opening
/// the app, finding the list and copying again — with the checkout page you were
/// standing on left behind at every step. This is the walk, done from the pill.
///
/// It reads `NotchCardBook`, the same six cards the four book-reading looks draw,
/// because that is what already exists in shared storage and what the widget
/// process can actually see. Six is not the whole library and is not meant to be:
/// it is the cards worth having in your hand.
nonisolated enum CopiedCardRing {
    /// The clipboard line for one page of the book.
    ///
    /// `TestCard.pipeFormat`'s shape, and deliberately so: `CopiedCardLine.parts`
    /// is what decides whether a copy raises the pill at all, and it is strict.
    /// A line assembled in any other shape here would put a card on the clipboard
    /// and then quietly take the pill down as unrecognised.
    static func line(for note: NotchCardNote) -> String {
        let pieces = note.expiry.split(separator: "/").map(String.init)
        let month = pieces.first ?? ""
        let year = pieces.count > 1 ? pieces[1] : ""
        return "\(note.plainNumber)|\(month)|\(year)|\(note.code)"
    }

    /// Where a number sits in the book, counting from one, and how many there are.
    ///
    /// `nil` when the book has never heard of it — a card pasted in from somewhere
    /// else, or one deleted since the pill went up. The pill draws no position in
    /// that case rather than inventing one.
    static func position(of number: String, in book: [NotchCardNote] = NotchCardBook.current) -> (index: Int, total: Int)? {
        let digits = CardDigits.plain(number)
        guard let index = book.firstIndex(where: { $0.number == digits }) else { return nil }
        return (index + 1, book.count)
    }

    /// The card after this one, wrapping round to the first.
    ///
    /// A ring rather than a list with an end, because the button is pressed with a
    /// thumb while looking at something else: a button that stops working when you
    /// reach the last card is a button that appears to be broken. An unknown number
    /// starts the walk at the top of the book.
    static func next(after number: String, in book: [NotchCardNote] = NotchCardBook.current) -> NotchCardNote? {
        guard !book.isEmpty else { return nil }
        let digits = CardDigits.plain(number)
        guard let index = book.firstIndex(where: { $0.number == digits }) else { return book.first }
        return book[(index + 1) % book.count]
    }
}

// MARK: - Next card

/// Moves the copied-card pill on to the next card in the book.
///
/// A `LiveActivityIntent`, which is what lets a button on the Lock Screen run in
/// the app's process — waking it in the background if it is not there — without
/// bringing the app forward. That is the entire point: the user is on somebody
/// else's payment page and the one thing they must not have to do is leave it.
///
/// It copies as well as redraws. A pill showing a card that is not the one on the
/// clipboard would be worse than no button at all, since the next thing that
/// happens is a paste.
nonisolated struct NextCopiedCardIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Next Card On The Notch"

    static let description = IntentDescription(
        """
        Moves the copied-card pill on to the next saved card and puts it on the \
        clipboard. Does not open the app.
        """,
        categoryName: "Cards",
        searchKeywords: ["next", "card", "copy", "clipboard", "notch", "pill"]
    )

    /// Worth having in a shortcut of one's own, unlike the stop button.
    static let isDiscoverable: Bool = true

    func perform() async throws -> some IntentResult {
        // Silence while the cover screen is up, exactly as every other one-press
        // action is. This puts a full card number on the clipboard.
        guard AppLockState.isUnlocked else { return .result() }

        let current = Activity<CopiedCardActivityAttributes>.activities
            .first?.content.state.number ?? ""

        guard let note = CopiedCardRing.next(after: current) else { return .result() }

        let line = CopiedCardRing.line(for: note)
        UIPasteboard.general.string = line

        // Recorded before the pill goes up, so the clipboard-moved-on check does
        // not immediately decide that this very copy was somebody else's.
        ClipboardWatch.record(UIPasteboard.general.changeCount)
        await CopiedCardActivity.raise(line: line)
        return .result()
    }
}

// MARK: - Retest

/// Sends the card currently on the pill off for a fresh check.
///
/// The same chain the Action Button runs, minus the reading: there is no
/// screenshot to interpret because the card is already known. Verdicts land on the
/// screen-check pill the same way, so a retest looks exactly like a one-press
/// check to the person watching it.
///
/// Compiled into the widget as well, so the button can be drawn there; the call
/// into the coordinator is not, for the same reason `CheckNextCardIntent` guards
/// its own — the automation engine does not exist on the extension side.
nonisolated struct RetestCopiedCardIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Retest The Copied Card"

    static let description = IntentDescription(
        """
        Runs a fresh PPSR check on the card currently showing on the notch and \
        reports the verdict on the Dynamic Island. Does not open the app.
        """,
        categoryName: "Checks",
        searchKeywords: ["retest", "again", "check", "card", "verdict"]
    )

    static let isDiscoverable: Bool = true

    func perform() async throws -> some IntentResult {
        // This one spends real money on a real check, so the cover screen stops it
        // dead rather than merely hiding the result.
        guard AppLockState.isUnlocked else { return .result() }

        let current = Activity<CopiedCardActivityAttributes>.activities
            .first?.content.state.number ?? ""
        guard !current.isEmpty else { return .result() }

        #if !WIDGET_EXTENSION
        await ScreenCheckCoordinator.shared.retest(number: current)
        #endif
        return .result()
    }
}
