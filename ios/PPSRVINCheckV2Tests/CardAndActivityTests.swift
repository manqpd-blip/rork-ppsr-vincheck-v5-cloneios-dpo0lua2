//
//  Split from PPSRVINCheckV2Tests.swift so the test macros in each
//  suite expand and compile in parallel rather than one file at a time.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

struct PriceTextTests {
    @Test func stripsCurrencyDecorationWithoutLosingTheFigure() {
        #expect(PriceText.sanitize("$1,234.50") == "1234.50")
        #expect(PriceText.sanitize("5.00") == "5.00")
        #expect(PriceText.sanitize("USD 12") == "12")
    }

    @Test func treatsACommaAsADecimalOnlyWhenItCanBeOne() {
        // Two trailing digits and no point: a decimal comma.
        #expect(PriceText.sanitize("12,50") == "12.50")
        // Three trailing digits: a thousands separator.
        #expect(PriceText.sanitize("1,234") == "1234")
    }

    @Test func keepsAtMostTwoDecimalPlaces() {
        #expect(PriceText.sanitize("9.999") == "9.99")
        #expect(PriceText.sanitize("9..5") == "9.5")
    }

    @Test func displayPadsAndGroupsForScanning() {
        #expect(PriceText.display("5") == "5.00")
        #expect(PriceText.display("5.5") == "5.50")
        #expect(PriceText.display("1234.5") == "1,234.50")
        // Nothing in, nothing out — an empty field must stay visibly empty.
        #expect(PriceText.display("").isEmpty)
        #expect(PriceText.display("n/a").isEmpty)
    }
}

// MARK: - Optional per-card details

/// The detail fields are optional, so emptiness has to mean exactly one thing.
struct CardDetailsTests {
    @Test func aBareCardHasNothingToStore() {
        let billing = BillingAddress()
        #expect(billing.isEmpty)
        #expect(!billing.hasDetailFields)
    }

    @Test func aNoteAloneIsStillWorthSaving() {
        var billing = BillingAddress()
        billing.notes = "Kept failing on the third attempt"
        // No structured field is set, so the Details section stays collapsed...
        #expect(!billing.hasDetailFields)
        // ...but the card must not be treated as empty, or the note is discarded.
        #expect(!billing.isEmpty)
    }

    @Test func payPriceAloneCountsAsADetail() {
        var billing = BillingAddress()
        billing.payPrice = "5"
        #expect(billing.hasDetailFields)
        #expect(billing.formattedPayPrice == "5.00")
    }

    @Test func listSubtitlePrefersANameThenABatch() {
        var billing = BillingAddress()
        #expect(billing.listSubtitle.isEmpty)

        billing.baseLabel = "07_25_US_TR_CA(wan)"
        #expect(billing.listSubtitle == "07_25_US_TR_CA(wan)")

        billing.cardholderName = "John Smith"
        #expect(billing.listSubtitle == "John Smith")
    }

    @Test func tidyingTrimsFieldsAndNormalisesThePrice() {
        var billing = BillingAddress()
        billing.cardholderName = "  John Smith "
        billing.payPrice = "$1,234.5"
        billing.notes = "  note  "

        let tidy = billing.tidied()
        #expect(tidy.cardholderName == "John Smith")
        #expect(tidy.payPrice == "1234.5")
        #expect(tidy.notes == "note")
    }

    @Test func everyEditableFieldReadsAndWritesItsOwnValue() {
        // Guards against two fields being wired to the same key path, which would
        // silently overwrite data in the form.
        var billing = BillingAddress()
        for field in CardDetailField.allCases {
            billing[keyPath: field.keyPath] = field.rawValue
        }
        for field in CardDetailField.allCases {
            #expect(billing[keyPath: field.keyPath] == field.rawValue)
        }
    }
}

// MARK: - The run pill

/// The pill has to be honest about the difference between working and parked.
struct RunActivityStateTests {
    private func state(
        completed: Int,
        total: Int,
        phase: RunActivityAttributes.Phase
    ) -> RunActivityAttributes.ContentState {
        RunActivityAttributes.ContentState(
            completed: completed,
            total: total,
            passed: completed,
            dead: 0,
            requeued: 0,
            phase: phase,
            settledAt: phase == .running ? nil : Date()
        )
    }

    @Test func progressIsClampedToTheQueueLength() {
        #expect(state(completed: 0, total: 100, phase: .running).progress == 0)
        #expect(state(completed: 50, total: 100, phase: .running).progress == 0.5)
        #expect(state(completed: 0, total: 0, phase: .running).progress == 0)
    }

    @Test func runningNeverCountsPastTheTotal() {
        // The gap between the last result landing and the run ending must not read
        // "checking 101 of 100".
        #expect(state(completed: 100, total: 100, phase: .running).headline == "Checking 100 of 100")
        #expect(state(completed: 33, total: 100, phase: .running).headline == "Checking 34 of 100")
    }

    @Test func aHandPausedRunAsksToBeResumedInTheApp() {
        let held = state(completed: 34, total: 100, phase: .paused)
        #expect(held.headline == "Paused at 34 of 100")
        // Deliberately different wording from a wound-down run: this one is waiting on
        // the user, not on the app being reopened.
        #expect(held.subheadline == "Resume in the app")
        #expect(held.isHeld)
    }

    @Test func stoppingAdmitsThePaidChecksStillLanding() {
        let stopping = state(completed: 12, total: 100, phase: .stopping)
        #expect(stopping.headline == "Stopping at 12 of 100")
        #expect(stopping.subheadline == "Finishing paid checks")
        // Stopping is not a hold: results are still landing as in-flight checks end.
        #expect(!stopping.isHeld)
    }

    @Test func woundDownSaysSoAndOffersToResume() {
        let parked = state(completed: 34, total: 100, phase: .wounddown)
        #expect(parked.headline == "Paused at 34 of 100")
        #expect(parked.subheadline == "Tap to resume")
        #expect(parked.isHeld)
        // A frozen pill must carry an end point, or its timer keeps ticking.
        #expect(parked.settledAt != nil)
    }

    @Test func deepLinksAreToldApart() throws {
        let run = try #require(RunDeepLink.activeRun)
        let last = try #require(RunDeepLink.lastRun)

        #expect(RunDeepLink.isActiveRun(run))
        #expect(!RunDeepLink.isLastRun(run))

        #expect(RunDeepLink.isLastRun(last))
        #expect(!RunDeepLink.isActiveRun(last))

        // Anything else arriving on the scheme must not be mistaken for either.
        let stray = try #require(URL(string: "ppsr://something-else"))
        #expect(!RunDeepLink.isActiveRun(stray))
        #expect(!RunDeepLink.isLastRun(stray))
    }

    @Test func finishingDistinguishesCompleteFromStoppedShort() {
        #expect(state(completed: 100, total: 100, phase: .finished).headline == "Finished 100 cards")
        #expect(state(completed: 60, total: 100, phase: .finished).headline == "Stopped at 60 of 100")
    }
}

// MARK: - Splitting a card line

/// The one-tap list offers per-cell copying, so a half-understood line has to be
/// refused outright. A cell that silently copies a truncated number would be worse
/// than no columns at all.
struct CardLineSplitTests {
    @Test func splitsTheExportFormatIntoThreeCells() throws {
        // Exactly what `TestCard.pipeFormat` writes.
        let columns = try #require(CardLineParser.columns(in: "4111111111111111|09|27|123"))
        #expect(columns.number == "4111111111111111")
        #expect(columns.expiry == "09/27")
        #expect(columns.code == "123")
    }

    @Test func padsASingleDigitMonthAndKeepsAmexLengths() throws {
        // 15-digit number, 4-digit code, unpadded month: all legitimate.
        let columns = try #require(CardLineParser.columns(in: "378282246310005|1|28|1234"))
        #expect(columns.number == "378282246310005")
        #expect(columns.expiry == "01/28")
        #expect(columns.code == "1234")
    }

    @Test func acceptsAJoinedExpiryAndASlashedOne() throws {
        let joined = try #require(CardLineParser.columns(in: "4111111111111111|0927|123"))
        #expect(joined.expiry == "09/27")

        let slashed = try #require(CardLineParser.columns(in: "4111111111111111 09/27 123"))
        #expect(slashed.expiry == "09/27")
        #expect(slashed.number == "4111111111111111")
    }

    @Test func refusesAnythingItCannotFullyAccountFor() {
        // Number too long to be a card number.
        #expect(CardLineParser.columns(in: "41111111111111111111|09|27|123") == nil)
        // No security code, so a third cell would have to be invented.
        #expect(CardLineParser.columns(in: "4111111111111111|09|27") == nil)
        // Impossible month.
        #expect(CardLineParser.columns(in: "4111111111111111|13|27|123") == nil)
        // Two-digit code.
        #expect(CardLineParser.columns(in: "4111111111111111|09|27|12") == nil)
        // A name in the line means this is not a card line at all.
        #expect(CardLineParser.columns(in: "4111111111111111|09|27|123|John") == nil)
    }

    /// A line that cannot be split still has to be usable as a whole line.
    @Test func anUnsplittableLineKeepsItsTextIntact() {
        let odd = CardLine(id: "a", text: "4111111111111111|09", brand: .visa, lastPassedAt: nil)
        #expect(!odd.isSplittable)
        #expect(odd.text == "4111111111111111|09")
    }

    // MARK: Nothing is hidden any more

    /// The published line is the whole card, on every surface.
    ///
    /// This test replaces three that asserted the opposite. Kept as a test rather
    /// than simply deleted because what is being guarded here is the *absence* of
    /// masking, and an absence is exactly the kind of thing that creeps back.
    @Test func aPublishedLineCarriesTheWholeCard() {
        #expect(CardLineParser.line("4111111111111111|09|27|123") == "4111111111111111|09|27|123")
        // A single-digit month is padded, and Amex keeps its four-digit code.
        #expect(CardLineParser.line("378282246310005|1|28|1234") == "378282246310005|01|28|1234")
    }

    @Test func aPublishedLineCarriesNoMaskCharacters() {
        let line = CardLineParser.line("4111111111111111|09|27|123")
        #expect(!line.contains("\u{2022}"))
        #expect(!line.contains("\u{00B7}"))
        #expect(!line.contains("*"))
        #expect(line.filter(\.isNumber) == "411111111111111109271" + "23")
    }

    /// A line the parser cannot read is still never published — the one rule that
    /// survived, and it was never about privacy: half-parsed text reads as a bug.
    @Test func aLineTheParserRefusesIsNeverPublished() {
        #expect(CardLineParser.line("4111111111111111|09").isEmpty)
        #expect(CardLineParser.line("4111111111111111|09|27|123|John").isEmpty)
        #expect(CardLineParser.line("").isEmpty)
    }
}

// The one-tap list suite lives in OneTapAndStandbyTests.swift. A stray section
// header was left behind here with no declaration under it, which stopped the
// whole test target from parsing — so every check in the bundle was absent
// rather than passing.

