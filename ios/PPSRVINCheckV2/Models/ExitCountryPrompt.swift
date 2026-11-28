import Foundation

/// One showing of the "Is your VPN on?" warning.
///
/// Carries the work it interrupted rather than leaving it parked in the view
/// model under a separate flag. That is what makes "Continue Anyway" honest: the
/// thing that runs afterwards is provably the same thing the user was warned
/// about, and a warning that gets dismissed some other way cannot leave a
/// half-armed action behind for the next press to trip over.
@MainActor
struct ExitCountryPrompt: Identifiable {
    let id: UUID = UUID()

    /// Where the connection was found to be leaving from.
    let reading: ExitCountryReading

    /// What to run if the user carries on.
    ///
    /// `nil` for the warning shown on opening the app, which interrupted
    /// nothing — so it has nothing to carry on with, and no Cancel to offer.
    let proceed: (() -> Void)?

    /// True when this warning is standing in front of something.
    var isHoldingAnAction: Bool { proceed != nil }
}
