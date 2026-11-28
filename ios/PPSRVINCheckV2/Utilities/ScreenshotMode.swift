#if DEBUG && targetEnvironment(simulator)
import Foundation
import SwiftUI

enum ScreenshotMode {
    static var isAppStoreScenario: Bool {
        UserDefaults.standard.string(forKey: "RORK_SCREENSHOT_SCENARIO") == "app-store"
    }

    static var target: String? {
        guard isAppStoreScenario else { return nil }
        return UserDefaults.standard.string(forKey: "RORK_SCREENSHOT_TARGET")
    }

    static let detailCardID = "screenshot-card-bin-compat"

    static var initialTab: AppTab? {
        guard let target else { return isAppStoreScenario ? .dashboard : nil }
        switch target {
        case "saved-cards", "card-detail":
            return .savedCards
        case "working-cards", "verify-cards":
            return .workingCards
        case "dashboard":
            return .dashboard
        default:
            return .dashboard
        }
    }

    static var initialCardRoute: CardRoute? {
        guard target == "card-detail" else { return nil }
        return CardRoute(detailCardID)
    }

    static var initialWorkingSegment: WorkingSegment? {
        guard target == "verify-cards" else { return nil }
        return .verify
    }

    @ViewBuilder
    static func targetMarker(_ name: String) -> some View {
        if target == name {
            Color.clear
                .frame(width: 2, height: 2)
                .accessibilityElement()
                .accessibilityLabel("rork.screenshot.target.\(name)")
        }
    }

    private static let baseDate = Date(timeIntervalSinceReferenceDate: 785_000_000)

    static func makeCards() -> [TestCard] {
        BINCompatibilityStore.shared.seedInMemoryForScreenshot(
            ppsr: ["524188", "541275"],
            boatFacts: ["524188"]
        )

        // Card 1: On-fire prestige + Mastercard + Azerbaijan + Credit · Platinum + Register Conflict + Stored + 2 PayWay badges
        let fireCard = TestCard(
            number: "5105934822918840",
            expiryMonth: "11",
            expiryYear: "29",
            cvv: "482"
        )
        fireCard.overrideId("screenshot-card-fire")
        fireCard.overrideAddedAt(baseDate.addingTimeInterval(-3600))
        fireCard.status = .working
        fireCard.binData = BINDetails(
            bin: "510593",
            scheme: "mastercard",
            type: "credit",
            category: "platinum",
            issuer: "Kapital Bank OJSC",
            country: "Azerbaijan",
            countryCode: "AZ",
            currency: "AZN",
            isLoaded: true,
            sources: ["binlist", "handyapi"],
            respondents: 2
        )
        fireCard.testResults = [
            CardTestResult(success: true, vin: "6FPAAAJGSW8R12041", duration: 14.2, timestamp: baseDate.addingTimeInterval(-300)),
            CardTestResult(success: true, vin: "JM0BN547810294411", duration: 15.1, timestamp: baseDate.addingTimeInterval(-900)),
            CardTestResult(success: true, vin: "WBA8E9G54GNU44812", duration: 13.8, timestamp: baseDate.addingTimeInterval(-1800)),
        ]
        let pay1 = CardPaymentBadge(outcome: .paid, amount: "120.00", reference: "7841920", at: baseDate.addingTimeInterval(-200))
        let pay2 = CardPaymentBadge(outcome: .paid, amount: "100.00", reference: "7841104", at: baseDate.addingTimeInterval(-1200))
        fireCard.paymentBadge = pay1
        fireCard.paymentHistory = [pay1, pay2]
        fireCard.boatFactsHistory = [
            CardPaymentBadge(outcome: .declined, amount: "15.00", reference: "BF90214", at: baseDate.addingTimeInterval(-150)),
        ]
        fireCard.tokenisation = TokenisationRecord(
            cardID: fireCard.id,
            number: fireCard.displayNumber,
            brand: fireCard.brand.rawValue,
            formattedExpiry: fireCard.formattedExpiry,
            externalID: "EXT-904812",
            timestamp: baseDate.addingTimeInterval(-250),
            outcome: .tokenised,
            authorizationCode: "094812",
            accountCode: "ACC-904812",
            checkedAt: baseDate.addingTimeInterval(-250),
            cvv: fireCard.cvv
        )

        // Card 2: Diamond prestige + BIN · No PPSR / BoatFacts + long issuer & country (also opened in card-detail target)
        let diamondCard = TestCard(
            number: "5241887264103925",
            expiryMonth: "08",
            expiryYear: "28",
            cvv: "917"
        )
        diamondCard.overrideId(detailCardID)
        diamondCard.overrideAddedAt(baseDate.addingTimeInterval(-7200))
        diamondCard.status = .working
        diamondCard.binData = BINDetails(
            bin: "524188",
            scheme: "mastercard",
            type: "debit",
            category: "world elite",
            issuer: "International Bank of Azerbaijan",
            country: "United Kingdom",
            countryCode: "GB",
            currency: "GBP",
            isLoaded: true,
            sources: ["binlist", "handyapi"],
            respondents: 2
        )
        diamondCard.testResults = [
            CardTestResult(success: true, vin: "JHMGD18507S204991", duration: 12.6, timestamp: baseDate.addingTimeInterval(-600)),
            CardTestResult(success: true, vin: "MNTBAAB17A0019283", duration: 13.4, timestamp: baseDate.addingTimeInterval(-2400)),
        ]
        let diamondPay = CardPaymentBadge(outcome: .paid, amount: "120.00", reference: "7839501", at: baseDate.addingTimeInterval(-500))
        diamondCard.paymentBadge = diamondPay
        diamondCard.paymentHistory = [diamondPay]
        diamondCard.boatFactsHistory = [
            CardPaymentBadge(outcome: .paid, amount: "15.00", reference: "BF88410", at: baseDate.addingTimeInterval(-400)),
        ]
        diamondCard.tokenisation = TokenisationRecord(
            cardID: diamondCard.id,
            number: diamondCard.displayNumber,
            brand: diamondCard.brand.rawValue,
            formattedExpiry: diamondCard.formattedExpiry,
            externalID: "EXT-661204",
            timestamp: baseDate.addingTimeInterval(-450),
            outcome: .tokenised,
            authorizationCode: "661204",
            accountCode: "ACC-661204",
            checkedAt: baseDate.addingTimeInterval(-450),
            cvv: diamondCard.cvv
        )

        // Card 3: Standard Working Visa card
        let visaCard = TestCard(
            number: "4532719038462109",
            expiryMonth: "05",
            expiryYear: "30",
            cvv: "604"
        )
        visaCard.overrideId("screenshot-card-visa")
        visaCard.overrideAddedAt(baseDate.addingTimeInterval(-10_800))
        visaCard.status = .working
        visaCard.binData = BINDetails(
            bin: "453271",
            scheme: "visa",
            type: "credit",
            category: "signature",
            issuer: "Commonwealth Bank of Australia",
            country: "Australia",
            countryCode: "AU",
            currency: "AUD",
            isLoaded: true,
            sources: ["binlist"],
            respondents: 1
        )
        visaCard.testResults = [
            CardTestResult(success: true, vin: "6T1BF3EK4AU109384", duration: 11.9, timestamp: baseDate.addingTimeInterval(-1100)),
        ]
        let visaPay = CardPaymentBadge(outcome: .paid, amount: "50.00", reference: "7835019", at: baseDate.addingTimeInterval(-1050))
        visaCard.paymentBadge = visaPay
        visaCard.paymentHistory = [visaPay]

        // Card 4: Needs PayWay Verify (PPSR failed + Tokenised + BIN · No PPSR)
        let verifyCard1 = TestCard(
            number: "5412759301846621",
            expiryMonth: "09",
            expiryYear: "28",
            cvv: "331"
        )
        verifyCard1.overrideId("screenshot-card-verify-1")
        verifyCard1.overrideAddedAt(baseDate.addingTimeInterval(-14_400))
        verifyCard1.status = .dead
        verifyCard1.needsPayWayVerify = true
        verifyCard1.binData = BINDetails(
            bin: "541275",
            scheme: "mastercard",
            type: "credit",
            category: "business",
            issuer: "PASHA Bank OJSC",
            country: "Azerbaijan",
            countryCode: "AZ",
            currency: "AZN",
            isLoaded: true,
            sources: ["binlist"],
            respondents: 1
        )
        verifyCard1.testResults = [
            CardTestResult(
                success: false,
                vin: "WAUZZZ8V4GA091823",
                duration: 16.4,
                errorMessage: "Payment declined by register gateway",
                timestamp: baseDate.addingTimeInterval(-1500)
            ),
        ]
        verifyCard1.tokenisation = TokenisationRecord(
            cardID: verifyCard1.id,
            number: verifyCard1.displayNumber,
            brand: verifyCard1.brand.rawValue,
            formattedExpiry: verifyCard1.formattedExpiry,
            externalID: "EXT-774209",
            timestamp: baseDate.addingTimeInterval(-1480),
            outcome: .tokenised,
            authorizationCode: "774209",
            accountCode: "TOK-774209",
            checkedAt: baseDate.addingTimeInterval(-1480),
            cvv: verifyCard1.cvv
        )

        // Card 5: Needs PayWay Verify (BoatFacts declined + Tokenised + prior declined $20 PayWay)
        let verifyCard2 = TestCard(
            number: "4916284099125038",
            expiryMonth: "12",
            expiryYear: "29",
            cvv: "715"
        )
        verifyCard2.overrideId("screenshot-card-verify-2")
        verifyCard2.overrideAddedAt(baseDate.addingTimeInterval(-18_000))
        verifyCard2.status = .dead
        verifyCard2.needsPayWayVerify = true
        verifyCard2.binData = BINDetails(
            bin: "491628",
            scheme: "visa",
            type: "debit",
            category: "platinum",
            issuer: "National Australia Bank",
            country: "Australia",
            countryCode: "AU",
            currency: "AUD",
            isLoaded: true,
            sources: ["binlist"],
            respondents: 1
        )
        verifyCard2.boatFactsHistory = [
            CardPaymentBadge(outcome: .declined, amount: "15.00", reference: "BF77102", at: baseDate.addingTimeInterval(-2000)),
        ]
        let verifyDecline = CardPaymentBadge(outcome: .declined, amount: "20.00", reference: "7829104", at: baseDate.addingTimeInterval(-1900))
        verifyCard2.paymentBadge = verifyDecline
        verifyCard2.paymentHistory = [verifyDecline]
        verifyCard2.tokenisation = TokenisationRecord(
            cardID: verifyCard2.id,
            number: verifyCard2.displayNumber,
            brand: verifyCard2.brand.rawValue,
            formattedExpiry: verifyCard2.formattedExpiry,
            externalID: "EXT-551084",
            timestamp: baseDate.addingTimeInterval(-1950),
            outcome: .tokenised,
            authorizationCode: "551084",
            accountCode: "TOK-551084",
            checkedAt: baseDate.addingTimeInterval(-1950),
            cvv: verifyCard2.cvv
        )

        // Card 6: Untested Amex in Queue
        let queueCard = TestCard(
            number: "378282246310005",
            expiryMonth: "04",
            expiryYear: "29",
            cvv: "8412"
        )
        queueCard.overrideId("screenshot-card-queue")
        queueCard.overrideAddedAt(baseDate.addingTimeInterval(-21_600))
        queueCard.status = .untested
        queueCard.binData = BINDetails(
            bin: "378282",
            scheme: "amex",
            type: "credit",
            category: "platinum",
            issuer: "American Express Australia",
            country: "Australia",
            countryCode: "AU",
            currency: "AUD",
            isLoaded: true,
            sources: ["binlist"],
            respondents: 1
        )

        return [fireCard, diamondCard, visaCard, verifyCard1, verifyCard2, queueCard]
    }

    static func makeWayPaymentRecords() -> [WayPaymentRecord] {
        [
            WayPaymentRecord(
                cardID: detailCardID,
                number: "5241 8872 6410 3925",
                brand: "Mastercard",
                amount: "120.00",
                reference: "7839501",
                cardholderName: "A Mamedov",
                outcome: .paid,
                detail: "Receipt #RW-994812 approved",
                route: .direct,
                milliseconds: 2410
            ),
            WayPaymentRecord(
                cardID: "screenshot-card-fire",
                number: "5105 9348 2291 8840",
                brand: "Mastercard",
                amount: "120.00",
                reference: "7841920",
                cardholderName: "E Aliyev",
                outcome: .paid,
                detail: "Receipt #RW-995104 approved",
                route: .direct,
                milliseconds: 2180
            ),
        ]
    }
}
#endif
