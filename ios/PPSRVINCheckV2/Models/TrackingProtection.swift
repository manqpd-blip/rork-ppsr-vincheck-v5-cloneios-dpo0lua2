import Foundation
import Observation

/// How hard the in-app browser works to stop tracking.
///
/// The engine is still WebKit. These levels only add WebKit privacy knobs and
/// content-blocker lists — they do not pretend this phone is another browser.
nonisolated enum TrackingProtectionLevel: String, CaseIterable, Identifiable, Sendable {
    case standard
    case trackers
    case fingerprints
    case maximum

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: "Standard"
        case .trackers: "Trackers"
        case .fingerprints: "Fingerprints"
        case .maximum: "Maximum"
        }
    }

    var shortLabel: String {
        displayName
    }

    var summary: String {
        switch self {
        case .standard:
            "Leftover wipe, force HTTPS, phishing warning, and WebKit’s built-in cross-site tracking prevention."
        case .trackers:
            "Standard, plus block known trackers and ads."
        case .fingerprints:
            "Trackers, plus block known fingerprinting scripts."
        case .maximum:
            "Fingerprints, plus strip referrers and block third-party storage. Can break some pages."
        }
    }

    var blocksTrackers: Bool {
        switch self {
        case .standard: false
        case .trackers, .fingerprints, .maximum: true
        }
    }

    var blocksFingerprints: Bool {
        switch self {
        case .standard, .trackers: false
        case .fingerprints, .maximum: true
        }
    }

    var stripsReferrers: Bool { self == .maximum }

    var blocksThirdPartyStorage: Bool { self == .maximum }

    var droppedBack: TrackingProtectionLevel? {
        switch self {
        case .maximum: .fingerprints
        case .fingerprints: .trackers
        case .trackers: .standard
        case .standard: nil
        }
    }
}

/// Remembered tracking-protection level. Default is Maximum.
@MainActor
@Observable
final class TrackingProtectionSettings {
    static let shared = TrackingProtectionSettings()

    private static let key = "browser.trackingProtection.level.v1"

    var level: TrackingProtectionLevel {
        didSet {
            guard level != oldValue else { return }
            UserDefaults.standard.set(level.rawValue, forKey: Self.key)
        }
    }

    /// Drops Maximum to Fingerprints when the form fails to render.
    ///
    /// Returns true when a drop happened so the caller can rebuild the session
    /// and try once more.
    @discardableResult
    func dropBackFromMaximumIfNeeded() -> Bool {
        guard level == .maximum, let next = level.droppedBack else { return false }
        level = next
        return true
    }

    private init() {
        let stored = UserDefaults.standard.string(forKey: Self.key) ?? ""
        level = TrackingProtectionLevel(rawValue: stored) ?? .maximum
    }
}
