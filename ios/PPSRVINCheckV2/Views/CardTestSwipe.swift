import SwiftUI

/// The "send this card back for testing" swipe, shared by every card list.
///
/// One definition rather than six copies, so the tint, the icon and the word on
/// the button cannot drift apart between lists — and, more importantly, so the
/// label always follows the mode the app is actually in. A swipe that says Test
/// while tokenise mode is on would quietly do the other thing, and the other
/// thing costs money at a different service.
struct CardTestSwipeButton: View {
    let vm: AutomationViewModel

    /// The word on the button while tokenise mode is off.
    var title: String = "Test"

    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(
                swipeTitle,
                systemImage: swipeSymbol
            )
        }
        .tint(ConsoleTheme.process)
    }

    private var swipeTitle: String {
        if vm.tokeniseModeActive { return "Tokenise" }
        if vm.boatFactsModeActive { return "BoatFacts" }
        return title
    }

    private var swipeSymbol: String {
        if vm.tokeniseModeActive { return "creditcard.fill" }
        if vm.boatFactsModeActive { return "sailboat.fill" }
        return "arrow.clockwise"
    }
}

extension View {
    /// Puts the shared test action on this row's leading swipe.
    ///
    /// Leading everywhere, so the gesture means the same thing on every list and
    /// never shares an edge with Delete.
    func cardTestSwipe(
        vm: AutomationViewModel,
        title: String = "Test",
        action: @escaping () -> Void
    ) -> some View {
        swipeActions(edge: .leading, allowsFullSwipe: false) {
            CardTestSwipeButton(vm: vm, title: title, action: action)
        }
    }
}

/// The "Is your VPN on?" warning, attached once at the root.
///
/// A plain alert rather than anything custom: this interrupts work the user has
/// just asked for, so it has to be the thing the system puts in front of
/// everything else, including a sheet that happens to be open.
struct ExitCountryWarning: ViewModifier {
    @Bindable var vm: AutomationViewModel

    func body(content: Content) -> some View {
        content.alert(
            "Use an Australian VPN",
            isPresented: Binding(
                get: { vm.exitCountryPrompt != nil },
                set: { presented in
                    if !presented { vm.exitCountryPrompt = nil }
                }
            ),
            presenting: vm.exitCountryPrompt
        ) { prompt in
            Button("Open Mullvad") {
                NetworkController.shared.openMullvadApp()
            }
            Button("Continue Anyway") { vm.acceptExitCountry(prompt) }
            Button("Check Again") { vm.recheckExitCountry(from: prompt) }
            // Only where there is something to back out of. The warning shown on
            // opening the app interrupted nothing, so a Cancel there would be a
            // second button that does exactly what the first one does.
            if prompt.isHoldingAnAction {
                Button("Cancel", role: .cancel) { vm.dismissExitCountryWarning() }
            }
        } message: { prompt in
            Text(prompt.reading.warningMessage)
        }
    }
}

extension View {
    func exitCountryWarning(vm: AutomationViewModel) -> some View {
        modifier(ExitCountryWarning(vm: vm))
    }
}
