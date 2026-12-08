import SwiftUI

/// Semantic colours for the operator console chrome.
///
/// One palette for Dashboard, Queue, Connection, recovery banners and the live
/// run pill — AccentColor / pine family, not a second teal language and not
/// purple AI sludge. Gatekeeper navy stays intentional deception chrome and
/// does not live here.
enum ConsoleTheme {
    /// Brand process accent — asset `#0B6E6E`.
    static let process = Color("AccentColor")

    /// Live / preferred route pine (`#294D4A`).
    static let routePreferred = Color(red: 0.16, green: 0.30, blue: 0.29)

    /// Fallback / recovering amber.
    static let routeFallback = Color(red: 0.78, green: 0.55, blue: 0.16)

    /// Working / pass green.
    static let success = Color(red: 0.18, green: 0.62, blue: 0.42)

    /// Fail / block / storage-fault rust.
    static let danger = Color(red: 0.72, green: 0.25, blue: 0.17)

    /// Caution / stuck / experimental amber (same family as routeFallback).
    static let warning = Color(red: 0.78, green: 0.55, blue: 0.16)

    /// Saturated start-button gradient stops in the AccentColor family.
    static let processBright = Color(red: 0.05, green: 0.62, blue: 0.58)
    static let processDeep = Color(red: 0.03, green: 0.40, blue: 0.44)

    /// Settings key for diamond/fire motion. Default off — calm console first.
    static let prestigeAnimationsStorageKey = "console.prestigeAnimationsEnabled"

    /// Primary run CTA fill when the control can start.
    static var processGradient: LinearGradient {
        LinearGradient(
            colors: [processBright, processDeep],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Frosted capsule fill used when Liquid Glass is unavailable.
    static var pillMaterial: Material { .ultraThinMaterial }

    /// Expanded live-run card material.
    static var cardMaterial: Material { .regularMaterial }
}

extension View {
    /// Applies Liquid Glass when the OS offers it; otherwise leaves the view
    /// alone so callers can keep an `ultraThinMaterial` / `regularMaterial` fill.
    @ViewBuilder
    func consoleGlassEffect<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self
        }
    }
}
