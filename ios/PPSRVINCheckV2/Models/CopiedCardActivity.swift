import ActivityKit
import Foundation

/// Splitting a card line into the three parts the copied-card pill draws.
///
/// Deliberately not `CardLineParser`, which lives in the app target and is
/// tolerant of arbitrary clipboard text by design. This one faces exactly one
/// input — a line this app wrote itself, in `TestCard.pipeFormat` — and refuses
/// everything else. That strictness is the feature: it is what decides whether a
/// copy was "a single card" and should raise the pill, or was a bulk export, a
/// log, or a block of notes and should take it down.
///
/// Compiled into the widget extension, so it depends on Foundation alone.
nonisolated enum CopiedCardLine {
    /// The card number lengths this app is willing to treat as a number.
    static let numberLengths: ClosedRange<Int> = 13...19
    static let codeLengths: Set<Int> = [4, 3]

    nonisolated struct Parts: Sendable, Hashable {
        let number: String
        /// Always `MM/YY`.
        let expiry: String
        let code: String
        let brand: String
    }

    /// The three parts of a single card line, or `nil` if this is not one.
    ///
    /// Returns `nil` for anything with a newline in it, which is how a bulk
    /// export is told apart from a single card without the caller having to know
    /// where it came from.
    static func parts(in line: String) -> Parts? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n") else { return nil }

        let tokens = trimmed
            .components(separatedBy: CharacterSet(charactersIn: "|/ \t"))
            .filter { !$0.isEmpty }

        guard tokens.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return nil }
        guard let number = tokens.first, numberLengths.contains(number.count) else { return nil }

        let rest = Array(tokens.dropFirst())
        switch rest.count {
        case 2:
            // number, MMYY, code
            guard rest[0].count == 4 else { return nil }
            return assemble(
                number: number,
                month: String(rest[0].prefix(2)),
                year: String(rest[0].suffix(2)),
                code: rest[1]
            )
        case 3:
            // number, MM, YY, code — the shape `pipeFormat` writes.
            return assemble(number: number, month: rest[0], year: rest[1], code: rest[2])
        default:
            return nil
        }
    }

    private static func assemble(number: String, month: String, year: String, code: String) -> Parts? {
        guard let monthValue = Int(month), (1...12).contains(monthValue) else { return nil }
        guard year.count == 2 || year.count == 4 else { return nil }
        guard codeLengths.contains(code.count) else { return nil }

        return Parts(
            number: number,
            expiry: "\(String(format: "%02d", monthValue))/\(String(year.suffix(2)))",
            code: code,
            brand: NotchBrandMark.word(for: number)
        )
    }
}

/// Remembers what the clipboard looked like when the pill went up.
///
/// In the App Group rather than in memory for two reasons: the app can be killed
/// while the pill is still on the Lock Screen, and the question this answers —
/// "has the user copied something else since?" — has to survive that; and one of
/// the routes that raises the pill runs in the widget extension, a different
/// process entirely, with no access to the app's memory at all.
///
/// It stores a change counter, never clipboard contents.
nonisolated enum ClipboardWatch {
    private static let key = "copied_card_change_count_v1"

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: NotchPreferencesStore.suiteName)
    }

    static func record(_ changeCount: Int) {
        defaults?.set(changeCount, forKey: key)
    }

    static func clear() {
        defaults?.removeObject(forKey: key)
    }

    /// True when the clipboard has changed since the pill was raised.
    ///
    /// An absent record means nothing was raised by us, so nothing has moved on.
    static func hasMovedOn(current: Int) -> Bool {
        guard let recorded = defaults?.object(forKey: key) as? Int else { return false }
        return current != recorded
    }
}

/// Raising and lowering the copied-card pill, from either process.
///
/// Shared rather than living in the app's controller because one of the routes
/// that copies a card — the Action Button, and Siri behind it — runs in the
/// widget extension with the app fully closed. If the raise lived app-side, that
/// route would put a card on the clipboard and show nothing at all, which is the
/// one moment the pill is most useful.
nonisolated enum CopiedCardActivity {
    /// How long a copied card stays on the notch.
    ///
    /// Five minutes: long enough to find the right field on a slow checkout page
    /// and type it, short enough that a phone left on a desk is not still holding
    /// a readable card. Chosen by the user rather than derived from the general
    /// pill-linger setting, which governs how long a *finished result* is worth
    /// looking at — a different question with a different right answer.
    static let lifetime: TimeInterval = 5 * 60

    /// Every gate that has to be open before this pill may appear.
    ///
    /// The lock check is here rather than at the call sites because one of those
    /// call sites is an intent Siri can reach with the app closed and the cover
    /// screen up. A pill is not something that should survive hiding the app.
    static var isAllowed: Bool {
        AppLockState.isUnlocked
            && NotchPreferencesStore.current.copiedCardPillEnabled
            && ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// The state for a freshly copied line, or `nil` if it is not a single card.
    ///
    /// Born with the whole look, so the pill draws right from its first frame
    /// rather than waiting to be restyled. Called from the app, that look is the
    /// user's; called from the widget process by the Action Button route, it is
    /// the best that process can read, and the app corrects it on its next
    /// foreground. The card book rides along only for the looks that read one.
    static func content(for line: String, now: Date = Date()) -> CopiedCardActivityAttributes.ContentState? {
        guard let parts = CopiedCardLine.parts(in: line) else { return nil }
        let look = NotchLook.stored
        return CopiedCardActivityAttributes.ContentState(
            number: CardDigits.masked(parts.number),
            expiry: parts.expiry,
            code: "•••",
            brand: parts.brand,
            copiedAt: now,
            expiresAt: now.addingTimeInterval(lifetime),
            revision: NotchRedraw.token,
            frame: 0,
            look: look,
            book: look.cardFit.readsCardBook ? NotchCardBook.current : nil
        )
    }

    /// Puts a copied card on the notch, replacing whatever was there.
    ///
    /// Updates an existing activity rather than ending and re-requesting: ending
    /// is asynchronous while requesting is immediate, so tearing down first shows
    /// two pills at once for as long as the teardown takes. Copying a second card
    /// should look like the first one changing, not like a stack.
    ///
    /// Returns true when something is now on screen.
    @discardableResult
    static func raise(line: String) async -> Bool {
        guard isAllowed, let state = content(for: line) else {
            await lower()
            return false
        }

        // The stale date is the expiry: past it the system knows not to present
        // this as current, which matters on the one path we cannot control — an
        // app that gets killed before its own timer fires.
        let content = ActivityContent(state: state, staleDate: state.expiresAt)
        var existing = Activity<CopiedCardActivityAttributes>.activities

        // Auto-open is the one effect that cannot be drawn: iOS opens the island by
        // itself for a *new* activity and never for an updated one, so the only way
        // to honour it on a second copy is to end the old pill and ask for a fresh
        // one.
        //
        // That used to show two pills for a moment, because `end` returns before the
        // system has actually let go of the activity — so the fresh request landed
        // while the old one was still on screen. Waited out properly now, by watching
        // for the activity to leave the list rather than sleeping for a guessed
        // interval. The wait is bounded: if the system is slow to release it, one
        // brief overlap is a far better outcome than a copied card with no pill.
        let preferences = NotchPreferencesStore.current
        let opensItself = preferences.cardStyling.applied(to: preferences.cardFit).autoOpen
        if opensItself, !existing.isEmpty {
            await lower()
            await waitForDismissal()
            existing = Activity<CopiedCardActivityAttributes>.activities
        }

        if let adopted = existing.first {
            await adopted.update(content)
            for extra in existing.dropFirst() {
                await extra.end(nil, dismissalPolicy: .immediate)
            }
            return true
        }

        do {
            _ = try Activity.request(
                attributes: CopiedCardActivityAttributes(title: "Copied card"),
                content: content,
                pushType: nil
            )
            return true
        } catch {
            // A refused activity must never interfere with the copy itself. The
            // card is already on the clipboard by the time this runs.
            return false
        }
    }

    /// Moves the moving fits on one frame.
    ///
    /// Only ever called by a foreground app — see `CopiedCardActivityController`
    /// for why the widget cannot drive this itself. The card in the payload is
    /// untouched; the frame number is the only thing that changes, which is what
    /// makes the update cheap enough to send every six-tenths of a second.
    static func advance(to frame: Int) async {
        // Re-stamped on every frame rather than carried across from the last
        // state. A style refresh and a frame tick can interleave — the tick reads
        // the old state, the refresh lands, the tick writes the old look back —
        // and the next tick would then carry the stale look forever. Reading the
        // look afresh each time means one lost race costs at most one frame.
        let look = NotchLook.stored
        let book = look.cardFit.readsCardBook ? NotchCardBook.current : nil
        for activity in Activity<CopiedCardActivityAttributes>.activities {
            var state = activity.content.state
            guard state.expiresAt > Date() else { continue }
            state.frame = frame
            state.look = look
            state.book = book
            await activity.update(ActivityContent(state: state, staleDate: state.expiresAt))
        }
    }

    /// Takes the pill down, wherever it was raised from.
    static func lower() async {
        for activity in Activity<CopiedCardActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// How long to wait for a dismissed pill to actually leave the island.
    ///
    /// Half a second in twentieths. Polling rather than sleeping a fixed interval
    /// because the honest answer is "as long as it takes, up to a point" — on a quiet
    /// device it is gone in a frame or two, and waiting a flat half second for that
    /// case would make copying a card feel sticky for no reason.
    private static let dismissalPollInterval: Duration = .milliseconds(25)
    private static let dismissalAttempts = 20

    /// Waits for the copied-card pill to be genuinely gone, or gives up trying.
    private static func waitForDismissal() async {
        for _ in 0..<dismissalAttempts {
            guard !Activity<CopiedCardActivityAttributes>.activities.isEmpty else { return }
            try? await Task.sleep(for: dismissalPollInterval)
        }
    }

    /// Ends anything that has outlived its five minutes.
    ///
    /// The safety net under the in-app timer. A suspended app's timer does not
    /// fire on time, so every launch and every return to the foreground sweeps
    /// for a pill that should already be gone.
    static func pruneExpired(now: Date = Date()) async {
        for activity in Activity<CopiedCardActivityAttributes>.activities
        where activity.content.state.expiresAt <= now {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
