import Foundation
import Testing
@testable import PPSRVINCheckV2

/// One test per defect the code review found, each written so it fails against
/// the behaviour that was there before. These are the fixes that cost money or
/// data when they regress, so none of them may quietly come back.

// MARK: - Verdict wording

struct ResultWordingTests {
    @Test func aMentionInsideALongerWordIsNotTheWord() {
        // "institutional" is not "institution". Substring matching made it one.
        #expect(!ResultWording.containsPhrase("institution", in: "Institutional lending policy"))
        #expect(ResultWording.containsPhrase("institution", in: "declined by your financial institution."))
    }

    @Test func aTrailingPluralStillCounts() {
        #expect(ResultWording.containsPhrase("institution", in: "Contact your financial institutions"))
        #expect(!ResultWording.containsPhrase("declined", in: "undeclined"))
    }

    @Test func aPassStatementReadsAsAPass() {
        let reading = ResultWording.read(statements: ["Vehicle searched — no debt recorded."])
        #expect(reading.verdict == .pass)
        #expect(reading.phrase == "vehicle searched")
    }

    @Test func aFailStatementReadsAsAFail() {
        let reading = ResultWording.read(statements: ["Payment declined. Please try another card."])
        #expect(reading.verdict == .fail)
    }

    @Test func noStatementsMeansNothingIsConcluded() {
        #expect(ResultWording.read(statements: []).verdict == .unread)
        #expect(ResultWording.read(statements: ["Enter a VIN to begin."]).verdict == .unread)
    }

    @Test func aFailOutranksAPassOnTheSamePage() {
        // A page stating a decline has not delivered a search, whatever else is
        // printed on it.
        let reading = ResultWording.read(statements: ["Vehicle searched", "Payment declined"])
        #expect(reading.verdict == .fail)
    }

    /// The exact shape of the old bug: a footer mentioning the word, on a page
    /// that is plainly still the form.
    @Test func aFooterMentionCannotSettleAVerdict() {
        let footer = "Payments are handled by your financial institution. Vehicle searched records kept 7 years."
        let signals = PageSignals(
            statusCode: 200,
            title: "CarCheck",
            visibleText: footer,
            host: "transact.ppsr.gov.au",
            expectedHost: "transact.ppsr.gov.au",
            fieldCount: 6
        )
        #expect(PageClassifier.classify(signals).category == .formPage)
    }

    @Test func everyPhraseTableIsTheSharedOne() {
        // One list, not three. If a phrase is added anywhere it has to be here.
        #expect(ResultWording.allOutcomePhrases.contains("vehicle searched"))
        #expect(ResultWording.allOutcomePhrases.contains("institution"))
        #expect(ResultWording.outcomePhrasesJSArray.hasPrefix("['"))
    }
}

// MARK: - Expiry

struct CardExpiryTests {
    @Test func aFourDigitYearIsNotTheYearFourThousand() {
        // `2000 + Int("2027")` produced 4027, so the card never expired and kept
        // being handed paid searches.
        #expect(CardExpiry.fullYear(from: "2027") == 2027)
        #expect(CardExpiry.fullYear(from: "27") == 2027)
    }

    @Test func anUnreadableYearIsUnknownRatherThanExpired() {
        // "00" is what the sanitiser produces from a value it could not read.
        // Treated as the year 2000 it dropped good cards on the next launch.
        #expect(CardExpiry.fullYear(from: "00") == nil)
        #expect(CardExpiry.fullYear(from: "") == nil)
        #expect(CardExpiry.fullYear(from: "abc") == nil)
        #expect(!CardExpiry.hasPassed(month: "09", year: "00", on: Date()))
    }

    @Test func aMonthOutsideTheYearIsNotAMonth() {
        #expect(CardExpiry.month(from: "13") == nil)
        #expect(CardExpiry.month(from: "00") == nil)
        #expect(CardExpiry.month(from: "09") == 9)
    }

    @Test func aCardIsValidToTheEndOfItsStatedMonth() {
        let expiry = try? #require(CardExpiry.expiresAt(month: "01", year: "30"))
        // Read back in the same calendar it was built in. Read in UTC this
        // lands on 31 January, which is the shift the fixed zone exists for.
        let components = CardExpiry.calendar.dateComponents([.year, .month, .day], from: expiry ?? Date())
        #expect(components.year == 2030)
        #expect(components.month == 2)
        #expect(components.day == 1)
    }

    @Test func aDecemberExpiryRollsIntoTheNextYear() {
        let expiry = try? #require(CardExpiry.expiresAt(month: "12", year: "30"))
        let components = CardExpiry.calendar.dateComponents([.year, .month], from: expiry ?? Date())
        #expect(components.year == 2031)
        #expect(components.month == 1)
    }

    /// The rule the owner asked for: this month is still good.
    @Test func aCardExpiringThisMonthIsStillValid() {
        let now = Date()
        let parts = CardExpiry.calendar.dateComponents([.year, .month], from: now)
        let thisMonth = String(format: "%02d", parts.month ?? 1)
        let thisYear = String(format: "%02d", (parts.year ?? 2000) % 100)

        #expect(!CardExpiry.hasPassed(month: thisMonth, year: thisYear, on: now))
        #expect(CardExpiry.expiresThisMonth(month: thisMonth, year: thisYear, on: now))
    }

    /// Last month is gone, however few hours ago it ended.
    @Test func aCardThatLapsedLastMonthIsExpired() {
        let now = Date()
        guard let lastMonth = CardExpiry.calendar.date(byAdding: .month, value: -1, to: now) else {
            Issue.record("A month should be subtractable")
            return
        }
        let parts = CardExpiry.calendar.dateComponents([.year, .month], from: lastMonth)
        let month = String(format: "%02d", parts.month ?? 1)
        let year = String(format: "%02d", (parts.year ?? 2000) % 100)

        #expect(CardExpiry.hasPassed(month: month, year: year, on: now))
        #expect(!CardExpiry.expiresThisMonth(month: month, year: year, on: now))
    }

    /// The judgement must not depend on what hour the run started.
    ///
    /// Australian eastern time is hours ahead of UTC, so the first morning of a
    /// month there is still the previous month in UTC. Judged in UTC — which is
    /// what the shared calendar used to be — a card would read as valid for
    /// most of a day after it had actually lapsed.
    @Test func theBoundaryIsJudgedInAustralianTime() {
        var components = DateComponents()
        components.year = 2026
        components.month = 10
        components.day = 1
        components.hour = 8
        guard let firstMorningInOctober = CardExpiry.calendar.date(from: components) else {
            Issue.record("That date should exist")
            return
        }

        #expect(CardExpiry.hasPassed(month: "09", year: "26", on: firstMorningInOctober))
        #expect(!CardExpiry.hasPassed(month: "10", year: "26", on: firstMorningInOctober))
    }

    /// A card in its final days is queueable, which is the whole point.
    @MainActor
    @Test func aCardExpiringThisMonthIsStillTested() {
        let parts = CardExpiry.calendar.dateComponents([.year, .month], from: Date())
        let card = TestCard(
            number: "4242424242424242",
            expiryMonth: String(format: "%02d", parts.month ?? 1),
            expiryYear: String(format: "%02d", (parts.year ?? 2000) % 100),
            cvv: "123"
        )
        card.status = .untested
        #expect(!card.isExpired)
        #expect(card.expiresThisMonth)
        #expect(card.isWaitingInQueue)
    }

    @MainActor
    @Test func aCardWithAnUnreadableExpiryIsNeverSpentOn() {
        let card = TestCard(number: "4242424242424242", expiryMonth: "09", expiryYear: "", cvv: "123")
        #expect(!card.hasReadableExpiry)
        #expect(!card.isExpired)
        // Not expired, but not spendable either — the form would reject it and
        // the search would be paid for regardless.
        #expect(!card.isWaitingInQueue)
    }

    @MainActor
    @Test func aReadableUnexpiredCardStillQueues() {
        let card = TestCard(number: "4242424242424242", expiryMonth: "09", expiryYear: "40", cvv: "123")
        #expect(card.hasReadableExpiry)
        #expect(card.isWaitingInQueue)
    }
}

// MARK: - The card library

struct CardStorageGuardTests {
    @Test func anEmptyLibraryNeverOverwritesAFullOne() {
        #expect(
            !PersistenceService.permitsWrite(
                isEmpty: true,
                allowingEmptyLibrary: false,
                hasStoredCards: true,
                fault: nil
            )
        )
    }

    @Test func deliberatelyEmptyingTheLibraryIsAllowed() {
        #expect(
            PersistenceService.permitsWrite(
                isEmpty: true,
                allowingEmptyLibrary: true,
                hasStoredCards: true,
                fault: nil
            )
        )
    }

    @Test func nothingIsWrittenWhileTheStoredLibraryCannotBeRead() {
        // The whole accident in one line: an unreadable file read as "no cards",
        // and the next save flushed that emptiness over the real one.
        #expect(
            !PersistenceService.permitsWrite(
                isEmpty: false,
                allowingEmptyLibrary: false,
                hasStoredCards: true,
                fault: .unreadableLibrary
            )
        )
    }

    @Test func afirstEverSaveOnAFreshInstallIsAllowed() {
        #expect(
            PersistenceService.permitsWrite(
                isEmpty: true,
                allowingEmptyLibrary: false,
                hasStoredCards: false,
                fault: nil
            )
        )
    }

    @Test func aCardIsMatchedByItsDigitsHoweverItIsWritten() {
        #expect(CardDigits.sameNumber("4242 4242 4242 4242", "4242424242424242"))
        #expect(!CardDigits.sameNumber("4242424242424242", "4242424242424243"))
    }
}

// MARK: - Run accounting

struct BatchTallyTests {
    private func tally(
        _ outcome: CheckOutcome,
        willRetry: Bool
    ) -> BatchTally {
        var tally = BatchTally()
        tally.record(
            outcome,
            duration: 1,
            route: nil,
            category: .formPage,
            certainty: .unknown,
            willRetryInThisRun: willRetry
        )
        return tally
    }

    @Test func aStallThatWillNotBeRetriedIsCounted() {
        // Uncounted stalls pinned progress below full and left the estimate
        // counting down on a run that had already finished.
        let stalled = tally(.stalled, willRetry: false)
        #expect(stalled.requeued == 1)
        #expect(stalled.total == 1)
    }

    @Test func aStallGoingBackIntoTheQueueIsCountedOnceItsRetryLands() {
        let stalled = tally(.stalled, willRetry: true)
        #expect(stalled.total == 0)
    }

    @Test func anAmbiguousSubmitFollowsTheSameRule() {
        #expect(tally(.submitAmbiguous, willRetry: false).total == 1)
        #expect(tally(.submitAmbiguous, willRetry: true).total == 0)
    }

    @Test func passesAndFailsAreUnaffected() {
        #expect(tally(.pass, willRetry: false).working == 1)
        #expect(tally(.failInstitution, willRetry: false).dead == 1)
    }
}

// MARK: - Concurrency

struct ConcurrencyCapTests {
    @MainActor
    @Test func concurrencyNeverExceedsTheLanesThatCanExist() {
        // Above the lane cap, checks were started that could never be given a
        // lane; they waited out their budget and were requeued having done
        // nothing at all.
        let engine = AutomationEngine()
        engine.maxConcurrency = 64
        #expect(engine.effectiveConcurrency == AutomationEngine.maxLanes)
        engine.maxConcurrency = 0
        #expect(engine.effectiveConcurrency == 1)
        engine.maxConcurrency = 3
        #expect(engine.effectiveConcurrency == 3)
    }
}

// MARK: - Retry-After

struct RetryAfterTests {
    @Test func plainSecondsAreHonoured() {
        #expect(PPSRWebSession.parseRetryAfter("120") == 120)
    }

    @Test func anHTTPDateIsHonouredToo() {
        // The spec's second form. Ignored before, so the app substituted a guess
        // of its own against the register's explicit instruction.
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let later = now.addingTimeInterval(300)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"

        let parsed = PPSRWebSession.parseRetryAfter(formatter.string(from: later), now: now)
        #expect(parsed != nil)
        #expect(abs((parsed ?? 0) - 300) < 2)
    }

    @Test func aDateAlreadyPastMeansNoWait() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let earlier = now.addingTimeInterval(-300)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"

        #expect(PPSRWebSession.parseRetryAfter(formatter.string(from: earlier), now: now) == 0)
    }

    @Test func nonsenseIsRefusedRatherThanGuessedAt() {
        #expect(PPSRWebSession.parseRetryAfter("soon") == nil)
        #expect(PPSRWebSession.parseRetryAfter("") == nil)
        #expect(PPSRWebSession.parseRetryAfter("-5") == nil)
    }
}

// MARK: - Unreadable field checks

struct FieldReadFailureTests {
    private func signals(didReadFields: Bool) -> PageSignals {
        PageSignals(
            statusCode: 200,
            title: "CarCheck",
            visibleText: "Something rendered here",
            host: "transact.ppsr.gov.au",
            expectedHost: "transact.ppsr.gov.au",
            fieldCount: 0,
            outcomeStatements: [],
            didReadFields: didReadFields
        )
    }

    @Test func aPageThatCouldNotBeAskedIsNotAChangedForm() {
        // A swallowed error used to read as "no fields", conclude the site had
        // been rebuilt, and step the user's tracking protection down on it.
        #expect(PageClassifier.classify(signals(didReadFields: false)).category == .unknown)
    }

    @Test func aPageThatAnsweredWithNoFieldsStillIsAChangedForm() {
        #expect(PageClassifier.classify(signals(didReadFields: true)).category == .changedForm)
    }
}

// MARK: - Submit certainty

struct SubmitCertaintyTests {
    @Test func certaintyComesFromTheEvidence() {
        // The engine sets this from the gate now, rather than by hand in three
        // places that could disagree with the gate judging the same evidence.
        let nothing = SubmitEvidence(
            clickReturned: true,
            navigationStarted: false,
            pageChanged: false,
            showsValidation: false,
            statesOutcome: false,
            isLoading: false
        )
        #expect(SubmitGate.certainty(nothing) == .notSent)

        let answered = SubmitEvidence(
            clickReturned: true,
            navigationStarted: true,
            pageChanged: true,
            showsValidation: false,
            statesOutcome: true,
            isLoading: false
        )
        #expect(SubmitGate.certainty(answered) == .sent)

        #expect(SubmitGate.certainty(.none) == .unknown)
    }
}

// MARK: - Monotonic time

struct MonotonicDurationTests {
    @Test func aDurationKeepsThePartUnderASecond() {
        #expect(abs(Duration.milliseconds(1500).inSeconds - 1.5) < 0.001)
        #expect(abs(Duration.seconds(30).inSeconds - 30) < 0.001)
    }
}
