import Foundation
import UIKit

nonisolated enum UserResultOverride: String, Sendable {
    case none
    case markedPass
    case markedFail
}

@Observable
final class DebugScreenshot: Identifiable {
    let id: String
    let timestamp: Date
    let stepName: String
    let cardDisplayNumber: String
    let cardId: String
    let vin: String
    let email: String
    /// The single 1.00x verdict crop this check produced.
    let image: UIImage

    /// Where this photo came from. Nil only for photos taken before origin
    /// records existed.
    let provenance: CaptureProvenance?

    /// A wider, smaller shot of the surrounding page, kept so the close-up can
    /// be checked against its own context rather than taken on trust.
    let contextImage: UIImage?

    var note: String
    var autoDetectedResult: AutoDetectedResult = .unknown
    var userOverride: UserResultOverride = .none
    var userNote: String = ""
    /// What this photo is allowed to prove. Payment captures never remove a card.
    let kind: Kind

    nonisolated enum AutoDetectedResult: String, Sendable {
        case pass
        case fail
        case unknown
    }

    nonisolated enum Kind: String, Sendable {
        case vehicleCheck
        case payment
    }

    var albumKey: String {
        "\(cardId.isEmpty ? cardDisplayNumber : cardId)"
    }

    var albumTitle: String {
        cardDisplayNumber
    }

    var effectiveResult: UserResultOverride {
        if userOverride != .none { return userOverride }
        switch autoDetectedResult {
        case .pass: return .markedPass
        case .fail: return .markedFail
        case .unknown: return .none
        }
    }

    /// Kept as the name every call site already reads.
    ///
    /// A check used to keep a full-page image and an optional crop of it; now the
    /// capture is the crop, so the two are the same picture. Use this where the
    /// picture is actually being looked at; use `thumbnail` in a row or a grid.
    var displayImage: UIImage {
        image
    }

    /// Ignored by observation on purpose: filling a cache on first read is not a
    /// change to the screenshot, and treating it as one would invalidate whatever
    /// view happened to ask for the thumbnail while it was drawing.
    @ObservationIgnored private var cachedThumbnail: UIImage?

    /// A small copy for rows and grids, drawn once and then reused.
    var thumbnail: UIImage {
        if let cachedThumbnail { return cachedThumbnail }
        let made = image.downsampled(toWidth: 240)
        cachedThumbnail = made
        return made
    }

    init(stepName: String, cardDisplayNumber: String, cardId: String = "", vin: String, email: String = "", image: UIImage, note: String = "", autoDetectedResult: AutoDetectedResult = .unknown, provenance: CaptureProvenance? = nil, contextImage: UIImage? = nil, kind: Kind = .vehicleCheck) {
        self.id = UUID().uuidString
        self.timestamp = Date()
        self.stepName = stepName
        self.cardDisplayNumber = cardDisplayNumber
        self.cardId = cardId
        self.vin = vin
        self.email = email
        self.image = image
        self.note = note
        self.autoDetectedResult = autoDetectedResult
        self.provenance = provenance
        self.contextImage = contextImage
        self.kind = kind
    }

    // MARK: - Proof

    /// Whether this photo's origin record holds up.
    var proofState: CaptureProofState {
        guard let provenance else { return .unavailable }
        switch kind {
        case .payment:
            return provenance.isPaymentOriginConfirmed ? .confirmed : .unconfirmed
        case .vehicleCheck:
            return provenance.isOriginConfirmed ? .confirmed : .unconfirmed
        }
    }

    /// True when the photo can stand as proof of a vehicle-check verdict.
    var isProofIntact: Bool {
        kind == .vehicleCheck && proofState == .confirmed
    }

    /// True when this is a PayWay result photo, never a vehicle-check verdict.
    var isPaymentProof: Bool { kind == .payment }

    /// True when there is a wider shot to compare the close-up against.
    var hasContextShot: Bool {
        contextImage != nil
    }

    /// Ignored by observation for the same reason the thumbnail cache is: filling
    /// a cache on first read is not a change to the screenshot.
    @ObservationIgnored private var cachedSignatureMatches: Bool?

    /// Whether the pixels still match the signature taken at capture.
    ///
    /// Computed once and remembered: re-encoding the bitmap is far too expensive
    /// to repeat on every redraw. Kept separate from `proofState` on purpose —
    /// this answers "was it altered afterwards", which is a different question
    /// from "did it come from a real result page", and only the latter is
    /// allowed to change a verdict.
    var signatureMatches: Bool {
        if let cachedSignatureMatches { return cachedSignatureMatches }
        guard let provenance, !provenance.imageSignature.isEmpty else {
            cachedSignatureMatches = false
            return false
        }
        let matches = CaptureProvenance.signature(for: image) == provenance.imageSignature
        cachedSignatureMatches = matches
        return matches
    }

    /// True when a fail on this photo is allowed to remove a card.
    ///
    /// Either the origin record holds up, or you looked at it yourself and said
    /// so. An unproven fail nobody has reviewed never removes anything.
    var canJustifyCardRemoval: Bool {
        if kind == .payment { return false }
        return hasUserOverride || isProofIntact
    }

    var formattedTime: String {
        timestamp.formatted(DateFormatting.clockTime)
    }

    var hasUserOverride: Bool {
        userOverride != .none
    }

    var overrideLabel: String {
        switch userOverride {
        case .none: "Auto"
        case .markedPass: "Marked Pass"
        case .markedFail: "Marked Fail"
        }
    }
}
