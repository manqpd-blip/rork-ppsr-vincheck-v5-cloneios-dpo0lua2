import Foundation
import CryptoKit
import UIKit

/// How a verdict photo was framed.
///
/// The distinction that matters is whether the framing was aimed at wording the
/// app actually found in the live page, or whether it fell back to photographing
/// whatever happened to be on screen. A fallback photo may not contain the
/// verdict at all, which is exactly the case a crop can mislead you about.
nonisolated enum CaptureFraming: String, Sendable, Equatable {
    /// Centred on the verdict word, located in the live page.
    case verdictWord
    /// The tightest element stating outcome wording, located in the live page.
    case outcomePhrase
    /// Nothing was located, so the visible page was photographed.
    case viewport
    /// The user's own framing, which they chose and can see for themselves.
    case manualCrop

    /// Aimed at a PayWay receipt or decline line, located in the live page.
    case paymentResult

    var label: String {
        switch self {
        case .verdictWord: "aimed at the verdict wording"
        case .outcomePhrase: "aimed at the outcome text"
        case .viewport: "visible page (wording not located)"
        case .manualCrop: "your own framing"
        case .paymentResult: "aimed at the payment result"
        }
    }

    /// True when the framing was aimed at something actually found in the page.
    var didLocateWording: Bool {
        switch self {
        case .verdictWord, .outcomePhrase, .manualCrop, .paymentResult: true
        case .viewport: false
        }
    }
}

/// What a capture is proof of.
///
/// Vehicle-check photos and PayWay photos both live in the debug album, but
/// they prove different things and must never stand in for each other.
nonisolated enum CaptureSubject: String, Sendable, Equatable {
    case vehicleCheck
    case payment
}

/// Whether a photo's origin record holds up.
nonisolated enum CaptureProofState: Sendable, Equatable {
    /// Came from a genuine result page, framed on wording found in that page.
    case confirmed
    /// Could not be confirmed. Treated as no verdict until you look at it.
    case unconfirmed
    /// Taken before origin records existed.
    case unavailable
}

/// Where a result photo came from.
///
/// Recorded at the moment of capture so a photo can be told apart from a
/// plausible-looking picture of nothing: the address of the page, that page's own
/// title, when the shutter fired, which part of the page was framed and why, and
/// a signature of the pixels.
///
/// Deliberately carries no page wording, no field values and no card details —
/// the address and title of a public search form are not secrets, everything
/// else here is a number or a category.
nonisolated struct CaptureProvenance: Sendable, Equatable {
    /// The address of the page the photo was taken from.
    let pageURL: String
    /// The page's own title, as the page reported it.
    let pageTitle: String
    /// When the shutter actually fired.
    let capturedAt: Date
    /// Which part of the page was framed, in page points.
    let region: CGRect
    /// How that framing was chosen.
    let framing: CaptureFraming
    /// SHA-256 of the close-up's pixels at capture.
    let imageSignature: String
    /// True when the page itself carried outcome wording at capture time.
    let sawOutcomeWording: Bool
    /// The page zoom in force when the shutter fired, e.g. `Auto-fit · 82%`.
    let pageZoomLabel: String
    /// The browser identity the report sent, e.g. `Firefox · Windows`.
    let browserIdentityLabel: String
    /// The tracking-protection level in force, e.g. `Maximum`.
    let trackingProtectionLabel: String
    /// What this photo is allowed to prove.
    let subject: CaptureSubject

    init(
        pageURL: String,
        pageTitle: String,
        capturedAt: Date,
        region: CGRect,
        framing: CaptureFraming,
        imageSignature: String,
        sawOutcomeWording: Bool,
        pageZoomLabel: String,
        browserIdentityLabel: String,
        trackingProtectionLabel: String,
        subject: CaptureSubject = .vehicleCheck
    ) {
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.capturedAt = capturedAt
        self.region = region
        self.framing = framing
        self.imageSignature = imageSignature
        self.sawOutcomeWording = sawOutcomeWording
        self.pageZoomLabel = pageZoomLabel
        self.browserIdentityLabel = browserIdentityLabel
        self.trackingProtectionLabel = trackingProtectionLabel
        self.subject = subject
    }

    /// True when the photo came from the host it claims to prove.
    var hostMatchesTarget: Bool {
        guard let host = URL(string: pageURL)?.host?.lowercased() else { return false }
        switch subject {
        case .vehicleCheck:
            let target = PPSREndpoint.host.lowercased()
            let isPPSR = host == target || host.hasSuffix("." + target)
            let isBoatFacts = host == "boatfacts.com.au"
                || host == "www.boatfacts.com.au"
                || host.hasSuffix(".boatfacts.com.au")
            return isPPSR || isBoatFacts
        case .payment:
            return host == "payway.com.au"
                || host == "www.payway.com.au"
                || host.hasSuffix(".payway.com.au")
        }
    }

    /// True when this photo can stand as proof of a vehicle-check verdict.
    ///
    /// Payment photos always return false here, even when they are genuine
    /// PayWay captures: they prove a payment, never a PPSR result, and must
    /// not be allowed to remove a card.
    var isOriginConfirmed: Bool {
        switch subject {
        case .vehicleCheck:
            return hostMatchesTarget && sawOutcomeWording && framing.didLocateWording
        case .payment:
            return false
        }
    }

    /// True when this photo can stand as proof of a PayWay payment.
    var isPaymentOriginConfirmed: Bool {
        subject == .payment && hostMatchesTarget
    }

    /// Why confirmation failed, for the details sheet.
    var unconfirmedReason: String? {
        switch subject {
        case .payment:
            if !hostMatchesTarget { return "The page address is not a PayWay address" }
            return nil
        case .vehicleCheck:
            if !hostMatchesTarget { return "The page address is not a PPSR or BoatFacts address" }
            if !sawOutcomeWording { return "The page carried no result wording" }
            if !framing.didLocateWording { return "The result wording could not be located to frame it" }
            return nil
        }
    }

    /// A short, readable form of the signature.
    var shortSignature: String {
        imageSignature.isEmpty ? "unavailable" : String(imageSignature.prefix(16))
    }

    /// Fingerprints an image's pixels.
    ///
    /// PNG rather than JPEG on purpose: a lossless encode of the same bitmap is
    /// reproducible, so recomputing this later is a fair comparison.
    static func signature(for image: UIImage) -> String {
        guard let data = image.pngData() else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
