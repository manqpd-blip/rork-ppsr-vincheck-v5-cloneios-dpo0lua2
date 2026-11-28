import SwiftUI
import UIKit

/// What kind of device this is, and how big the app's own window is.
///
/// The distinction matters more than it looks. `UIScreen.main.bounds` is the
/// whole display, which on an iPad sharing the screen is not the app — a pill
/// clamped to it can be dragged out of reach, and a WebView sized to it renders
/// a page at a width the user is not looking at. Everything here asks the window
/// instead, and falls back to a phone-sized guess only when there is no window
/// at all (a one-press action running with the app closed).
@MainActor
enum DeviceLayout {
    /// True on iPad. Fixed for the life of the process, so it is safe to read
    /// from a view body.
    static let isPad: Bool = UIDevice.current.userInterfaceIdiom == .pad

    /// Used when the app has no window: an intent running with the app closed.
    static let fallbackWindowSize = CGSize(width: 390, height: 844)

    /// The size of the app's own window, not the display it sits on.
    static var windowSize: CGSize {
        guard let window = activeWindow else { return fallbackWindowSize }
        let size = window.bounds.size
        guard size.width > 1, size.height > 1 else { return fallbackWindowSize }
        return size
    }

    /// The foreground window, preferring the active scene over a backgrounded one.
    private static var activeWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first { $0.activationState == .foregroundActive }
        let scene = active ?? scenes.first { $0.activationState == .foregroundInactive } ?? scenes.first
        guard let scene else { return nil }
        return scene.windows.first { $0.isKeyWindow } ?? scene.windows.first
    }
}

/// Whether the current view has room for a two-pane layout.
///
/// Driven by the size class rather than by the device, so an iPad in Split View
/// gets the phone layout — which is the correct answer, because at that width a
/// list and a detail pane side by side would be two cramped columns instead of
/// one good one.
struct WideLayoutKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    /// True when there is iPad-class width to spend on a second pane.
    var isWideLayout: Bool {
        get { self[WideLayoutKey.self] }
        set { self[WideLayoutKey.self] = newValue }
    }
}

/// Reads the size class once, at the root, and publishes the answer downwards.
///
/// Views take the decision from the environment rather than each measuring the
/// size class themselves, so "wide" means exactly one thing everywhere and a
/// single change moves the whole app across the threshold.
struct WideLayoutReader: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content.environment(\.isWideLayout, DeviceLayout.isPad && horizontalSizeClass == .regular)
    }
}

extension View {
    /// Publishes `isWideLayout` to everything below.
    func readsWideLayout() -> some View {
        modifier(WideLayoutReader())
    }

    /// Caps a view at a comfortable reading width and centres it.
    ///
    /// Full-bleed forms are the classic iPad regression: a label on the far left
    /// and its value on the far right, with a metre of nothing between them.
    func readableColumn(_ maxWidth: CGFloat = 700) -> some View {
        frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
    }

    /// A pointer highlight that is inert on a touch-only device.
    func pointerHighlight(_ shape: HoverEffectShape = .automatic) -> some View {
        hoverEffect(shape.effect)
    }
}

/// The ids of the cards a list is currently showing, in the order it shows them.
///
/// Published upwards by the list so the split view can step through it with the
/// keyboard. A preference rather than shared state because the order is the
/// list's own business — it is the one thing that knows what the filters, the
/// search text and the sort have left visible.
struct VisibleCardOrderKey: PreferenceKey {
    static let defaultValue: [String] = []

    static func reduce(value: inout [String], nextValue: () -> [String]) {
        let next = nextValue()
        if !next.isEmpty { value = next }
    }
}

extension View {
    /// Tells the enclosing split view what this list is showing, in order.
    func publishesCardOrder(_ ids: [String]) -> some View {
        preference(key: VisibleCardOrderKey.self, value: ids)
    }
}

/// Moving through an ordered list with the keyboard.
///
/// One implementation for the card lists and the photo contact sheet, because
/// the two behaving differently at the ends of a list is exactly the kind of
/// difference nobody notices until it loses their place.
nonisolated enum ListStep {
    /// The id `delta` places away from `current`, clamped to the ends.
    ///
    /// Clamped rather than wrapped on purpose: both call sites are review
    /// queues, and silently jumping from the last item back to the first is how
    /// someone loses track of what they have already looked at. Returns the
    /// first id when nothing is selected yet, so the first press always lands
    /// somewhere. Returns nil when there is nowhere to go.
    static func next(from current: String?, in order: [String], delta: Int) -> String? {
        guard let first = order.first else { return nil }
        guard let current, let index = order.firstIndex(of: current) else { return first }
        let target = min(max(index + delta, 0), order.count - 1)
        guard target != index else { return nil }
        return order[target]
    }
}

/// The shapes the app's pointer highlights come in.
enum HoverEffectShape {
    case automatic
    case lift
    case highlight

    var effect: HoverEffect {
        switch self {
        case .automatic: .automatic
        case .lift: .lift
        case .highlight: .highlight
        }
    }
}
