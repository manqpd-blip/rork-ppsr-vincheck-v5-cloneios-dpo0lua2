import AppIntents

/// The three one-press actions, offered to Siri and Spotlight with no setup.
///
/// An `AppShortcutsProvider` is what makes an intent reachable by voice and by
/// search without the user first building anything in Shortcuts. Without it these
/// three would exist only as parts a user could assemble themselves, which in
/// practice means nobody ever finds them.
///
/// Every phrase has to contain `\(.applicationName)` — the system requires it, and
/// it is also what stops "copy the newest card" from colliding with every other app
/// that has an opinion about copying.
struct NotchAppShortcuts: AppShortcutsProvider {
    /// Shown behind the tiles in the Shortcuts app.
    static let shortcutTileColor: ShortcutTileColor = .navy

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CopyNewestCardIntent(),
            phrases: [
                "Copy my newest card in \(.applicationName)",
                "Copy the latest working card from \(.applicationName)",
                "\(.applicationName) copy newest card"
            ],
            shortTitle: "Copy Newest Card",
            systemImageName: "doc.on.clipboard"
        )

        AppShortcut(
            intent: OpenOneTapListIntent(),
            phrases: [
                "Open my one tap list in \(.applicationName)",
                "Show working cards in \(.applicationName)",
                "\(.applicationName) one tap list"
            ],
            shortTitle: "One Tap List",
            systemImageName: "list.bullet.rectangle"
        )
    }
}
