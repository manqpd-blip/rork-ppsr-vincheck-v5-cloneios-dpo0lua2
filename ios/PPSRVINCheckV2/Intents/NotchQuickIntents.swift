import ActivityKit
import AppIntents
import Foundation
import UIKit

/// The small slice of app state the one-press actions need.
///
/// Written by the app whenever the cards change, read by the Action Button, the
/// Control Centre controls and Siri. It exists because those actions can run with
/// the app closed, in a different process, where none of the app's own storage is
/// reachable — only the App Group is.
///
/// Deliberately tiny. It holds what a one-press action needs to answer instantly
/// and nothing else; it is not a second copy of the card store.
nonisolated struct NotchQuickState: Codable, Hashable, Sendable {
    /// The newest working card's line, as the export writes it.
    ///
    /// The value a copy action puts on the clipboard. It never goes on screen from
    /// here — the pill draws `visibleLine` instead.
    var newestLine: String
    /// The same line as the pill draws it. Identical to `newestLine` now that
    /// nothing in the app hides a card; kept separate because it is the *display*
    /// value, and a line the parser cannot read is dropped from it rather than
    /// published half-formed.
    var visibleLine: String
    /// The brand word, carried alongside the line so the pill can name the card
    /// without re-deriving it in another process.
    var brand: String
    /// How many cards are currently working.
    var workingCount: Int
    /// Whether the user has the standby pill raised.
    var standbyRaised: Bool
    /// How many cards have never been tried.
    ///
    /// What the Continue button on the result pill and the Lock Screen control both
    /// need before they offer anything: a button saying "check the next card" with
    /// no next card behind it is a button that lies. Decoded with a default so a
    /// state written by an older build reads as "none" rather than failing outright.
    var untestedCount: Int

    static let empty = NotchQuickState(
        newestLine: "",
        visibleLine: "",
        brand: "",
        workingCount: 0,
        standbyRaised: false,
        untestedCount: 0
    )

    var hasCard: Bool { !newestLine.isEmpty }

    /// True when there is something left to run without the user choosing a card.
    var hasNextCard: Bool { untestedCount > 0 }

    // MARK: - Tolerant coding

    private enum CodingKeys: String, CodingKey {
        case newestLine, visibleLine, brand, workingCount, standbyRaised, untestedCount
    }

    init(
        newestLine: String,
        visibleLine: String,
        brand: String,
        workingCount: Int,
        standbyRaised: Bool,
        untestedCount: Int
    ) {
        self.newestLine = newestLine
        self.visibleLine = visibleLine
        self.brand = brand
        self.workingCount = workingCount
        self.standbyRaised = standbyRaised
        self.untestedCount = untestedCount
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        newestLine = try container.decodeIfPresent(String.self, forKey: .newestLine) ?? ""
        visibleLine = try container.decodeIfPresent(String.self, forKey: .visibleLine) ?? ""
        brand = try container.decodeIfPresent(String.self, forKey: .brand) ?? ""
        workingCount = try container.decodeIfPresent(Int.self, forKey: .workingCount) ?? 0
        standbyRaised = try container.decodeIfPresent(Bool.self, forKey: .standbyRaised) ?? false
        untestedCount = try container.decodeIfPresent(Int.self, forKey: .untestedCount) ?? 0
    }
}

nonisolated enum NotchQuickStore {
    private static let key = "notch_quick_state_v1"

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: NotchPreferencesStore.suiteName)
    }

    static var current: NotchQuickState {
        guard let data = defaults?.data(forKey: key),
              let decoded = try? JSONDecoder().decode(NotchQuickState.self, from: data) else {
            return .empty
        }
        return decoded
    }

    static func set(_ state: NotchQuickState) {
        do {
            let data = try JSONEncoder().encode(state)
            defaults?.set(data, forKey: key)
        } catch {
            AppLog.failure(AppLog.persistence, "NotchQuickStore.encode failed", error: error)
        }
    }

    /// Drops card lines from App Group storage (called on lock).
    static func clearCardLines() {
        var state = current
        state.newestLine = ""
        state.visibleLine = ""
        state.brand = ""
        set(state)
    }

    /// Records whether the pill is up without disturbing the card figures.
    static func setStandbyRaised(_ isRaised: Bool) {
        var state = current
        guard state.standbyRaised != isRaised else { return }
        state.standbyRaised = isRaised
        set(state)
    }
}

/// Where the app should go when a one-press action opens it.
///
/// A control cannot carry a URL the way a Live Activity's `widgetURL` can, so the
/// destination is left here and picked up the next time the app becomes active.
nonisolated enum NotchPendingDestination {
    private static let key = "notch_pending_destination_v1"

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: NotchPreferencesStore.suiteName)
    }

    static func request(_ name: String) {
        defaults?.set(name, forKey: key)
    }

    /// Reads and clears in one go, so a destination is never opened twice.
    static func take() -> String? {
        guard let value = defaults?.string(forKey: key) else { return nil }
        defaults?.removeObject(forKey: key)
        return value
    }

    static let oneTapList = "oneTapList"
}

// MARK: - Copy the newest working card

/// Puts the newest working card on the clipboard without opening anything.
///
/// The single most repeated action in this app, reduced to one press. It runs in
/// the background and deliberately does not open the app: the user is on somebody
/// else's payment page, and taking them out of it is the whole problem.
/// Declared as a Live Activity starter as well as an ordinary intent.
///
/// This is the approval the plan calls out. The Action Button and Siri can reach
/// this with the app fully closed, and the system refuses to let a closed app
/// raise a Live Activity unless the action that did it is declared as one that
/// may. Without the conformance this route would put the card on the clipboard
/// and silently show nothing at all — which is the single moment the pill is most
/// useful, because the user is standing at a checkout with the app shut.
nonisolated struct CopyNewestCardIntent: AppIntent, LiveActivityStartingIntent {
    static let title: LocalizedStringResource = "Copy Newest Working Card"

    static let description = IntentDescription(
        """
        Copies the most recently passed working card to the clipboard, ready to \
        paste. Does not open the app.
        """,
        categoryName: "Cards",
        searchKeywords: ["copy", "card", "clipboard", "paste", "working"]
    )

    static let openAppWhenRun: Bool = false

    /// True so the value is on the clipboard the instant the press is released.
    static let isDiscoverable: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        // Siri and Spotlight can reach this with the app closed, so the check has to
        // happen here rather than anywhere in the UI. The same wording as the empty
        // case on purpose: a distinct "the app is locked" reply would confirm there
        // is something to unlock.
        guard AppLockState.isUnlocked else {
            return .result(dialog: "No working cards to copy yet.")
        }

        let state = NotchQuickStore.current
        guard state.hasCard else {
            return .result(dialog: "No working cards to copy yet.")
        }

        UIPasteboard.general.string = state.newestLine

        // Raised here rather than through the app's controller, which does not
        // exist in this process. `newestLine` is cleared on lock; while unlocked it is
        // just put on the clipboard — so the pill shows exactly what was copied.
        ClipboardWatch.record(UIPasteboard.general.changeCount)
        await CopiedCardActivity.raise(line: state.newestLine)

        // The spoken and shown confirmation never contains the digits: this can be
        // read aloud by Siri in a room full of people.
        let brand = state.brand.isEmpty ? "card" : state.brand.capitalized
        return .result(dialog: "Copied the newest \(brand).")
    }
}

// MARK: - Raise or lower the standby pill

/// Raises or lowers the standby one-tap pill.
///
/// Talks to ActivityKit directly rather than through the app's own controller,
/// because this type is compiled into the widget extension as well and nothing
/// app-side exists there. The activity payload is shared, so both sides raise the
/// same pill; the app adopts whatever it finds on its next launch rather than
/// requesting a second one.
/// Main-actor isolated rather than `nonisolated`, unlike the two intents either
/// side of it: this one carries an `@Parameter`, and a mutable stored property
/// cannot be nonisolated. It touches ActivityKit anyway, so the main actor is
/// where it belongs.
struct SetStandbyPillIntent: SetValueIntent, LiveActivityStartingIntent {
    static let title: LocalizedStringResource = "Standby Card Pill"

    static let description = IntentDescription(
        """
        Raises or lowers the Lock Screen pill that shows how many working cards are \
        ready to copy.
        """,
        categoryName: "Cards",
        searchKeywords: ["pill", "lock screen", "standby", "live activity"]
    )

    @Parameter(title: "Raised")
    var value: Bool

    init() {}

    init(value: Bool) {
        self.value = value
    }

    func perform() async throws -> some IntentResult {
        if value {
            try await raise()
        } else {
            await lower()
        }
        return .result()
    }

    private func raise() async throws {
        let quick = NotchQuickStore.current
        let preferences = NotchPreferencesStore.current

        // Refused rather than half-done: a pill the system will not show must not
        // leave the control switched on.
        guard AppLockState.isUnlocked,
              preferences.standbyPillEnabled,
              ActivityAuthorizationInfo().areActivitiesEnabled,
              quick.workingCount > 0 else {
            NotchQuickStore.setStandbyRaised(false)
            return
        }

        let content = StandbyActivityAttributes.ContentState(
            workingCount: quick.workingCount,
            newestLine: preferences.showsNewestLine ? quick.visibleLine : "",
            brand: quick.brand.isEmpty ? nil : quick.brand,
            // Honest: nothing is watching the cards while the app is closed.
            isLive: false,
            updatedAt: Date(),
            revision: NotchRedraw.token,
            // The best look this process can read. It may run in the widget
            // extension with the app closed, where shared storage can come back
            // as defaults; the app re-sends the true look on its next foreground.
            look: .stored
        )

        // Adopt an existing pill rather than stacking a second one on top.
        if let existing = Activity<StandbyActivityAttributes>.activities.first {
            await existing.update(ActivityContent(state: content, staleDate: nil))
        } else {
            _ = try Activity.request(
                attributes: StandbyActivityAttributes(title: "Working cards"),
                content: ActivityContent(state: content, staleDate: nil),
                pushType: nil
            )
        }
        NotchQuickStore.setStandbyRaised(true)
    }

    private func lower() async {
        for activity in Activity<StandbyActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        NotchQuickStore.setStandbyRaised(false)
    }
}

// MARK: - Open the one-tap list

/// Opens the app straight to the one-tap list.
///
/// The one action here that genuinely has to open the app, because a list you copy
/// individual lines from is a screen, not a background task. Said plainly on the
/// setup screen rather than dressed up as a background action.
nonisolated struct OpenOneTapListIntent: AppIntent {
    static let title: LocalizedStringResource = "Open One Tap List"

    static let description = IntentDescription(
        "Opens the app on the one-tap list of working cards.",
        categoryName: "Cards",
        searchKeywords: ["one tap", "list", "working", "cards", "open"]
    )

    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        // Opening the app while locked lands on the cover screen, which is correct.
        // What must not happen is the destination sitting in storage and firing the
        // next time the app is genuinely unlocked, opening a list nobody asked for.
        guard AppLockState.isUnlocked else { return .result() }
        NotchPendingDestination.request(NotchPendingDestination.oneTapList)
        return .result()
    }
}
