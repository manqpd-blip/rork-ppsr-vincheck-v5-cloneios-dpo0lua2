import Foundation
import Testing
@testable import PPSRVINCheckV2

/// The classification, verification, submit-safety, pacing and telemetry rules
/// the rebuilt engine routes on. All pure logic — no WebKit anywhere — so every
/// page the engine can meet is exercised directly.
struct AttemptReliabilityTests {
    // MARK: - Page classification

    private func signals(
        status: Int? = 200,
        title: String = "CarCheck",
        text: String = "",
        host: String = "transact.ppsr.gov.au",
        fields: Int = 0,
        statements: [String] = []
    ) -> PageSignals {
        PageSignals(
            statusCode: status,
            title: title,
            visibleText: text,
            host: host,
            expectedHost: "transact.ppsr.gov.au",
            fieldCount: fields,
            outcomeStatements: statements
        )
    }

    @Test func aFullFormClassifiesAsFormPage() {
        let classification = PageClassifier.classify(signals(fields: 6))
        #expect(classification.category == .formPage)
    }

    @Test func aPartialFormIsStillAFormPage() {
        // A partially rendered form is a form in progress, not a failure.
        let classification = PageClassifier.classify(signals(fields: 3))
        #expect(classification.category == .formPage)
    }

    @Test func aMaintenancePageIsNamedForWhatItIs() {
        let classification = PageClassifier.classify(
            signals(text: "Scheduled maintenance is under way. Please try again later.")
        )
        #expect(classification.category == .maintenance)
    }

    @Test func aChallengePageIsNamedForWhatItIs() {
        let classification = PageClassifier.classify(
            signals(text: "Verify you are human by completing the captcha.")
        )
        #expect(classification.category == .challengeRequired)
    }

    @Test func aConsentPageIsNamedForWhatItIs() {
        let classification = PageClassifier.classify(
            signals(text: "Cookie consent: accept all cookies to continue.")
        )
        #expect(classification.category == .consentRequired)
    }

    @Test func aForbiddenPageIsNamedForWhatItIs() {
        #expect(PageClassifier.classify(signals(status: 403)).category == .forbiddenAccess)
        #expect(
            PageClassifier.classify(signals(text: "Access to this page has been blocked.")).category
                == .forbiddenAccess
        )
    }

    @Test func aRateLimitPageIsNamedForWhatItIs() {
        #expect(PageClassifier.classify(signals(status: 429)).category == .rateLimited)
        #expect(
            PageClassifier.classify(signals(text: "Too many requests — slow down.")).category
                == .rateLimited
        )
    }

    @Test func serverErrorsAreDistinguishedFromConnectionFailures() {
        #expect(PageClassifier.classify(signals(status: 503)).category == .maintenance)
        #expect(PageClassifier.classify(signals(status: 500)).category == .serverError)
        #expect(PageClassifier.classify(signals(status: 502)).category == .serverError)
    }

    @Test func aRedirectOffSiteIsRecordedAsRequiringUserAction() {
        let classification = PageClassifier.classify(
            signals(host: "portal.example-bank.com", fields: 0)
        )
        #expect(classification.category == .redirectBlocked)
    }

    @Test func aRedirectToTheSameSiteIsNotBlocked() {
        let classification = PageClassifier.classify(
            signals(host: "transact.ppsr.gov.au", fields: 6)
        )
        #expect(classification.category == .formPage)
    }

    @Test func resultWordingSettlesTheVerdict() {
        #expect(
            PageClassifier.classify(
                signals(statements: ["Vehicle searched — no debt found against this VIN."])
            ).category == .resultPass
        )
        #expect(
            PageClassifier.classify(
                signals(statements: ["Your payment was declined by your financial institution."])
            ).category == .resultFail
        )
    }

    /// The bug this replaced: any page mentioning the word anywhere in its text
    /// was a settled fail, so a footer or a bank name killed a good card.
    @Test func wordingInThePageBodyAloneNeverSettlesAVerdict() {
        let mention = "Payments are processed by your financial institution. Vehicle searched records are kept for 7 years."
        let classification = PageClassifier.classify(signals(text: mention, fields: 6))
        #expect(classification.category == .formPage)
    }

    @Test func aFailStatementOutranksAPassStatementOnTheSamePage() {
        let classification = PageClassifier.classify(
            signals(statements: ["Vehicle searched", "Payment declined"])
        )
        #expect(classification.category == .resultFail)
    }

    @Test func aLoadedPageWithNoFieldsAndTextIsAChangedForm() {
        let classification = PageClassifier.classify(
            signals(text: "Welcome to the new portal", fields: 0)
        )
        #expect(classification.category == .changedForm)
    }

    @Test func anEmptyPageIsUnknownUntilItRenders() {
        #expect(PageClassifier.classify(signals(fields: 0)).category == .unknown)
    }

    @Test func blockingCategoriesStopPageLoadRetries() {
        #expect(ResponseCategory.maintenance.stopsPageLoadRetries)
        #expect(ResponseCategory.challengeRequired.stopsPageLoadRetries)
        #expect(ResponseCategory.rateLimited.stopsPageLoadRetries)
        #expect(ResponseCategory.forbiddenAccess.stopsPageLoadRetries)
        #expect(!ResponseCategory.formPage.stopsPageLoadRetries)
        #expect(!ResponseCategory.resultPass.stopsPageLoadRetries)
        #expect(!ResponseCategory.unknown.stopsPageLoadRetries)
    }

    // MARK: - Form readiness

    @Test func readinessTreatsABlockingPageAsTheEndOfTheWait() {
        #expect(
            FormReadinessPolicy.state(found: 0, category: .maintenance, hasTimeLeft: true)
                == .blocked(category: .maintenance)
        )
        #expect(
            FormReadinessPolicy.state(found: 2, category: .challengeRequired, hasTimeLeft: true)
                == .blocked(category: .challengeRequired)
        )
    }

    @Test func readinessKeepsWatchingPartialFormsWithBudgetLeft() {
        #expect(
            FormReadinessPolicy.state(found: 4, category: .formPage, hasTimeLeft: true)
                == .waiting(found: 4)
        )
        #expect(
            FormReadinessPolicy.state(found: 0, category: .unknown, hasTimeLeft: true)
                == .waiting(found: 0)
        )
    }

    @Test func readinessDeclaresReadyOnlyAtSixFields() {
        #expect(
            FormReadinessPolicy.state(found: 6, category: .formPage, hasTimeLeft: true) == .ready
        )
        #expect(
            FormReadinessPolicy.state(found: 6, category: .formPage, hasTimeLeft: false) == .ready
        )
    }

    @Test func readinessTimesOutWithTheCountItReached() {
        #expect(
            FormReadinessPolicy.state(found: 5, category: .formPage, hasTimeLeft: false)
                == .timedOut(found: 5)
        )
    }

    // MARK: - Early give-up on a rendered page with no form

    @Test func readinessGivesUpOnAPageThatRenderedWithoutFieldsAndHeldStill() {
        #expect(
            FormReadinessPolicy.state(
                found: 0,
                category: .changedForm,
                hasTimeLeft: true,
                emptyRenderedFor: FormReadinessPolicy.emptyPageGrace
            ) == .gaveUpEmpty(heldFor: FormReadinessPolicy.emptyPageGrace)
        )
    }

    @Test func readinessKeepsWaitingUntilTheGracePeriodIsFullyServed() {
        #expect(
            FormReadinessPolicy.state(
                found: 0,
                category: .changedForm,
                hasTimeLeft: true,
                emptyRenderedFor: FormReadinessPolicy.emptyPageGrace - 0.5
            ) == .waiting(found: 0)
        )
    }

    /// A half-drawn form does finish rendering, so it must keep its budget.
    @Test func readinessNeverGivesUpEarlyOnAPartialForm() {
        #expect(
            FormReadinessPolicy.state(
                found: 3,
                category: .changedForm,
                hasTimeLeft: true,
                emptyRenderedFor: 30
            ) == .waiting(found: 3)
        )
    }

    /// A blank page may simply not have drawn yet.
    @Test func readinessNeverGivesUpEarlyOnAStillBlankPage() {
        #expect(
            FormReadinessPolicy.state(
                found: 0,
                category: .unknown,
                hasTimeLeft: true,
                emptyRenderedFor: 30
            ) == .waiting(found: 0)
        )
    }

    /// The early give-up must never outrank a page that is genuinely ready.
    @Test func readinessStillPrefersReadyAndBlockedOverTheEarlyGiveUp() {
        #expect(
            FormReadinessPolicy.state(
                found: 6,
                category: .changedForm,
                hasTimeLeft: true,
                emptyRenderedFor: 60
            ) == .ready
        )
        #expect(
            FormReadinessPolicy.state(
                found: 0,
                category: .maintenance,
                hasTimeLeft: true,
                emptyRenderedFor: 60
            ) == .blocked(category: .maintenance)
        )
    }

    // MARK: - The watch that measures "held still"

    @Test func emptyPageWatchAccumulatesWhileTheTextIsUnchanged() {
        var watch = EmptyPageWatch()
        let start = Date()
        #expect(
            watch.note(found: 0, category: .changedForm, pageText: "Service notice", now: start) == 0
        )
        #expect(
            watch.note(
                found: 0,
                category: .changedForm,
                pageText: "Service notice",
                now: start.addingTimeInterval(6)
            ) == 6
        )
    }

    /// Text that is still moving means scripts are still running.
    @Test func emptyPageWatchRestartsWhenThePageTextChanges() {
        var watch = EmptyPageWatch()
        let start = Date()
        _ = watch.note(found: 0, category: .changedForm, pageText: "Loading", now: start)
        #expect(
            watch.note(
                found: 0,
                category: .changedForm,
                pageText: "Still loading",
                now: start.addingTimeInterval(5)
            ) == 0
        )
    }

    @Test func emptyPageWatchReportsNothingOnceFieldsAppear() {
        var watch = EmptyPageWatch()
        let start = Date()
        _ = watch.note(found: 0, category: .changedForm, pageText: "Service notice", now: start)
        #expect(
            watch.note(
                found: 6,
                category: .formPage,
                pageText: "",
                now: start.addingTimeInterval(1)
            ) == nil
        )
    }

    // MARK: - Value verification

    @Test func groupedDigitsStillMatchTheNumberSent() {
        #expect(
            FieldValueVerifier.matches(pageValue: "4242 4242 4242 4242", intended: "4242424242424242", kind: .digits)
        )
        #expect(
            FieldValueVerifier.matches(pageValue: "4242-4242-4242-4242", intended: "4242424242424242", kind: .digits)
        )
    }

    @Test func aDifferentNumberNeverMatches() {
        #expect(
            !FieldValueVerifier.matches(pageValue: "4242 4242 4242 4243", intended: "4242424242424242", kind: .digits)
        )
    }

    @Test func expiryFormattingIsForgivenButValueIsNot() {
        #expect(FieldValueVerifier.matches(pageValue: "09", intended: "9", kind: .expiry))
        #expect(FieldValueVerifier.matches(pageValue: "9", intended: "09", kind: .expiry))
        #expect(FieldValueVerifier.matches(pageValue: "2029", intended: "29", kind: .expiry))
        #expect(!FieldValueVerifier.matches(pageValue: "12", intended: "09", kind: .expiry))
    }

    @Test func vinAndEmailCompareCaseInsensitively() {
        #expect(
            FieldValueVerifier.matches(pageValue: "1hdbt41j0tn123456", intended: "1HDBT41J0TN123456", kind: .vin)
        )
        #expect(
            FieldValueVerifier.matches(pageValue: "Someone@Example.com ", intended: "someone@example.com", kind: .email)
        )
    }

    // MARK: - Submit gate

    @Test func aPressThatProvablyDidNothingMayBeRepeated() {
        // The click ran, and nothing at all happened afterwards: no navigation,
        // no page change, no validation, no outcome, no traffic.
        let evidence = SubmitEvidence(
            clickReturned: true,
            navigationStarted: false,
            pageChanged: false,
            showsValidation: false,
            statesOutcome: false,
            isLoading: false
        )
        #expect(SubmitGate.mayPressAgain(evidence))
        #expect(!SubmitGate.isPossiblySent(evidence))
    }

    @Test func aPressLostToNavigationIsPossiblySentAndNeverRepeated() {
        let evidence = SubmitEvidence(
            clickReturned: false,
            navigationStarted: true,
            pageChanged: false,
            showsValidation: false,
            statesOutcome: false,
            isLoading: false
        )
        #expect(SubmitGate.isPossiblySent(evidence))
        #expect(!SubmitGate.mayPressAgain(evidence))
        #expect(SubmitGate.certainty(evidence) == .possiblySent)
    }

    @Test func anyPageActivityAfterThePressForbidsARepeat() {
        // Each of these is a page doing something, and each alone must block a
        // second press — a duplicate paid search cannot be ruled out.
        let cases: [SubmitEvidence] = [
            SubmitEvidence(clickReturned: true, navigationStarted: true, pageChanged: false, showsValidation: false, statesOutcome: false, isLoading: false),
            SubmitEvidence(clickReturned: true, navigationStarted: false, pageChanged: true, showsValidation: false, statesOutcome: false, isLoading: false),
            SubmitEvidence(clickReturned: true, navigationStarted: false, pageChanged: false, showsValidation: true, statesOutcome: false, isLoading: false),
            SubmitEvidence(clickReturned: true, navigationStarted: false, pageChanged: false, showsValidation: false, statesOutcome: true, isLoading: false),
            SubmitEvidence(clickReturned: true, navigationStarted: false, pageChanged: false, showsValidation: false, statesOutcome: false, isLoading: true),
            SubmitEvidence(clickReturned: false, navigationStarted: false, pageChanged: true, showsValidation: false, statesOutcome: false, isLoading: false),
        ]
        for evidence in cases {
            #expect(!SubmitGate.mayPressAgain(evidence))
        }
    }

    @Test func aPageThatAnsweredIsCertaintySent() {
        let evidence = SubmitEvidence(
            clickReturned: true,
            navigationStarted: true,
            pageChanged: true,
            showsValidation: false,
            statesOutcome: true,
            isLoading: false
        )
        #expect(SubmitGate.certainty(evidence) == .sent)
    }

    // MARK: - Cooldown

    @Test func aRateLimitHonoursRetryAfterWithinBounds() {
        #expect(CooldownPolicy.cooldown(for: .rateLimited, retryAfter: 42) == 42)
        #expect(CooldownPolicy.cooldown(for: .rateLimited, retryAfter: 3) == CooldownPolicy.minimumCooldown)
        #expect(CooldownPolicy.cooldown(for: .rateLimited, retryAfter: nil) == 60)
        #expect(CooldownPolicy.cooldown(for: .rateLimited, retryAfter: 10_000) == CooldownPolicy.maximumCooldown)
    }

    @Test func everyTriggeringCategoryHasABoundedCooldown() {
        for category in [ResponseCategory.rateLimited, .challengeRequired, .forbiddenAccess, .maintenance, .consentRequired, .serverError] {
            let cooldown = CooldownPolicy.cooldown(for: category, retryAfter: nil)
            #expect(cooldown >= CooldownPolicy.minimumCooldown)
            #expect(cooldown <= CooldownPolicy.maximumCooldown)
        }
    }

    @Test func ordinaryPagesProduceNoCooldown() {
        for category in [ResponseCategory.formPage, .resultPass, .resultFail, .resultUnreadable, .redirectBlocked, .changedForm, .unknown] {
            #expect(CooldownPolicy.cooldown(for: category, retryAfter: nil) == 0)
        }
    }

    @Test func connectionBackoffGrowsButStaysBounded() {
        #expect(CooldownPolicy.connectionBackoff(failures: 1) == 2)
        #expect(CooldownPolicy.connectionBackoff(failures: 2) == 4)
        #expect(CooldownPolicy.connectionBackoff(failures: 3) == 8)
        #expect(CooldownPolicy.connectionBackoff(failures: 4) == 16)
        #expect(CooldownPolicy.connectionBackoff(failures: 99) == 30)
    }

    // MARK: - Timeline

    @Test func aTimelineRoundTripsThroughCompactStorage() {
        let timeline = AttemptTimeline(
            routeAuthorizationMs: 120,
            requestStartMs: 130,
            firstResponseMs: 900,
            navigationFinishMs: 2400,
            formReadyMs: 4100,
            fieldsVerifiedMs: 8100,
            submitStartMs: 9000,
            responseMovementMs: 11_000,
            verdictVisibleMs: 13_500,
            captureCompleteMs: 14_200,
            totalMs: 14_500,
            mainStatusCode: 200,
            redirectCount: 2,
            finalURL: "https://transact.ppsr.gov.au/result",
            routeGeneration: 7,
            pageLoadRetries: 1,
            submitCertainty: .possiblySent,
            laneIndex: 3,
            category: .resultPass,
            outcome: "pass",
            timeoutPhase: nil
        )
        let restored = AttemptTimeline(storageDictionary: timeline.storageDictionary())
        #expect(restored == timeline)
    }

    @Test func aTimelineStoresNoSensitiveValues() {
        let timeline = AttemptTimeline(totalMs: 1_000, submitCertainty: .sent, laneIndex: 1, category: .formPage)
        let stored = timeline.storageDictionary()
        // The whole point of the scrub: nothing a card or a field could hide in.
        let flattened = stored.values.map { String(describing: $0) }.joined()
        #expect(!flattened.contains("4242"))
        #expect(!flattened.contains("cvv"))
        #expect(!flattened.contains("@"))
        #expect(!flattened.contains("email"))
    }

    @Test func aTimelineSummarisesWithoutGuessing() {
        let timeline = AttemptTimeline(
            totalMs: 9_500,
            mainStatusCode: 403,
            redirectCount: 1,
            submitCertainty: .notSent,
            laneIndex: 2,
            category: .forbiddenAccess,
            outcome: "forbiddenAccess"
        )
        let line = timeline.technicalLine
        #expect(line.contains("HTTP 403"))
        #expect(line.contains("1 redirect"))
        #expect(line.contains("lane 2"))
        #expect(line.contains("forbiddenAccess"))
        #expect(line.contains("submit notSent"))
    }

    // MARK: - Outcomes

    @Test func onlyPassAndFailInstitutionAreConclusive() {
        #expect(CheckOutcome.pass.isConclusive)
        #expect(CheckOutcome.failInstitution.isConclusive)
        for outcome in [CheckOutcome.resultUnreadable, .connectionFailure, .forbiddenAccess, .rateLimited, .challengeRequired, .consentRequired, .maintenance, .serverError, .redirectBlocked, .changedForm, .fieldMissing, .fieldValueRejected, .submitNotSent, .submitAmbiguous, .routeUnavailable, .timeout, .cancelled, .stalled] {
            #expect(!outcome.isConclusive, "\(outcome) must not overwrite a timeout")
        }
    }

    @Test func ambiguousAndStalledAreRetriedWithinTheRun() {
        #expect(CheckOutcome.submitAmbiguous.isRetriedInSameRun)
        #expect(CheckOutcome.stalled.isRetriedInSameRun)
        #expect(!CheckOutcome.resultUnreadable.isRetriedInSameRun)
        #expect(!CheckOutcome.submitNotSent.isRetriedInSameRun)
    }

    @Test func cooldownCategoriesMatchTheirOutcomes() {
        #expect(CheckOutcome.rateLimited.cooldownCategory == .rateLimited)
        #expect(CheckOutcome.forbiddenAccess.cooldownCategory == .forbiddenAccess)
        #expect(CheckOutcome.maintenance.cooldownCategory == .maintenance)
        #expect(CheckOutcome.challengeRequired.cooldownCategory == .challengeRequired)
        #expect(CheckOutcome.pass.cooldownCategory == nil)
        #expect(CheckOutcome.connectionFailure.cooldownCategory == nil)
    }

    // MARK: - Navigation record

    @Test func aNavigationRecordSummarisesTheTruth() {
        var record = NavigationRecord()
        record.mainStatusCode = 200
        record.redirectChain = ["https://a", "https://b"]
        record.finalURL = "https://transact.ppsr.gov.au/check"
        let line = record.summaryLine
        #expect(line.contains("HTTP 200"))
        #expect(line.contains("2 redirects"))
        #expect(line.contains("transact.ppsr.gov.au"))
    }

    // MARK: - Concurrency advice

    @Test func theRecommendationNeverExceedsTheCeiling() {
        for ceiling in 1...8 {
            let recommendation = ConcurrencyAdvisor.recommendation(
                memoryBytes: 8_000_000_000,
                medianSeconds: nil,
                cooldownActive: false,
                ceiling: ceiling
            )
            #expect(recommendation <= ceiling)
            #expect(recommendation >= 1)
        }
    }

    @Test func lowMemoryAndSlowResponsesLowerTheSuggestion() {
        let base = ConcurrencyAdvisor.recommendation(
            memoryBytes: 8_000_000_000,
            medianSeconds: nil,
            cooldownActive: false,
            ceiling: 8
        )
        let slow = ConcurrencyAdvisor.recommendation(
            memoryBytes: 8_000_000_000,
            medianSeconds: 50,
            cooldownActive: false,
            ceiling: 8
        )
        #expect(slow <= base)

        let lowMemory = ConcurrencyAdvisor.recommendation(
            memoryBytes: 2_000_000_000,
            medianSeconds: nil,
            cooldownActive: false,
            ceiling: 8
        )
        #expect(lowMemory <= base)
    }

    @Test func anActiveCooldownSuggestsOneAtATime() {
        #expect(
            ConcurrencyAdvisor.recommendation(
                memoryBytes: 8_000_000_000,
                medianSeconds: nil,
                cooldownActive: true,
                ceiling: 8
            ) == 1
        )
    }

    // MARK: - Run summary median

    @Test @MainActor func theMedianIsTheMiddleOfSortedDurations() {
        #expect(AutomationViewModel.median(of: [1, 2, 3]) == 2)
        #expect(AutomationViewModel.median(of: [1, 2, 3, 4]) == 2.5)
        #expect(AutomationViewModel.median(of: []) == nil)
        #expect(AutomationViewModel.median(of: [7]) == 7)
    }
}
