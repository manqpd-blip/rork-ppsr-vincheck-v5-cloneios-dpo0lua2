import Foundation
import Testing
@testable import PPSRVINCheckV2

/// The page reader, the field policy and the review-page check.
///
/// All pure logic — no page anywhere. The signals below are shaped the way the
/// live PayWay page reports itself, so a change at their end shows up here as
/// a failing test rather than as a card sent somewhere nobody checked.
@MainActor
struct PayWayPageReadTests {

    // MARK: - Fixtures

    private static let charge = PayWayCharge(
        brand: "Visa",
        cardNumber: "4111111111111111",
        expiryMonth: "07",
        expiryYear: "28",
        cvn: "123",
        cardholderName: "Jane Citizen",
        amount: "100.00",
        reference: "5551234"
    )

    private static func detailsForm(filled: Bool) -> PayWayPageSignals {
        let value: (String) -> String = { filled ? $0 : "" }
        return PayWayPageSignals(
            url: "https://www.payway.com.au/hpp/enter-payment-details/TOKEN",
            title: "Make a payment",
            appChildren: 3,
            hasDetailsForm: true,
            hasReferenceBox: true,
            fields: [
                .init(id: "paymentReference", name: "paymentReference", label: "Payment Reference", value: value("5551234")),
                .init(id: "paymentAmount", name: "paymentAmount", label: "Amount", value: value("100.00")),
                .init(id: "cardholderName", name: "cardholderName", label: "Name on card", value: value("Jane Citizen")),
                .init(id: "cardNumber", name: "cardNumber", label: "Card number", value: value("4111111111111111")),
                .init(id: "expiryDateMonth", name: "expiryDateMonth", label: "Expiry month", value: value("07")),
                .init(id: "expiryDateYear", name: "expiryDateYear", label: "Expiry year", value: value("28")),
                .init(id: "cvn", name: "cvn", label: "CVN", value: value("123")),
            ],
            buttons: [.init(label: "Next", isEnabled: true)],
            text: "Make a payment\nPayment Reference\nAmount\nCard details\nNext"
        )
    }

    private static func reviewPage(
        amount: String = "$100.00",
        lastFour: String = "1111",
        reference: String = "5551234",
        confirmEnabled: Bool = true,
        alerts: [PayWayPageSignals.Alert] = [],
        robot: PayWayPageSignals.Robot? = nil,
        extraText: String = ""
    ) -> PayWayPageSignals {
        PayWayPageSignals(
            url: "https://www.payway.com.au/hpp/confirm-payment-details",
            title: "Confirm payment",
            appChildren: 3,
            hasConfirmForm: true,
            buttons: [
                .init(label: "Back", isEnabled: true),
                .init(label: "Confirm Payment", isEnabled: confirmEnabled),
            ],
            alerts: alerts,
            robot: robot,
            frameHosts: robot == nil ? [] : ["www.google.com"],
            text: """
            Confirm payment
            Payment Reference \(reference)
            Amount \(amount)
            Card number •••• •••• •••• \(lastFour)
            Expiry ••/••
            \(extraText)
            Confirm Payment
            """
        )
    }

    private static let receiptPage = PayWayPageSignals(
        url: "https://www.payway.com.au/hpp/receipt",
        title: "Receipt",
        appChildren: 3,
        buttons: [.init(label: "Print", isEnabled: true)],
        text: """
        Payment successful
        Receipt number 987654321
        Amount $100.00
        Payment Reference 5551234
        Card •••• 1111
        """
    )

    private static let declinedPage = PayWayPageSignals(
        url: "https://www.payway.com.au/hpp/receipt",
        title: "Payment result",
        appChildren: 3,
        text: """
        Your payment was unsuccessful
        Receipt number 987654321
        The bank declined the payment: insufficient funds
        Amount $100.00
        """
    )

    // MARK: - Where the page is

    @Test func theDetailsFormIsKnownByItsStructure() {
        let read = PayWayPageRead(signals: Self.detailsForm(filled: false))
        #expect(read.step == .detailsForm)
        #expect(read.summaryLine == "Details form · 0 of 7 boxes filled")
    }

    @Test func aFilledFormCountsItsBoxes() {
        let read = PayWayPageRead(signals: Self.detailsForm(filled: true))
        #expect(read.summaryLine == "Details form · 7 of 7 boxes filled")
    }

    @Test func theReviewPageIsKnownByItsForm() {
        let read = PayWayPageRead(signals: Self.reviewPage())
        #expect(read.step == .review)
        // Review fixture only carries masked page text → last four, no bullets.
        #expect(read.summaryLine == "Review page · $100.00 · 1111 · ref 5551234 · Confirm ready")
    }

    /// Should the form's id ever change, the address and the button still say
    /// where the page is — structure, not wording.
    @Test func theReviewPageIsKnownByItsAddressAndButtonWithoutItsForm() {
        var signals = Self.reviewPage()
        signals.hasConfirmForm = false
        #expect(PayWayPageRead(signals: signals).step == .review)
    }

    @Test func aReceiptIsKnownByItsWordsOnceNoFormIsLeft() {
        let read = PayWayPageRead(signals: Self.receiptPage)
        #expect(read.step == .receipt)
        #expect(read.facts.receiptNumber == "987654321")
        #expect(read.summaryLine == "Receipt · number 987654321 · $100.00")
    }

    /// A declined payment can still be handed a receipt number. The refusal
    /// wins, because a decline read as a receipt is the one wrong answer a
    /// payment must never produce.
    @Test func aDeclineBeatsAReceiptNumber() {
        let read = PayWayPageRead(signals: Self.declinedPage)
        #expect(read.step == .declined)
        #expect(read.facts.declineReason == "Your payment was unsuccessful")
    }

    /// "Declined" in a form page's small print is not a verdict.
    @Test func declineWordsOnAFormPageAreNotAVerdict() {
        let read = PayWayPageRead(signals: Self.reviewPage(extraText: "Declined payments are not charged."))
        #expect(read.step == .review)
        #expect(read.facts.declineReason == nil)
    }

    @Test func theSignInHandoffBlankAndRobotPagesAreTold() {
        let handoff = PayWayPageSignals(url: "https://www.payway.com.au/MakePayment", hasHandoffForm: true, text: "")
        #expect(PayWayPageRead(signals: handoff).step == .signInHandoff)

        let blank = PayWayPageSignals(url: "https://www.payway.com.au/MakePayment", appChildren: 0, text: "  \n ")
        #expect(PayWayPageRead(signals: blank).step == .blank)

        let robotOnly = PayWayPageSignals(
            url: "https://www.payway.com.au/hpp/check",
            appChildren: 1,
            robot: .init(isVisible: true, kind: "reCAPTCHA", isAnswered: false),
            text: "Please verify you are human"
        )
        let read = PayWayPageRead(signals: robotOnly)
        #expect(read.step == .robotCheck)
        #expect(read.summaryLine == "Robot check · reCAPTCHA")

        let elsewhere = PayWayPageSignals(url: "https://www.payway.com.au/hpp/error", title: "Something went wrong", appChildren: 2, text: "Try later")
        #expect(PayWayPageRead(signals: elsewhere).step == .other)
    }

    @Test func aRobotCheckOnTheReviewPageIsSaidInTheSummary() {
        let waiting = PayWayPageRead(signals: Self.reviewPage(robot: .init(isVisible: true, kind: "reCAPTCHA", isAnswered: false)))
        #expect(waiting.summaryLine.hasSuffix("Robot check showing"))
        #expect(waiting.frameHosts == ["www.google.com"])

        let answered = PayWayPageRead(signals: Self.reviewPage(robot: .init(isVisible: true, kind: "reCAPTCHA", isAnswered: true)))
        #expect(answered.summaryLine.hasSuffix("Robot check answered"))
    }

    // MARK: - Facts and display (no PAN masking)

    @Test func factsAreReadOffTheReviewPage() {
        let facts = PayWayPageRead(signals: Self.reviewPage()).facts
        #expect(facts.amount == "100.00")
        #expect(facts.cardLastFour == "1111")
        #expect(facts.reference == "5551234")
        #expect(facts.receiptNumber == nil)
    }

    @Test func amountsWithSeparatorsCompareAsNumbers() {
        let facts = PayWayPageRead.Facts.extract(from: "Amount $1,250.5")
        #expect(facts.amount == "1250.50")
        #expect(PayWayPageText.amountAppears("1250.50", in: "Total $1,250.50"))
        #expect(!PayWayPageText.amountAppears("100.00", in: "Total $1100.00"))
    }

    /// Product decision: digit runs stay intact; alerts keep full card numbers.
    @Test func longDigitRunsAreLeftIntact() {
        let complaint = "Card number 4111111111111111 is not valid for this merchant"
        #expect(PayWayPageText.maskingLongDigitRuns(complaint) == complaint)

        let read = PayWayPageRead(signals: Self.reviewPage(alerts: [.init(text: complaint, isStrong: true)]))
        #expect(read.alerts.first?.text == complaint)
        #expect(read.complaints.count == 1)
    }

    @Test func boxValuesShowFullContents() {
        let read = PayWayPageRead(signals: Self.detailsForm(filled: true))
        let byKind = Dictionary(uniqueKeysWithValues: read.fields.compactMap { field in
            field.kind.map { ($0, field.maskedValue) }
        })
        #expect(byKind[.cardNumber] == "4111 1111 1111 1111")
        #expect(byKind[.securityCode] == "123")
        #expect(byKind[.expiryMonth] == "07")
        #expect(byKind[.expiryYear] == "28")
        #expect(byKind[.amount] == "100.00")
        #expect(byKind[.reference] == "5551234")
        #expect(byKind[.cardholderName] == "Jane Citizen")
        #expect(read.reportLines.joined(separator: "\n").contains("4111 1111 1111 1111"))
    }

    @Test func boxesAreRecognisedByIdAutofillHintOrLabel() {
        #expect(PayWayFormField.recognise(id: "cvn", name: "", autocomplete: "", label: "") == .securityCode)
        #expect(PayWayFormField.recognise(id: "x1", name: "", autocomplete: "cc-number", label: "") == .cardNumber)
        #expect(PayWayFormField.recognise(id: "x2", name: "", autocomplete: "", label: "Name on card") == .cardholderName)
        #expect(PayWayFormField.recognise(id: "x3", name: "", autocomplete: "", label: "Expiry year") == .expiryYear)
        #expect(PayWayFormField.recognise(id: "email", name: "email", autocomplete: "email", label: "Email") == nil)
    }

    // MARK: - Finding the boxes

    /// The money boxes have no fallbacks at all, by construction.
    @Test func theMoneyBoxesAreStrictAndHaveNoFallbacks() {
        for field in [PayWayFormField.cardNumber, .expiryMonth, .expiryYear, .securityCode, .amount] {
            #expect(field.isStrict)
            #expect(field.fallbacks.isEmpty)
        }
        #expect(!PayWayFormField.reference.isStrict)
        #expect(!PayWayFormField.cardholderName.isStrict)
        #expect(!PayWayFormField.cardholderName.fallbacks.isEmpty)
    }

    @Test func aMovedMoneyBoxStopsTheAttemptAndNamesItself() {
        let stop = PayWayFieldPolicy.failure(for: .cardNumber, how: "missing")
        #expect(stop == "The card number box could not be found where PayWay has always put it (#app #cardNumber).")
        #expect(PayWayFieldPolicy.failure(for: .cardNumber, how: "exact") == nil)
    }

    @Test func aMovedNameBoxFoundByItsLabelIsNotedNotStopped() {
        #expect(PayWayFieldPolicy.failure(for: .cardholderName, how: "fallback:label") == nil)
        #expect(
            PayWayFieldPolicy.note(for: .cardholderName, how: "fallback:label")
                == "The cardholder name box was not where PayWay usually puts it — found it by its label instead."
        )
        #expect(PayWayFieldPolicy.note(for: .cardholderName, how: "exact") == nil)
        #expect(PayWayFieldPolicy.failure(for: .reference, how: "missing") == "The reference box could not be found, even by its label.")
    }

    @Test func aBoxHoldsItsValueWhenTheDigitsMatch() {
        let charge = Self.charge
        #expect(PayWayFieldPolicy.holds(.cardNumber, pageValue: "4111 1111 1111 1111", charge: charge))
        #expect(!PayWayFieldPolicy.holds(.cardNumber, pageValue: "4111 1111 1111 1112", charge: charge))
        #expect(PayWayFieldPolicy.holds(.amount, pageValue: "$100.0", charge: charge))
        #expect(!PayWayFieldPolicy.holds(.amount, pageValue: "10.00", charge: charge))
        #expect(PayWayFieldPolicy.holds(.expiryMonth, pageValue: "7", charge: charge))
        #expect(PayWayFieldPolicy.holds(.expiryYear, pageValue: "2028", charge: charge))
        #expect(PayWayFieldPolicy.holds(.securityCode, pageValue: "123", charge: charge))
        #expect(!PayWayFieldPolicy.holds(.cardholderName, pageValue: "   ", charge: charge))
        #expect(!PayWayFieldPolicy.holds(.reference, pageValue: nil, charge: charge))
    }

    // MARK: - Reading the review page back

    private func check(
        _ signals: PayWayPageSignals,
        requireConfirmEnabled: Bool = true,
        ignoringRobotComplaints: Bool = false
    ) -> PayWayReviewCheck {
        PayWayReviewCheck.compare(
            read: PayWayPageRead(signals: signals),
            text: signals.searchableText,
            charge: Self.charge,
            requireConfirmEnabled: requireConfirmEnabled,
            ignoringRobotComplaints: ignoringRobotComplaints
        )
    }

    @Test func aReviewPageThatMatchesPasses() {
        let result = check(Self.reviewPage())
        #expect(result.passes)
        #expect(result.stopReason == nil)
    }

    @Test func aDifferentAmountStopsTheAttempt() {
        let result = check(Self.reviewPage(amount: "$1,000.00"))
        #expect(!result.passes)
        #expect(result.stopReason?.contains("shows $1000.00 but $100.00 was typed") == true)
        #expect(result.stopReason?.hasSuffix("Nothing was sent.") == true)
    }

    /// A biller that adds a surcharge prints the amount asked for and a total.
    /// The amount asked for is the one that has to be there.
    @Test func aSurchargedTotalBesideTheTypedAmountStillPasses() {
        let result = check(Self.reviewPage(extraText: "Surcharge $1.50\nTotal $101.50"))
        #expect(result.passes)
    }

    @Test func aDifferentReferenceStopsTheAttempt() {
        let result = check(Self.reviewPage(reference: "5559999"))
        #expect(result.mismatches.contains { $0.contains("reference 5559999 but 5551234 was typed") })
    }

    @Test func aDifferentCardStopsTheAttempt() {
        let result = check(Self.reviewPage(lastFour: "4242"))
        #expect(result.mismatches.contains { $0.contains("ending 4242 but the card typed ends 1111") })
    }

    @Test func aDisabledConfirmStopsTheAttemptUnlessACheckIsStillWaiting() {
        let strict = check(Self.reviewPage(confirmEnabled: false))
        #expect(strict.mismatches == ["the Confirm button is disabled"])

        let waiting = check(Self.reviewPage(confirmEnabled: false), requireConfirmEnabled: false)
        #expect(waiting.passes)
        #expect(waiting.notes.count == 1)
    }

    @Test func aComplaintStopsTheAttemptInThePagesOwnWords() {
        let result = check(Self.reviewPage(alerts: [.init(text: "Card number is invalid", isStrong: true)]))
        #expect(result.complaint == "Card number is invalid")
        #expect(result.stopReason == "PayWay would not accept the details on the review page: Card number is invalid. Nothing was sent.")
    }

    /// On a page handed over for its robot check, the check's own wording is
    /// what the person is dealing with, not a reason to stop.
    @Test func aRobotCheckComplaintIsIgnoredOnlyDuringAHandoffForIt() {
        let alert = PayWayPageSignals.Alert(text: "Please complete the security check", isStrong: true)
        #expect(check(Self.reviewPage(alerts: [alert])).complaint != nil)
        #expect(check(Self.reviewPage(alerts: [alert]), ignoringRobotComplaints: true).complaint == nil)

        let other = PayWayPageSignals.Alert(text: "Amount is required", isStrong: true)
        #expect(check(Self.reviewPage(alerts: [alert, other]), ignoringRobotComplaints: true).complaint == "Amount is required")
    }

    @Test func aPageThatIsNotTheReviewCannotBeConfirmed() {
        let result = check(Self.detailsForm(filled: true))
        #expect(result.mismatches.first == "the page is not on the review step (it reads as details form)")
    }

    // MARK: - Records

    /// A record written before captions existed still loads, with its pictures.
    @Test func recordsWithoutCaptionsStillLoad() throws {
        let json = """
        {"id":"r1","cardID":"c1","number":"4111 1111 1111 1111","brand":"Visa","amount":"50.00","reference":"1234567",
         "outcome":"Paid","finishedAt":0,"steps":[],"evidenceNames":["a.jpg","b.jpg"],"trace":[]}
        """
        let record = try JSONDecoder().decode(WayPaymentRecord.self, from: Data(json.utf8))
        #expect(record.evidenceNames == ["a.jpg", "b.jpg"])
        #expect(record.evidenceNotes.isEmpty)
        #expect(record.caption(forEvidenceNamed: "a.jpg") == nil)
    }

    @Test func captionsAndPageReadsSurviveARoundTrip() throws {
        let read = PayWayPageRead(signals: Self.reviewPage())
        let record = WayPaymentRecord(
            cardID: "c1",
            number: "4111 1111 1111 1111",
            brand: "Visa",
            amount: "100.00",
            reference: "5551234",
            outcome: .paid,
            route: .page,
            evidenceNames: ["review.jpg", "result.jpg"],
            evidenceNotes: [
                WayEvidenceNote(name: "review.jpg", caption: PayWayWebSession.reviewCaption, pageRead: read),
                WayEvidenceNote(name: "result.jpg", caption: "The receipt PayWay showed — money moved"),
            ]
        )
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(WayPaymentRecord.self, from: data)
        #expect(decoded.caption(forEvidenceNamed: "review.jpg") == PayWayWebSession.reviewCaption)
        #expect(decoded.pageRead(forEvidenceNamed: "review.jpg")?.step == .review)
        #expect(decoded.pageRead(forEvidenceNamed: "result.jpg") == nil)

        let report = WayReportBuilder.report(for: decoded)
        #expect(report.contains("PICTURES"))
        #expect(report.contains("step: Review page"))
        // Review fixture only had masked page text → last four in facts.
        #expect(report.contains("facts: amount $100.00 · card 1111 · ref 5551234"))
        #expect(report.contains("4111 1111 1111 1111"))
    }
}
