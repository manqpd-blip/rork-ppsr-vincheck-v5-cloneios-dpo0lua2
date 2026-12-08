//
//  Pins down the two promises this work makes: a result photo only counts as
//  proof when it can be traced to a real result page, and an erase reports what
//  it cleared as counts without ever naming a site.
//

import Testing
import Foundation
import UIKit
@testable import PPSRVINCheckV2

/// The interesting cases are the three ways origin confirmation can fail, and
/// the fact that failing it must not be allowed to delete a card.
@MainActor
struct CaptureProofTests {
    private static let realURL = "https://transact.ppsr.gov.au/CarCheck/Results"

    /// A one-pixel image is enough: these tests are about the record attached to
    /// a photo, not the photo.
    private func makeImage(_ shade: CGFloat = 0.5) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4))
        return renderer.image { context in
            UIColor(white: shade, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
    }

    private func makeProvenance(
        url: String = CaptureProofTests.realURL,
        framing: CaptureFraming = .verdictWord,
        sawOutcomeWording: Bool = true,
        signature: String = ""
    ) -> CaptureProvenance {
        CaptureProvenance(
            pageURL: url,
            pageTitle: "PPSR Car Check",
            capturedAt: Date(),
            region: CGRect(x: 0, y: 120, width: 640, height: 200),
            framing: framing,
            imageSignature: signature,
            sawOutcomeWording: sawOutcomeWording,
            pageZoomLabel: "Auto-fit · 100%",
            browserIdentityLabel: "Safari · iPhone",
            trackingProtectionLabel: "Maximum"
        )
    }

    private func makeScreenshot(
        provenance: CaptureProvenance?,
        autoResult: DebugScreenshot.AutoDetectedResult = .fail,
        image: UIImage? = nil
    ) -> DebugScreenshot {
        DebugScreenshot(
            stepName: "post_submit_result",
            cardDisplayNumber: "4111 1111 1111 1111",
            cardId: "card-1",
            vin: "WVWZZZ1JZXW000001",
            image: image ?? makeImage(),
            autoDetectedResult: autoResult,
            provenance: provenance
        )
    }

    // MARK: - Origin confirmation

    /// The happy path: right host, wording present, framed on located wording.
    @Test func realResultPageConfirms() {
        #expect(makeProvenance().isOriginConfirmed)
        #expect(makeScreenshot(provenance: makeProvenance()).proofState == .confirmed)
    }

    /// The case that matters most: a capture that worked, but not against PPSR.
    /// An error page or a redirect can look like a page and prove nothing.
    @Test func wrongHostDoesNotConfirm() {
        let elsewhere = makeProvenance(url: "https://example.com/CarCheck/Results")
        #expect(!elsewhere.isOriginConfirmed)
        #expect(elsewhere.unconfirmedReason == "The page address is not a PPSR address")

        let blank = makeProvenance(url: "about:blank")
        #expect(!blank.isOriginConfirmed)

        let empty = makeProvenance(url: "")
        #expect(!empty.isOriginConfirmed)
    }

    /// A subdomain of the real host is still the real host; a lookalike is not.
    @Test func hostMatchingIsNotFooledBySuffixes() {
        #expect(makeProvenance(url: "https://www.transact.ppsr.gov.au/x").hostMatchesTarget)
        #expect(!makeProvenance(url: "https://transact.ppsr.gov.au.evil.test/x").hostMatchesTarget)
    }

    /// A viewport fallback means the wording was never located, so the crop may
    /// not contain the verdict at all. That is precisely the misleading photo.
    @Test func viewportFallbackDoesNotConfirm() {
        let fallback = makeProvenance(framing: .viewport)
        #expect(!fallback.isOriginConfirmed)
        #expect(fallback.unconfirmedReason == "The result wording could not be located to frame it")
    }

    /// A page with no outcome wording is not evidence of an outcome.
    @Test func pageWithoutOutcomeWordingDoesNotConfirm() {
        let silent = makeProvenance(sawOutcomeWording: false)
        #expect(!silent.isOriginConfirmed)
        #expect(silent.unconfirmedReason == "The page carried no result wording")
    }

    /// The user's own framing counts as located: they chose it and can see it.
    @Test func manualCropCountsAsLocated() {
        #expect(CaptureFraming.manualCrop.didLocateWording)
        #expect(CaptureFraming.verdictWord.didLocateWording)
        #expect(CaptureFraming.outcomePhrase.didLocateWording)
        #expect(CaptureFraming.paymentResult.didLocateWording)
        #expect(!CaptureFraming.viewport.didLocateWording)
    }

    /// A genuine PayWay photo is payment proof, never a vehicle-check verdict.
    @Test func payWayPhotoCannotRemoveACard() {
        let payway = CaptureProvenance(
            pageURL: "https://www.payway.com.au/MakePayment",
            pageTitle: "Receipt",
            capturedAt: Date(),
            region: CGRect(x: 0, y: 40, width: 320, height: 120),
            framing: .paymentResult,
            imageSignature: "",
            sawOutcomeWording: true,
            pageZoomLabel: "Handoff · 80%",
            browserIdentityLabel: "Safari · iPhone",
            trackingProtectionLabel: "Maximum",
            subject: .payment
        )
        #expect(!payway.isOriginConfirmed)
        #expect(payway.isPaymentOriginConfirmed)
        #expect(payway.hostMatchesTarget)

        let shot = DebugScreenshot(
            stepName: "payway_result",
            cardDisplayNumber: "4111 1111 1111 1111",
            cardId: "card-1",
            vin: "",
            image: makeImage(),
            autoDetectedResult: .fail,
            provenance: payway,
            kind: .payment
        )
        #expect(shot.proofState == .confirmed)
        #expect(!shot.isProofIntact)
        #expect(!shot.canJustifyCardRemoval)
        shot.userOverride = .markedFail
        #expect(!shot.canJustifyCardRemoval)
    }

    /// Photos from before origin records exist are neither trusted nor accused.
    @Test func missingRecordReadsAsUnavailable() {
        let old = makeScreenshot(provenance: nil)
        #expect(old.proofState == .unavailable)
        #expect(!old.isProofIntact)
    }

    // MARK: - Card removal

    /// The irreversible action needs proof. An unproven fail nobody has looked
    /// at must never delete a card.
    @Test func unprovenFailCannotRemoveACard() {
        let unproven = makeScreenshot(provenance: makeProvenance(framing: .viewport))
        #expect(!unproven.canJustifyCardRemoval)
    }

    /// A proven fail can, and so can one a person reviewed and marked themselves.
    @Test func provenOrReviewedFailCanRemoveACard() {
        #expect(makeScreenshot(provenance: makeProvenance()).canJustifyCardRemoval)

        let reviewed = makeScreenshot(provenance: makeProvenance(framing: .viewport))
        reviewed.userOverride = .markedFail
        #expect(reviewed.canJustifyCardRemoval)
    }

    // MARK: - Signature

    /// The signature is taken from the pixels, so the same pixels still match.
    @Test func signatureMatchesItsOwnImage() {
        let image = makeImage(0.25)
        let signed = makeScreenshot(
            provenance: makeProvenance(signature: CaptureProvenance.signature(for: image)),
            image: image
        )
        #expect(signed.signatureMatches)
    }

    /// A record that does not describe these pixels is reported, not trusted.
    @Test func differentPixelsFailTheSignature() {
        let other = CaptureProvenance.signature(for: makeImage(0.9))
        let mismatched = makeScreenshot(
            provenance: makeProvenance(signature: other),
            image: makeImage(0.1)
        )
        #expect(!mismatched.signatureMatches)
    }

    /// A missing signature is not a match — absence of proof is not proof.
    @Test func absentSignatureIsNotAMatch() {
        #expect(!makeScreenshot(provenance: makeProvenance(signature: "")).signatureMatches)
    }

    /// The tamper check is deliberately separate from origin: altered pixels must
    /// not be able to flip a verdict, and a real page must not be doubted just
    /// because its signature was never recorded.
    @Test func signatureIsIndependentOfOriginConfirmation() {
        let confirmedButUnsigned = makeScreenshot(provenance: makeProvenance(signature: ""))
        #expect(confirmedButUnsigned.proofState == .confirmed)
        #expect(!confirmedButUnsigned.signatureMatches)
    }
}

/// The erase receipt is the only thing a wipe writes down, so what it does *not*
/// contain matters as much as what it does.
struct ShredReceiptTests {
    /// Counts, types and a duration — and a lane number rather than a hostname.
    @Test func summaryReportsCountsWithoutNamingSites() {
        let receipt = ShredReceipt(
            label: "lane 2",
            recordCount: 7,
            dataTypeCount: 14,
            durationMs: 43,
            didConfirm: true
        )
        let summary = receipt.summary
        #expect(summary.contains("7 site record(s)"))
        #expect(summary.contains("14 data type(s)"))
        #expect(summary.contains("lane 2"))
        #expect(summary.contains("43ms"))
        #expect(!summary.lowercased().contains("ppsr.gov.au"))
    }

    /// An unconfirmed erase says so plainly rather than claiming success.
    @Test func unconfirmedEraseIsNotReportedAsClean() {
        let receipt = ShredReceipt(
            label: "lane 1",
            recordCount: 3,
            dataTypeCount: 14,
            durationMs: 12,
            didConfirm: false
        )
        #expect(receipt.summary.contains("could not be confirmed"))
    }

    /// A session that stored nothing says that, instead of "0 records erased".
    @Test func emptySessionReadsHonestly() {
        let receipt = ShredReceipt(
            label: "lane 3",
            recordCount: 0,
            dataTypeCount: 14,
            durationMs: 5,
            didConfirm: true
        )
        #expect(receipt.summary.contains("nothing was stored"))
    }

    /// The no-op receipt is a confirmed one: there was genuinely nothing to do,
    /// which must not read as a failed wipe.
    @Test func nothingToDoCountsAsConfirmed() {
        #expect(ShredReceipt.nothingToDo.didConfirm)
        #expect(ShredReceipt.nothingToDo.recordCount == 0)
    }
}
