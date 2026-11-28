//
//  Pins down the BoatFacts complete-form gate: the same page is redisplayed
//  whether the bank declined or the submission was refused for boxes it never
//  received, so a verdict is only believed over a form whose every filled box
//  still reads back filled.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

struct BoatFactsCompleteFormGateTests {
    private func standardChecks(
        email: FieldCheck = .verified,
        cardNumber: FieldCheck = .verified,
        expMonth: FieldCheck = .verified,
        expYear: FieldCheck = .verified,
        cvv: FieldCheck = .verified
    ) -> [FormField: FieldCheck] {
        [
            .email: email,
            .cardNumber: cardNumber,
            .expMonth: expMonth,
            .expYear: expYear,
            .cvv: cvv,
        ]
    }

    /// What the press was supposed to send: the five standard boxes plus the
    /// page's own details block.
    private let intendedStandard: [FormField: String] = [
        .email: "someone@example.com",
        .cardNumber: "4200000000000000",
        .expMonth: "12",
        .expYear: "29",
        .cvv: "123",
    ]
    private let intendedExtras: [(id: String, label: String)] = [
        (id: "Name", label: "first name"),
        (id: "PostCode", label: "postcode"),
        (id: "CardType", label: "card type"),
        (id: "NameOnCard", label: "name on card"),
        (id: "AcceptsTerms", label: "terms agreement"),
    ]

    // MARK: - A fully filled form lets the wording stand

    /// Every box verified and every detail verified: nothing holds against the
    /// verdict, so a decline wording over this form is the bank's word.
    @Test func aFullyFilledFormHoldsNothingAgainstTheVerdict() {
        let problems = BoatFactsRunner.completeFormProblems(
            standard: standardChecks(),
            extras: Dictionary(
                uniqueKeysWithValues: intendedExtras.map { ($0.id, FieldCheck.verified) }
            ),
            intendedStandard: intendedStandard,
            intendedExtras: intendedExtras
        )
        #expect(problems.isEmpty)
    }

    // MARK: - A partially filled form is a refused submission

    /// A card number that never made it onto the page is the exact shape the
    /// gate exists for: the submission could not have been charged, so a
    /// decline wording over it is the page repeating itself.
    @Test func anUnfilledCardNumberHoldsAgainstTheVerdict() {
        let problems = BoatFactsRunner.completeFormProblems(
            standard: standardChecks(cardNumber: .missing),
            extras: Dictionary(
                uniqueKeysWithValues: intendedExtras.map { ($0.id, FieldCheck.verified) }
            ),
            intendedStandard: intendedStandard,
            intendedExtras: intendedExtras
        )
        #expect(problems == ["Card Number"])
    }

    /// A cleared or changed value counts just as hard as an empty one, and so
    /// does a box the page disabled.
    @Test func aMismatchedOrDisabledBoxHoldsAgainstTheVerdict() {
        let mismatched = BoatFactsRunner.completeFormProblems(
            standard: standardChecks(cvv: .mismatch),
            extras: Dictionary(
                uniqueKeysWithValues: intendedExtras.map { ($0.id, FieldCheck.verified) }
            ),
            intendedStandard: intendedStandard,
            intendedExtras: intendedExtras
        )
        #expect(mismatched == ["CVV"])

        let disabled = BoatFactsRunner.completeFormProblems(
            standard: standardChecks(email: .disabled),
            extras: Dictionary(
                uniqueKeysWithValues: intendedExtras.map { ($0.id, FieldCheck.verified) }
            ),
            intendedStandard: intendedStandard,
            intendedExtras: intendedExtras
        )
        #expect(disabled == ["Email"])
    }

    /// The page's own details block counts with the standard boxes: the
    /// page's validators refuse a form missing any of them, so an unchecked
    /// terms box is a refused submission, not a decline.
    @Test func aMissingDetailFieldHoldsAgainstTheVerdict() {
        var extraChecks = Dictionary(
            uniqueKeysWithValues: intendedExtras.map { ($0.id, FieldCheck.verified) }
        )
        extraChecks["AcceptsTerms"] = .missing
        let problems = BoatFactsRunner.completeFormProblems(
            standard: standardChecks(),
            extras: extraChecks,
            intendedStandard: intendedStandard,
            intendedExtras: intendedExtras
        )
        #expect(problems == ["terms agreement"])
    }

    /// Several holes at once are all named, standard and details alike.
    @Test func everyUnfilledBoxIsNamed() {
        let problems = BoatFactsRunner.completeFormProblems(
            standard: standardChecks(cardNumber: .missing, expMonth: .missing),
            extras: [
                "Name": .verified,
                "PostCode": .missing,
                "CardType": .verified,
                "NameOnCard": .verified,
                "AcceptsTerms": .verified,
            ],
            intendedStandard: intendedStandard,
            intendedExtras: intendedExtras
        )
        #expect(Set(problems) == Set(["Card Number", "Exp Month", "postcode"]))
    }

    // MARK: - Boxes never sent are not the attempt's holes

    /// Only fields the attempt actually filled are judged: the optional hull
    /// box (often absent from the page) and any field with no intended value
    /// can never hold against a verdict.
    @Test func aBoxNeverFilledNeverHoldsAgainstTheVerdict() {
        let problems = BoatFactsRunner.completeFormProblems(
            standard: [
                .email: .missing,
                .cardNumber: .missing,
                .expMonth: .missing,
                .expYear: .missing,
                .cvv: .missing,
                .vin: .missing,
            ],
            extras: [:],
            intendedStandard: [.email: "someone@example.com"],
            intendedExtras: []
        )
        #expect(problems.isEmpty, "only the email was intended; the rest of the page is not this attempt's business")
    }
}
