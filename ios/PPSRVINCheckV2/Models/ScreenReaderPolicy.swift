import Foundation
import FoundationModels

/// The two reader decisions that belong to the user rather than to the app.
///
/// Carried into the reader as one value rather than read from storage inside it:
/// the reader runs on a background path with no main actor available, and a
/// setting that has to be fetched mid-read is a setting that gets fetched twice
/// and disagrees with itself.
nonisolated struct ScreenReaderPolicy: Sendable, Equatable {
    /// Whether the reader may fall back to the tier that leaves the phone.
    ///
    /// Off means the chain stops after the on-device tiers and reports no card,
    /// which is a genuinely worse hit rate in exchange for an absolute guarantee.
    /// That trade is the user's to make, so it is never chosen for them.
    var allowsCloudTier: Bool

    /// Whether a corrected digit must be corroborated before a search is spent.
    var confirmsRepairedNumber: Bool

    /// What a fresh install gets: today's behaviour, plus the free second look.
    ///
    /// The cloud tier stays on because turning it off silently would quietly lower
    /// the hit rate of an app that already works. The second look is on because it
    /// costs a moment and saves a wasted search.
    static let `default` = ScreenReaderPolicy(
        allowsCloudTier: true,
        confirmsRepairedNumber: true
    )

    /// Nothing leaves the phone under any circumstances.
    static let onDeviceOnly = ScreenReaderPolicy(
        allowsCloudTier: false,
        confirmsRepairedNumber: true
    )

    /// The tiers this policy permits, in the order the reader tries them.
    ///
    /// The reader gates the cloud tier on this rather than on the flag directly, so
    /// the rule a test can check and the rule that actually runs are the same line of
    /// code. A switch whose guard lives somewhere the tests cannot reach is a switch
    /// that silently stops working.
    var permittedTiers: [ScreenCheckActivityAttributes.ReadTier] {
        var tiers: [ScreenCheckActivityAttributes.ReadTier] = [.document, .onDeviceModel]
        if allowsCloudTier { tiers.append(.cloudVision) }
        return tiers
    }
}

/// Whether the steps behind the reader's switches can actually run on this phone.
///
/// A switch that appears to work but silently does nothing is worse than one that
/// is greyed out, so every unavailable state here carries the reason in plain
/// words rather than leaving the user to guess which of their settings is at fault.
@MainActor
enum ScreenReaderAvailability {
    /// Whether the on-device model can run, and why not when it cannot.
    enum ModelState: Equatable {
        case ready
        /// The phone is too old for Apple Intelligence.
        case deviceNotEligible
        /// The phone can, but the user has it switched off.
        case intelligenceOff
        /// Eligible and enabled, but the model is still downloading.
        case modelNotReady
        /// Unavailable for a reason this build does not recognise.
        case unavailable

        var isReady: Bool { self == .ready }

        /// The reason, written for the person reading the greyed-out row.
        var reason: String? {
            switch self {
            case .ready:
                nil
            case .deviceNotEligible:
                "This iPhone does not support Apple Intelligence."
            case .intelligenceOff:
                "Apple Intelligence is switched off in Settings."
            case .modelNotReady:
                "Apple Intelligence is still downloading its model."
            case .unavailable:
                "Apple Intelligence is unavailable on this iPhone."
            }
        }
    }

    static var model: ModelState {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .ready
        case .unavailable(let reason):
            // A plain default rather than `@unknown default`: the reasons are a
            // system enum that can gain cases, and an unfamiliar one still needs to
            // produce an honest "unavailable" rather than fail to build.
            switch reason {
            case .deviceNotEligible: return .deviceNotEligible
            case .appleIntelligenceNotEnabled: return .intelligenceOff
            case .modelNotReady: return .modelNotReady
            default: return .unavailable
            }
        }
    }

    /// Whether this build has somewhere to send the cloud tier's request.
    ///
    /// Without an endpoint and key the tier cannot run at all, so its switch is
    /// meaningless rather than merely off — and saying so is more honest than
    /// offering a control that changes nothing.
    static var isCloudConfigured: Bool {
        CloudVisionCardExtractor.isConfigured
    }
}
