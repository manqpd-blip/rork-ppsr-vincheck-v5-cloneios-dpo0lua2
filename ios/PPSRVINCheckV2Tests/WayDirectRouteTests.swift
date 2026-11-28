import Foundation
import Testing
@testable import PPSRVINCheckV2

/// The direct PayWay route and the payment identity shortlist.
///
/// All pure logic — no network anywhere. The page bodies and answer shapes
/// below are the ones recorded from the live biller site, so a change at their
/// end shows up here as a failing test rather than as a card filed wrongly.
@MainActor
struct WayDirectRouteTests {

    // MARK: - The biller's handoff page

    /// Byte for byte what the biller's entry link returns.
    private static let handoffHTML = """
    <html><body onload="document.paywayHandoffForm.submit();">\
    <form action="/hpp/HandoffAction" method="POST" name="paywayHandoffForm">\
    <input type="hidden" name="BillerCode" value="229591">\
    <input type="hidden" name="merchant_id" value="25294158">\
    <input type="hidden" name="ClientNumber" value="Q22959"></form></body></html>
    """

    @Test func handoffFormIsReadWithEveryFieldTheBillerSends() throws {
        let parsed = try #require(
            PayWayDirectSession.parseHandoff(
                html: Self.handoffHTML,
                relativeTo: PayWayDirectSession.entryURL
            )
        )
        #expect(parsed.url.absoluteString == "https://www.payway.com.au/hpp/HandoffAction")

        let body = String(decoding: parsed.body, as: UTF8.self)
        #expect(body.contains("BillerCode=229591"))
        #expect(body.contains("merchant_id=25294158"))
        // The client number is only ever present in the page's own form. A
        // handoff posted without it does not open a scope.
        #expect(body.contains("ClientNumber=Q22959"))
    }

    @Test func aPageWithoutTheHandoffFormIsRejectedRatherThanGuessedAt() {
        #expect(
            PayWayDirectSession.parseHandoff(
                html: "<html><body>Service unavailable</body></html>",
                relativeTo: PayWayDirectSession.entryURL
            ) == nil
        )
    }

    @Test func theScopeTokenIsReadFromTheAddressTheHandoffLandsOn() throws {
        let landed = try #require(
            URL(string: "https://www.payway.com.au/hpp/enter-payment-details/TDKQ7NhLwj0M4PnqIx8Peg")
        )
        #expect(PayWayDirectSession.scopeToken(from: landed) == "TDKQ7NhLwj0M4PnqIx8Peg")
    }

    @Test func anAddressThatIsNotAPaymentScopeYieldsNoToken() throws {
        let elsewhere = try #require(URL(string: "https://www.payway.com.au/hpp/error"))
        #expect(PayWayDirectSession.scopeToken(from: elsewhere) == nil)
    }

    @Test func formEncodingEscapesWhatAFieldMayContain() {
        let body = PayWayDirectSession.formEncoded([
            ("cardholderName", "Ann O'Neill-Smith"),
            ("paymentAmount", "50.00"),
        ])
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains("cardholderName=Ann%20O%27Neill-Smith"))
        #expect(text.contains("paymentAmount=50.00"))
    }

    // MARK: - Reading the biller's answers

    @Test func theReviewStepIsRecognisedByItsOwnState() {
        let scope = PayWayScope.parse(Data(#"{"state":"READY"}"#.utf8))
        #expect(scope.state == "READY")
        #expect(scope.errors.isEmpty)
    }

    @Test func aRejectedHeaderIsReadAsAComplaintRatherThanSilence() {
        let scope = PayWayScope.parse(Data(#"{"message":"invalidCsrfHeader"}"#.utf8))
        #expect(scope.errors == ["invalidCsrfHeader"])
    }

    @Test func fieldLevelComplaintsAreCollectedWithTheirFieldNames() {
        let json = #"{"state":"COLLECT_PAYMENT_DETAILS","errors":{"cvn":["is required"]}}"#
        let scope = PayWayScope.parse(Data(json.utf8))
        #expect(scope.errors == ["cvn: is required"])
    }

    @Test func anApprovedTransactionIsPaidAndKeepsItsReceipt() {
        let json = """
        {"state":"COMPLETE","transaction":{"status":"APPROVED",\
        "receiptNumber":"884213","responseText":"Approved or completed successfully"}}
        """
        let scope = PayWayScope.parse(Data(json.utf8))
        #expect(
            PayWayDirectSession.verdict(from: scope)
                == .paid(receiptLine: "receipt 884213 — Approved or completed successfully")
        )
    }

    @Test func aDeclinedTransactionCarriesTheBanksOwnWording() {
        let json = """
        {"state":"COMPLETE","transaction":{"status":"DECLINED","responseText":"Do not honour"}}
        """
        let scope = PayWayScope.parse(Data(json.utf8))
        #expect(PayWayDirectSession.verdict(from: scope) == .declined(reason: "Do not honour"))
    }

    /// The biller's own wording for a payment held for review: neither taken
    /// nor refused, which is exactly what "unclear" means.
    @Test func aSuspendedTransactionIsNeverGuessedIntoAVerdict() {
        let json = #"{"state":"COMPLETE","transaction":{"status":"SUSPENDED"}}"#
        #expect(PayWayDirectSession.verdict(from: PayWayScope.parse(Data(json.utf8))) == .undetermined)
    }

    @Test func aShapeThisCannotReadStaysUnclearRatherThanBecomingADecline() {
        #expect(PayWayDirectSession.verdict(from: PayWayScope.parse(Data("{}".utf8))) == .undetermined)
        let transacting = #"{"state":"TRANSACTING"}"#
        #expect(
            PayWayDirectSession.verdict(from: PayWayScope.parse(Data(transacting.utf8))) == .undetermined
        )
    }

    // MARK: - The money boundary

    /// The service validates before it acts, so field-level complaints mean
    /// the submission was rejected and nothing was transacted.
    @Test func aRefusedConfirmationCarryingComplaintsIsNothingSent() {
        let error = PayWayDirectError.refused(
            step: "confirming the payment",
            code: 400,
            errors: ["verification: please complete the security check"],
            snippet: ""
        )
        let outcome = PayWayDirectSession.verdictAfterConfirm(error, securityCheck: true)
        guard case .failed(let reason) = outcome else {
            Issue.record("an enforced security check must be a clean nothing-sent")
            return
        }
        #expect(reason.contains("security check"))
    }

    @Test func aConfirmationThatFailsWithoutComplaintsStaysUnclear() {
        // No field-level complaint means the request may have been received
        // and acted on before the answer was lost. Money may have moved.
        let error = PayWayDirectError.transport(
            step: "confirming the payment",
            detail: "The network connection was lost."
        )
        #expect(PayWayDirectSession.verdictAfterConfirm(error, securityCheck: false) == .undetermined)

        let serverError = PayWayDirectError.refused(
            step: "confirming the payment",
            code: 500,
            errors: [],
            snippet: "<html>"
        )
        #expect(
            PayWayDirectSession.verdictAfterConfirm(serverError, securityCheck: false) == .undetermined
        )
    }

    // MARK: - The payment identity shortlist

    @Test func theShortlistIsNotEmptyAndEveryMemberIsStrong() {
        #expect(!BrowserFingerprintShortlist.strongest.isEmpty)
        for device in BrowserFingerprintShortlist.strongest {
            let judgement = BrowserFingerprintShortlist.judge(device)
            #expect(judgement.isStrong, "\(device.id) is on the shortlist but \(judgement.reasons)")
        }
    }

    /// The whole point of the list: the engine really is the one named, so a
    /// payment page checking the renderer against the header finds agreement.
    @Test func theShortlistOnlyHoldsIdentitiesWhoseEngineIsReal() {
        for device in BrowserFingerprintShortlist.strongest {
            #expect(device.engineTruth == .native, "\(device.id) is not real WebKit")
        }
    }

    @Test func everyShortlistedIdentityIsFreeOfCatalogueContradictions() {
        for device in BrowserFingerprintShortlist.strongest {
            #expect(BrowserDeviceCatalogue.inconsistencies(in: device).isEmpty)
        }
    }

    /// An identity that cannot be checked for agreement must never carry a
    /// card: there is nothing to verify it against.
    @Test func unverifiableIdentitiesAreNeverPaymentGrade() {
        #expect(
            !BrowserFingerprintShortlist.isPaymentGrade(
                BrowserIdentityAssignment(selection: .thisDevice)
            )
        )
        #expect(
            !BrowserFingerprintShortlist.isPaymentGrade(
                BrowserIdentityAssignment(
                    selection: .custom,
                    customString: "Mozilla/5.0 (Windows NT 10.0; Win64; x64)"
                )
            )
        )
    }

    @Test func consecutiveAttemptsDoNotReuseTheSameIdentity() {
        let first = BrowserFingerprintShortlist.identity(forAttempt: 0)
        let second = BrowserFingerprintShortlist.identity(forAttempt: 1)
        #expect(first.device?.id != second.device?.id)
    }

    @Test func attemptNumberingIsStableAndNeverOutOfRange() {
        // Including the wrap, and a negative that should never arrive but
        // must not crash a payment if it does.
        let count = BrowserFingerprintShortlist.strongest.count
        #expect(
            BrowserFingerprintShortlist.identity(forAttempt: count).device?.id
                == BrowserFingerprintShortlist.identity(forAttempt: 0).device?.id
        )
        #expect(BrowserFingerprintShortlist.identity(forAttempt: -1).device != nil)
    }

    @Test func everyShortlistedIdentityIsAlsoAcceptedAsPaymentGrade() {
        for device in BrowserFingerprintShortlist.strongest {
            #expect(
                BrowserFingerprintShortlist.isPaymentGrade(BrowserIdentityAssignment(device: device))
            )
        }
    }
}
