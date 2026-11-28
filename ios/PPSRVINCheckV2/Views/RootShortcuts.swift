import SwiftUI

/// Hardware-keyboard commands for the whole app.
///
/// Rendered as real buttons rather than registered as key commands by hand,
/// because that is what puts them in the list iPadOS shows when Command is held
/// — a shortcut nobody can discover is not a feature. They are sized to nothing
/// and drawn at almost nothing rather than `.hidden()`, which would take them
/// out of the hierarchy and take the shortcuts with them.
struct RootShortcuts: View {
    let vm: AutomationViewModel
    @Binding var selectedTab: AppTab

    var body: some View {
        ZStack {
            command("Start Run", "r", .command) {
                guard !vm.isRunning else { return }
                vm.testAllUntested()
            }
            command("Stop Run", "r", [.command, .shift]) {
                guard vm.isRunning else { return }
                vm.stopQueue()
            }
            command("Stop Run Now", "r", [.command, .shift, .option]) {
                guard vm.isRunning else { return }
                vm.stopQueueNow()
            }
            command(vm.isPaused ? "Resume Run" : "Pause Run", "p", .command) {
                guard vm.isRunning else { return }
                if vm.isPaused { vm.resumeQueue() } else { vm.pauseQueue() }
            }
            command("Search Cards", "f", .command) {
                selectedTab = .savedCards
            }
            command("Queue", "0", .command) { vm.showQueue = true }
            command("Connection", "k", .command) { vm.showConnectionSheet = true }
            command("One-Tap List", "l", .command) { vm.openOneTapList() }

            command("Dashboard", "1", .command) { selectedTab = .dashboard }
            command("Cards", "2", .command) { selectedTab = .savedCards }
            command("Working", "3", .command) { selectedTab = .workingCards }
            command("Sessions", "4", .command) { selectedTab = .sessions }
            command("Settings", "5", .command) { selectedTab = .settings }
        }
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func command(
        _ title: String,
        _ key: KeyEquivalent,
        _ modifiers: EventModifiers,
        action: @escaping () -> Void
    ) -> some View {
        Button(title, action: action)
            .keyboardShortcut(key, modifiers: modifiers)
            .frame(width: 0, height: 0)
            .opacity(0.0001)
    }
}
