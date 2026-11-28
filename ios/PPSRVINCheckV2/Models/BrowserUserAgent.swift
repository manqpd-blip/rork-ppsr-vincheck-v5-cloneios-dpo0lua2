import Foundation
import Observation

/// Groups for the identity picker.
///
/// Kept as its own type because `BrowserDevice` needs it and the picker's
/// sections are built from it. `thisDevice` and `custom` are the two entries
/// that are not catalogue devices at all.
nonisolated enum BrowserUserAgentFamily: String, CaseIterable, Identifiable, Sendable {
    case thisDevice
    case safari
    case chrome
    case firefox
    case edge
    case opera
    case samsung
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thisDevice: "This Device"
        case .safari: "Safari"
        case .chrome: "Chrome"
        case .firefox: "Firefox"
        case .edge: "Edge"
        case .opera: "Opera"
        case .samsung: "Samsung Internet"
        case .custom: "Custom"
        }
    }

    /// The devices in this family. Empty for the two that hold none.
    var devices: [BrowserDevice] {
        switch self {
        case .thisDevice, .custom: []
        default: BrowserDeviceCatalogue.devices(in: self)
        }
    }

    /// Families that actually contain devices, in picker order.
    static var deviceFamilies: [BrowserUserAgentFamily] {
        allCases.filter { !$0.devices.isEmpty }
    }
}

/// What the app is currently set to present itself as.
///
/// Three possibilities, and only one of them is a catalogue device: this phone's
/// own identity, a device from the catalogue, or a header the user typed.
nonisolated enum BrowserIdentitySelection: Equatable, Sendable {
    /// WebKit's own header, and this phone's own real signals.
    case thisDevice
    /// A device from the catalogue, by id.
    case catalogue(String)
    /// A header the user pasted. Nothing else is changed to match it, because
    /// there is nothing to match it *to*.
    case custom

    var storedValue: String {
        switch self {
        case .thisDevice: "device"
        case .catalogue(let id): id
        case .custom: "custom"
        }
    }

    /// Reads a stored value, including the ids written by the header-only
    /// design — those are the ids of the devices that replaced them.
    init(stored: String?) {
        switch stored {
        case "device", nil, "": self = .thisDevice
        case "custom": self = .custom
        case .some(let id):
            self = BrowserDeviceCatalogue.device(id: id) != nil ? .catalogue(id) : .thisDevice
        }
    }

    /// The catalogue device this selection names, if it names one.
    var device: BrowserDevice? {
        guard case .catalogue(let id) = self else { return nil }
        return BrowserDeviceCatalogue.device(id: id)
    }

    /// Selections auto-rotation may pick. This device and Custom stay out.
    var isRotatable: Bool {
        if case .catalogue = self { return true }
        return false
    }
}

/// The identity a report or the watchable browser will actually send.
///
/// Carries the whole device rather than a header string, so every signal that
/// has to agree with the header travels with it and cannot be forgotten at one
/// of the places that applies it.
nonisolated struct BrowserIdentityAssignment: Equatable, Sendable {
    let selection: BrowserIdentitySelection
    let customString: String

    init(selection: BrowserIdentitySelection, customString: String = "") {
        self.selection = selection
        self.customString = customString
    }

    /// Convenience for the catalogue case, which is nearly every use.
    init(device: BrowserDevice) {
        self.selection = .catalogue(device.id)
        self.customString = ""
    }

    var device: BrowserDevice? { selection.device }

    var label: String {
        switch selection {
        case .thisDevice:
            return "This iPhone"
        case .custom:
            let trimmed = customString.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "This iPhone" : "Custom"
        case .catalogue:
            return device?.displayName ?? "This iPhone"
        }
    }

    /// What `WKWebView.customUserAgent` should be set to. `nil` is the device.
    var userAgent: String? {
        switch selection {
        case .thisDevice:
            return nil
        case .custom:
            let trimmed = customString.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .catalogue:
            return device?.userAgent
        }
    }

    /// Whether the page is asked for in its desktop form.
    ///
    /// Taken from the device's own shape now, rather than from a list kept
    /// beside the headers that could disagree with them.
    var prefersDesktopSite: Bool { device?.prefersDesktopSite ?? false }

    /// The width the page should be laid out at, or `nil` to use the window.
    ///
    /// A desktop identity that renders a 402-point page is a desktop in name
    /// only: the site serves its narrow layout, the field positions are the
    /// mobile ones, and the screenshot shows a phone. The claimed screen width
    /// is used instead, so what a run sees matches what it says it is.
    var layoutWidth: CGFloat? {
        guard let device else { return nil }
        return CGFloat(device.screen.width)
    }

    /// The document-start script that makes the read signals agree.
    var deviceScript: String? { BrowserDeviceScript.source(for: device) }
}

/// Pure rotation math, kept off the settings object so tests can pin it down.
nonisolated enum BrowserIdentityRotation {
    /// Every catalogue device, in catalogue order.
    static var pool: [String] { BrowserDeviceCatalogue.all.map(\.id) }

    /// The identity to send now, given the last one used and the starting point.
    static func next(after lastUsed: String?, startingAt start: String?) -> String {
        let pool = self.pool
        let startIndex: Int
        if let start, let idx = pool.firstIndex(of: start) {
            startIndex = idx
        } else {
            startIndex = 0
        }
        var candidate = pool[startIndex]
        if let lastUsed, candidate == lastUsed, pool.count > 1 {
            candidate = pool[(startIndex + 1) % pool.count]
        }
        return candidate
    }

    static func advance(after used: String) -> String {
        let pool = self.pool
        guard let idx = pool.firstIndex(of: used) else { return pool[0] }
        return pool[(idx + 1) % pool.count]
    }
}

/// Remembered identity choice, plus per-report rotation.
@MainActor
@Observable
final class BrowserIdentitySettings {
    static let shared = BrowserIdentitySettings()

    private enum Keys {
        static let preset = "browser.userAgent.preset.v1"
        static let custom = "browser.userAgent.custom.v1"
        static let autoRotate = "browser.userAgent.autoRotate.v1"
        static let next = "browser.userAgent.next.v1"
        static let lastUsed = "browser.userAgent.lastUsed.v1"
    }

    private var isHydrating = true

    var selection: BrowserIdentitySelection {
        didSet {
            guard !isHydrating, selection != oldValue else { return }
            UserDefaults.standard.set(selection.storedValue, forKey: Keys.preset)
            if autoRotate, case .catalogue(let id) = selection {
                nextRotation = id
            }
        }
    }

    var customString: String {
        didSet {
            guard !isHydrating, customString != oldValue else { return }
            UserDefaults.standard.set(customString, forKey: Keys.custom)
        }
    }

    /// When on, every report claims the next device from the catalogue.
    var autoRotate: Bool {
        didSet {
            guard !isHydrating, autoRotate != oldValue else { return }
            UserDefaults.standard.set(autoRotate, forKey: Keys.autoRotate)
            if autoRotate, case .catalogue(let id) = selection {
                nextRotation = id
            }
            if !autoRotate, let lastUsed, BrowserDeviceCatalogue.device(id: lastUsed) != nil {
                selection = .catalogue(lastUsed)
            }
        }
    }

    /// Next device rotation will try, before the consecutive-skip.
    var nextRotation: String {
        didSet {
            guard !isHydrating, nextRotation != oldValue else { return }
            UserDefaults.standard.set(nextRotation, forKey: Keys.next)
        }
    }

    private(set) var lastUsed: String? {
        didSet {
            guard !isHydrating, lastUsed != oldValue else { return }
            UserDefaults.standard.set(lastUsed, forKey: Keys.lastUsed)
        }
    }

    /// What `WKWebView.customUserAgent` should be set to for the locked choice.
    var resolvedUserAgent: String? { peekIdentity().userAgent }

    var shortLabel: String {
        autoRotate ? "Next \u{00B7} \(peekIdentity().label)" : peekIdentity().label
    }

    /// The identity the next report (or the watchable browser) will send.
    /// Does not consume a rotation slot.
    func peekIdentity() -> BrowserIdentityAssignment {
        if autoRotate {
            let next = BrowserIdentityRotation.next(after: lastUsed, startingAt: nextRotation)
            return BrowserIdentityAssignment(selection: .catalogue(next))
        }
        return BrowserIdentityAssignment(selection: selection, customString: customString)
    }

    /// Claims the identity for one report. Advances rotation when the toggle is on.
    func claimForReport() -> BrowserIdentityAssignment {
        guard autoRotate else {
            return BrowserIdentityAssignment(selection: selection, customString: customString)
        }
        let used = BrowserIdentityRotation.next(after: lastUsed, startingAt: nextRotation)
        lastUsed = used
        nextRotation = BrowserIdentityRotation.advance(after: used)
        return BrowserIdentityAssignment(selection: .catalogue(used))
    }

    /// The selection the picker should mark as the starting point.
    var markedSelection: BrowserIdentitySelection {
        guard autoRotate else { return selection }
        return .catalogue(BrowserIdentityRotation.next(after: lastUsed, startingAt: nextRotation))
    }

    private init() {
        selection = BrowserIdentitySelection(stored: UserDefaults.standard.string(forKey: Keys.preset))
        customString = UserDefaults.standard.string(forKey: Keys.custom) ?? ""
        if UserDefaults.standard.object(forKey: Keys.autoRotate) == nil {
            autoRotate = true
        } else {
            autoRotate = UserDefaults.standard.bool(forKey: Keys.autoRotate)
        }
        let storedNext = UserDefaults.standard.string(forKey: Keys.next) ?? ""
        nextRotation = BrowserDeviceCatalogue.device(id: storedNext) != nil
            ? storedNext
            : BrowserDeviceCatalogue.fallback.id
        let storedLast = UserDefaults.standard.string(forKey: Keys.lastUsed)
        lastUsed = storedLast.flatMap { BrowserDeviceCatalogue.device(id: $0) != nil ? $0 : nil }
        isHydrating = false
    }
}
