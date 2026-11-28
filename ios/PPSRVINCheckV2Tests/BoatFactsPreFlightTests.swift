//
//  Pins down the BoatFacts pre-flight: the payment page re-checks every one
//  of its rules server-side and answers a POST it does not like with a bare
//  redirect back to a fresh, empty form — no wording, no error message. So
//  the app checks the page's own rules itself before pressing, and never
//  sends a submission the server has already refused in advance.
//
//  The live rules (verified November 2026): 15–16 digit card numbers, a
//  security code whose length must match the card type (4 for American
//  Express, 3 for anything else), and an unexpired card.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

struct BoatFactsPreFlightTests {
    private func problems(
        cardNumber: String = "4111111111111111",
        cvv: String = "123",
        cardType: String = "Visa",
        expiryMonth: Int = 12,
        expiryYear: Int = 2099,
        on referenceDate: Date = Date()
    ) -> [String] {
        BoatFactsRunner.preFlightProblems(
            cardNumber: cardNumber,
            cvv: cvv,
            cardType: cardType,
            expiryMonth: expiryMonth,
            expiryYear: expiryYear,
            on: referenceDate
        )
    }

    // MARK: - Shapely details press

    @Test func shapelyVisaDetailsHoldNothing() {
        #expect(problems().isEmpty)
    }

    /// American Express: 15-digit number and a 4-digit code is the shapely
    /// shape, not a violation.
    @Test func shapelyAmexDetailsHoldNothing() {
        #expect(
            problems(
                cardNumber: "378282246310005",
                cvv: "1234",
                cardType: "AmericanExpress"
            ).isEmpty
        )
    }

    /// A MasterCard with a 3-digit code presses.
    @Test func shapelyMastercardDetailsHoldNothing() {
        #expect(problems(cardType: "MasterCard").isEmpty)
    }

    // MARK: - The rules the server enforces with the silent wipe

    /// A code whose length does not match the card type is the classic
    /// silent-refusal shape: the page never says why, it just wipes the form.
    @Test func aFourDigitCodeOnVisaIsNamed() {
        let named = problems(cvv: "1234", cardType: "Visa")
        #expect(named.count == 1)
        #expect(named[0].contains("3-digit"))
        #expect(named[0].contains("Visa"))
    }

    @Test func aThreeDigitCodeOnAmexIsNamed() {
        let named = problems(
            cardNumber: "378282246310005",
            cvv: "123",
            cardType: "AmericanExpress"
        )
        #expect(named.count == 1)
        #expect(named[0].contains("4-digit"))
        #expect(named[0].contains("AmericanExpress"))
    }

    /// An expired card is refused by the page before the gateway ever sees it.
    @Test func anExpiredCardIsNamed() {
        // A fixed "now" keeps the test honest forever: 15 June 2026.
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 6
        parts.day = 15
        parts.hour = 12
        let june2026 = Calendar(identifier: .gregorian).date(from: parts) ?? Date()
        let named = problems(expiryMonth: 5, expiryYear: 2026, on: june2026)
        #expect(named.count == 1)
        #expect(named[0].contains("expired"))
    }

    /// The expiry month itself still counts as valid — the card is good to
    /// the end of its month.
    @Test func aCardInItsFinalMonthIsNotExpired() {
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 6
        parts.day = 30
        parts.hour = 23
        let june2026 = Calendar(identifier: .gregorian).date(from: parts) ?? Date()
        #expect(problems(expiryMonth: 6, expiryYear: 2026, on: june2026).isEmpty)
    }

    /// A 14-digit card passes the form's boxes but not the page's own rule —
    /// exactly the shape that used to come back as a wiped form.
    @Test func aFourteenDigitNumberIsNamed() {
        let named = problems(cardNumber: "41111111111111")
        #expect(named.count == 1)
        #expect(named[0].contains("15–16 digit"))
    }

    /// Several broken rules at once are all named, so one run's log explains
    /// the whole refusal instead of one rule's.
    @Test func multipleBrokenRulesAreAllNamed() {
        let named = problems(
            cardNumber: "411111",
            cvv: "12345",
            expiryMonth: 1,
            expiryYear: 2020,
            on: Date()
        )
        #expect(named.count == 3)
    }

    /// Spaces and dashes in the stored card number do not count against the
    /// digit rule — the page only ever sees the digits.
    @Test func spacedCardNumbersCountDigitsOnly() {
        #expect(problems(cardNumber: "4111 1111 1111 1111").isEmpty)
    }
}
