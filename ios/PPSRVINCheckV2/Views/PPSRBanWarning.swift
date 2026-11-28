import SwiftUI

/// The once-per-batch ask when starting a PPSR or BoatFacts run over cards
/// whose BINs are marked not compatible with that register.
struct PPSRBanWarning: ViewModifier {
    @Bindable var vm: AutomationViewModel

    func body(content: Content) -> some View {
        content.alert(
            "\(vm.ppsrBanPrompt?.target.displayName ?? "Register") BIN Incompatibility",
            isPresented: Binding(
                get: { vm.ppsrBanPrompt != nil },
                set: { presented in
                    if !presented { vm.ppsrBanPrompt = nil }
                }
            ),
            presenting: vm.ppsrBanPrompt
        ) { prompt in
            if !prompt.compatibleCards.isEmpty {
                Button("Skip Incompatible (\(prompt.compatibleCards.count) left)") {
                    vm.skipIncompatibleInBanPrompt(prompt)
                }
            }
            Button("Include in \(prompt.target.displayName)") {
                vm.acceptPPSRBanPrompt(prompt)
            }
            Button("Cancel", role: .cancel) {
                vm.dismissPPSRBanPrompt()
            }
        } message: { prompt in
            Text(
                "\(prompt.matchingCards.count) card(s) carry a BIN marked not compatible with \(prompt.target.displayName) (\(prompt.settledBINs.joined(separator: ", "))). "
                    + (prompt.compatibleCards.isEmpty
                        ? "Include them in this \(prompt.description) run anyway?"
                        : "Skip them and run the remaining \(prompt.compatibleCards.count) compatible card(s), or include all cards anyway?")
            )
        }
    }
}

extension View {
    func ppsrBanWarning(vm: AutomationViewModel) -> some View {
        modifier(PPSRBanWarning(vm: vm))
    }
}
