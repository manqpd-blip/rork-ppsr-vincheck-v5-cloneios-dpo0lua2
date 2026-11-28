//
//  Split from PPSRVINCheckV2Tests.swift so the test macros in each
//  suite expand and compile in parallel rather than one file at a time.
//

import Testing
import CoreGraphics
import Foundation
@testable import PPSRVINCheckV2

struct CardAgeTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func text(minutesAgo: Double) -> String {
        CardAge.text(since: now.addingTimeInterval(-minutesAgo * 60), now: now)
    }

    @Test func anythingUnderAnHourReadsAsLessThanOne() {
        #expect(text(minutesAgo: 0.5) == "<1HR")
        #expect(text(minutesAgo: 17) == "<1HR")
        // 59 minutes is still under the hour.
        #expect(text(minutesAgo: 59) == "<1HR")
        // Exactly an hour is the first one that counts.
        #expect(text(minutesAgo: 60) == "1HR")
    }

    @Test func hoursAreWholeAndNeverCarrySecondsOrMinutes() {
        #expect(text(minutesAgo: 60 * 3 + 45) == "3HR")
        #expect(text(minutesAgo: 60 * 17) == "17HR")
        #expect(text(minutesAgo: 60 * 23 + 59) == "23HR")
    }

    /// A card idle for weeks would otherwise read "412HR", which nobody can parse.
    @Test func pastADayItSwitchesToDays() {
        #expect(text(minutesAgo: 60 * 24) == "1D")
        #expect(text(minutesAgo: 60 * 24 * 2 + 60 * 5) == "2D")
        #expect(text(minutesAgo: 60 * 24 * 400) == "1Y")
    }

    /// A clock skew must read as brand new rather than as a negative age.
    @Test func aResultFromTheFutureIsNotNegative() {
        #expect(CardAge.text(since: now.addingTimeInterval(500), now: now) == "<1HR")
        #expect(CardAge.text(since: now, now: now) == "<1HR")
    }
}

// MARK: - The verdict crop

/// A check keeps exactly one picture now, so the region it photographs has to be
/// both readable and bounded.
struct VerdictRegionTests {
    /// A crop of the four letters of "debt" alone tells you nothing, so the band
    /// keeps the sentence around it.
    @Test func theBandIsCentredOnTheWordAndSpansThePage() {
        let word = CGRect(x: 120, y: 800, width: 34, height: 18)
        let band = PPSRWebSession.band(around: word, pageWidth: 390, maxHeight: 260)

        #expect(band.minX == 0)
        #expect(band.width == 390)
        // Centred on the word rather than starting at it.
        #expect(abs(band.midY - word.midY) < 0.001)
        #expect(band.height >= 96)
    }

    /// A word near the very top of the page must not produce a negative origin.
    @Test func aBandNearTheTopStaysOnThePage() {
        let band = PPSRWebSession.band(
            around: CGRect(x: 10, y: 4, width: 30, height: 16),
            pageWidth: 390,
            maxHeight: 260
        )
        #expect(band.minY >= 0)
    }

    @Test func aPaddedElementNeverSpillsPastThePageWidth() {
        let element = CGRect(x: 370, y: 200, width: 100, height: 20)
        let padded = PPSRWebSession.padded(element, pageWidth: 390, maxHeight: 260)
        #expect(padded.minX >= 0)
        #expect(padded.maxX <= 390.001)
        #expect(padded.width >= 1)
    }

    /// The whole point of a 1.00x capture is that it stays small; an unbounded
    /// region at full scale would allocate a bitmap larger than the old full-page one.
    @Test func aRegionIsClampedToThePageAndToASaneHeight() {
        let huge = CGRect(x: -50, y: 9_000, width: 4_000, height: 5_000)
        let clamped = PPSRWebSession.clampRegion(huge, pageWidth: 390, contentHeight: 2_000, maxHeight: 260)

        #expect(clamped.minX == 0)
        #expect(clamped.width == 390)
        #expect(clamped.height <= 260)
        #expect(clamped.maxY <= 2_000.001)

        // A region already inside the page is left where it is.
        let fine = CGRect(x: 0, y: 100, width: 390, height: 200)
        #expect(PPSRWebSession.clampRegion(fine, pageWidth: 390, contentHeight: 2_000, maxHeight: 260) == fine)
    }

    @Test func theCropSourceNamesWhereItAimed() {
        #expect(PPSRWebSession.VerdictRegionSource.debtWord.rawValue == "first 'debt'")
        #expect(PPSRWebSession.VerdictRegionSource.outcomePhrase.rawValue == "outcome wording")
        #expect(PPSRWebSession.VerdictRegionSource.viewport.rawValue == "visible page")
    }

    /// Only a pass aims at "debt". Aiming at it on a fail produced a band around a
    /// word that was not the point — or was not on the page at all.
    @Test func onlyAPassAimsAtTheDebtWord() {
        #expect(PPSRWebSession.verdictFocus(for: .pass) == .debtWord)
        #expect(PPSRWebSession.verdictFocus(for: .fail) == .outcomeBlock)
        // An uncertain page shares the fail framing rather than walking every text
        // node looking for a word that is not there.
        #expect(PPSRWebSession.verdictFocus(for: .unknown) == .outcomeBlock)
    }

    /// A fail is a paragraph, not a line, and the pass ceiling cut the end off it.
    @Test func aFailIsAllowedATallerCropThanAPass() {
        let passCeiling = PPSRWebSession.VerdictFocus.debtWord.maxRegionHeight
        let failCeiling = PPSRWebSession.VerdictFocus.outcomeBlock.maxRegionHeight
        #expect(failCeiling > passCeiling)

        // A tall outcome block survives under the fail ceiling but not the pass one.
        let block = CGRect(x: 20, y: 400, width: 340, height: 360)
        let asFail = PPSRWebSession.padded(block, pageWidth: 390, maxHeight: failCeiling)
        let asPass = PPSRWebSession.padded(block, pageWidth: 390, maxHeight: passCeiling)
        #expect(asFail.height > asPass.height)
        #expect(asFail.height <= failCeiling)

        // And the clamp respects the same ceiling, or the capture would crop it back.
        let clamped = PPSRWebSession.clampRegion(asFail, pageWidth: 390, contentHeight: 4_000, maxHeight: failCeiling)
        #expect(clamped.height == asFail.height)
    }
}

// MARK: - What the automation WebView is allowed to open

/// This WebView drives an unattended check and is never shown to anyone, so
/// nothing it meets on the page should ever be handed off to another app. Letting
/// a non-web scheme through is what used to make WebKit ask the system to open it
/// externally — a scene action the system can refuse mid-check, taking the whole
/// run down with it rather than just failing the one navigation.
struct NavigationPolicyTests {
    @Test func ordinaryWebPagesAreNavigable() {
        #expect(PPSRWebSession.isNavigable(URL(string: "https://ppsr.gov.au/search")))
        #expect(PPSRWebSession.isNavigable(URL(string: "http://example.com")))
        // Scheme matching must not care about case.
        #expect(PPSRWebSession.isNavigable(URL(string: "HTTPS://ppsr.gov.au")))
    }

    /// A bank's app-switch redirect, a `tel:` link and an "open in our app" smart
    /// banner are all things a real payment page can produce mid-check.
    @Test func anythingThatIsNotPlainWebIsRefused() {
        #expect(!PPSRWebSession.isNavigable(URL(string: "tel:+61123456789")))
        #expect(!PPSRWebSession.isNavigable(URL(string: "mailto:help@example.com")))
        #expect(!PPSRWebSession.isNavigable(URL(string: "itms-apps://itunes.apple.com/app/id123")))
        #expect(!PPSRWebSession.isNavigable(URL(string: "somebank://3ds-challenge")))
        #expect(!PPSRWebSession.isNavigable(nil))
    }
}

// MARK: - Card range details

/// What a decided answer carries, and how it is stored.
///
/// The vote itself lives in `BINLookupVoteTests`. `merging` is now only used to top
/// a voted answer up from a last-resort provider, so its rule still holds: a later
/// source may complete an answer but must never overturn one.
struct BINDetailsTests {
    @Test func mergingFillsGapsWithoutOverwritingWhatIsKnown() {
        var rich = BINDetails(bin: "411111")
        rich.scheme = "visa"
        rich.category = "platinum"
        rich.isLoaded = true
        rich.sources = ["wellcart"]

        var second = BINDetails(bin: "411111")
        second.scheme = "VISA-WRONG"
        second.currency = "AUD"
        second.issuer = "Some Bank"
        second.isLoaded = true
        second.sources = ["binlist"]

        let merged = rich.merging(second)
        // First answer wins.
        #expect(merged.scheme == "visa")
        // Gaps are filled.
        #expect(merged.currency == "AUD")
        #expect(merged.issuer == "Some Bank")
        #expect(merged.category == "platinum")
        #expect(merged.sources == ["wellcart", "binlist"])
    }

    @Test func theFlagIsDerivedFromTheCountryCode() {
        var details = BINDetails(bin: "411111")
        details.countryCode = "AU"
        #expect(details.flag == "\u{1F1E6}\u{1F1FA}")

        details.countryCode = "dk"
        #expect(details.flag == "\u{1F1E9}\u{1F1F0}")

        // Nothing usable produces nothing rather than mojibake.
        details.countryCode = ""
        #expect(details.flag.isEmpty)
        details.countryCode = "AUS"
        #expect(details.flag.isEmpty)
    }

    @Test func continentCodesAreSpelledOut() {
        var details = BINDetails(bin: "411111")
        details.continent = "EU"
        #expect(details.continentName == "Europe")
        details.continent = "OC"
        #expect(details.continentName == "Oceania")
        // An unknown code is passed through rather than blanked.
        details.continent = "ZZ"
        #expect(details.continentName == "ZZ")
    }

    /// An existing save must load unchanged, simply without the new fields.
    @Test func storageRoundTripsAndToleratesAnOlderSave() {
        var details = BINDetails(bin: "41111111")
        details.scheme = "visa"
        details.type = "debit"
        details.category = "classic"
        details.issuer = "Jyske Bank"
        details.country = "Denmark"
        details.countryCode = "DK"
        details.countryCodeAlpha3 = "DNK"
        details.currency = "DKK"
        details.continent = "EU"
        details.dialCode = "+45"
        details.numberLength = 16
        details.passesLuhn = true
        details.isLoaded = true

        let restored = BINDetails.from(storage: details.storageDictionary)
        #expect(restored == details)

        // Exactly the keys the previous build wrote.
        let legacy: [String: Any] = [
            "bin": "411111",
            "scheme": "visa",
            "type": "credit",
            "category": "",
            "issuer": "Old Bank",
            "country": "Australia",
            "countryCode": "AU",
            "isLoaded": true,
        ]
        let old = BINDetails.from(storage: legacy)
        #expect(old.issuer == "Old Bank")
        #expect(old.countryCode == "AU")
        #expect(old.isLoaded)
        // New fields are simply absent rather than breaking the load.
        #expect(old.currency.isEmpty)
        #expect(old.passesLuhn == nil)
    }

    @Test func nothingKnownIsNotMistakenForAnAnswer() {
        #expect(!BINDetails.empty(bin: "411111").hasAnyDetail)
        #expect(!BINDetails.empty(bin: "411111").hasIssuerDetail)
        #expect(!BINDetails.empty(bin: "411111").hasCountryDetail)

        var justCurrency = BINDetails(bin: "411111")
        justCurrency.currency = "AUD"
        #expect(justCurrency.hasAnyDetail)
        #expect(justCurrency.hasCountryDetail)
        #expect(!justCurrency.hasIssuerDetail)
    }
}

// MARK: - Remembering the Working tab

/// The tab has to reopen where it was left, whether that was a moment ago or
/// before a force-quit.
struct WorkingListModeTests {
    @Test func theChosenListSurvivesBeingReadBackFresh() {
        OneTapListStore.saveWorkingListMode(.oneTap)
        #expect(OneTapListStore.loadWorkingListMode() == .oneTap)

        OneTapListStore.saveWorkingListMode(.review)
        #expect(OneTapListStore.loadWorkingListMode() == .review)
    }

    /// Saving also keeps the older key in step, so nothing still reading it disagrees.
    @Test func theOlderKeyIsKeptInStep() {
        OneTapListStore.saveWorkingListMode(.oneTap)
        #expect(OneTapListStore.loadInlineOnWorkingTab())

        OneTapListStore.saveWorkingListMode(.review)
        #expect(!OneTapListStore.loadInlineOnWorkingTab())
    }

    @Test func bothListsAreOfferedAndLabelled() {
        #expect(WorkingListMode.allCases.count == 2)
        #expect(WorkingListMode.review.label == "Review")
        #expect(WorkingListMode.oneTap.label == "One Tap")
    }
}

// MARK: - Duplicates, CSV and the email list

@MainActor
struct DuplicateAndExportTests {
    private func card(
        _ number: String,
        addedAt: Date,
        passes: Int = 0
    ) -> TestCard {
        let card = TestCard(number: number, expiryMonth: "09", expiryYear: "27", cvv: "123")
        card.overrideAddedAt(addedAt)
        for _ in 0..<passes {
            card.recordResult(success: true, vin: "VIN", duration: 1)
        }
        return card
    }

    /// The keeper is where the paid searches went; the oldest wins a tie so the
    /// original entry survives rather than the newest import.
    @Test func dedupeKeepsTheCopyWithTheMostHistory() {
        let vm = AutomationViewModel()
        let old = card("4111111111111111", addedAt: Date(timeIntervalSince1970: 100))
        let tested = card("4111111111111111", addedAt: Date(timeIntervalSince1970: 500), passes: 2)
        let other = card("5500005555555559", addedAt: Date(timeIntervalSince1970: 200))
        vm.cards = [old, tested, other]

        #expect(vm.duplicateCardCount == 1)
        #expect(vm.duplicateCardIDsToRemove == [old.id])

        #expect(vm.removeDuplicateCards() == 1)
        #expect(vm.cards.map(\.id).sorted() == [tested.id, other.id].sorted())
        // Nothing left to remove, so a second pass is a no-op.
        #expect(vm.removeDuplicateCards() == 0)
    }

    @Test func withEqualHistoryTheOldestEntrySurvives() {
        let vm = AutomationViewModel()
        let first = card("4111111111111111", addedAt: Date(timeIntervalSince1970: 100))
        let second = card("4111111111111111", addedAt: Date(timeIntervalSince1970: 900))
        vm.cards = [second, first]

        #expect(vm.duplicateCardIDsToRemove == [second.id])
    }

    @Test func aListWithNoRepeatsIsLeftAlone() {
        let vm = AutomationViewModel()
        vm.cards = [
            card("4111111111111111", addedAt: Date(timeIntervalSince1970: 100)),
            card("5500005555555559", addedAt: Date(timeIntervalSince1970: 200)),
        ]
        #expect(vm.duplicateCardCount == 0)
        #expect(vm.removeDuplicateCards() == 0)
        #expect(vm.cards.count == 2)
    }

    /// A bank name with a comma in it would otherwise shift every column after it.
    @Test func csvFieldsAreQuotedOnlyWhenTheyHaveToBe() {
        #expect(AutomationViewModel.csvField("Visa") == "Visa")
        #expect(AutomationViewModel.csvField("Bank, N.A.") == "\"Bank, N.A.\"")
        #expect(AutomationViewModel.csvField("He said \"hi\"") == "\"He said \"\"hi\"\"\"")
    }

    @Test func theCSVCarriesAHeaderAndOneRowPerWorkingCard() {
        let vm = AutomationViewModel()
        let working = card("4111111111111111", addedAt: Date(timeIntervalSince1970: 100), passes: 1)
        let untested = card("5500005555555559", addedAt: Date(timeIntervalSince1970: 200))
        vm.cards = [working, untested]

        let rows = vm.exportWorkingCardsCSV().components(separatedBy: "\n")
        #expect(rows.count == 2)
        #expect(rows[0] == "number,expiry_month,expiry_year,cvv,brand,tests,passes,last_tested,country,type,issuer")
        #expect(rows[1].hasPrefix("4111111111111111,09,27,123,Visa,1,1,"))
        // The pipe export stays exactly as it was.
        #expect(vm.exportWorkingCards() == "4111111111111111|09|27|123")
    }

    /// The app ships with one address, and "Reset to default" restores that one.
    @Test func theEmailListIsASingleTestAddress() {
        #expect(EmailRotationService.defaultEmails == ["TEST@ppsr.org.gov.au"])

        let service = EmailRotationService()
        service.resetToDefault()
        #expect(service.count == 1)
        #expect(service.emails == ["TEST@ppsr.org.gov.au"])
        // One address means every check uses it, rather than running out.
        #expect(service.nextEmail() == "TEST@ppsr.org.gov.au")
        #expect(service.nextEmail() == "TEST@ppsr.org.gov.au")
    }

    /// An import keeps the order it was pasted in, so the rotation is predictable.
    @Test func importedEmailsKeepTheirOrderAndDropRepeats() {
        let service = EmailRotationService()
        let count = service.importFromCSV("b@x.com, a@x.com\nB@X.COM\nnot-an-email")
        #expect(count == 2)
        #expect(service.emails == ["b@x.com", "a@x.com"])
        service.resetToDefault()
    }

    /// A pasted list arrives in whatever shape the source used, so every plausible
    /// separator has to work — otherwise two addresses fuse into one unusable string.
    @Test func aPastedListSplitsOnAnySeparator() {
        let parsed = EmailRotationService.parse("""
        one@x.com, two@x.com;three@x.com
        four@x.com\tfive@x.com six@x.com
        """)
        #expect(parsed == [
            "one@x.com", "two@x.com", "three@x.com",
            "four@x.com", "five@x.com", "six@x.com",
        ])
    }

    /// Mail clients hand out addresses wrapped in punctuation, and a stray bracket
    /// would be typed into the form as part of the address.
    @Test func aPastedListStripsWrappingPunctuationAndBlanks() {
        let parsed = EmailRotationService.parse("<a@x.com>, \"b@x.com\" , , nope, A@X.COM")
        #expect(parsed == ["a@x.com", "b@x.com"])
    }

    /// A list written with nothing at all between the addresses is the one shape a
    /// separator split cannot handle, so the join has to be found inside the text.
    @Test func aListWrittenWithNoSeparatorsIsStillSplitApart() {
        let parsed = EmailRotationService.parse("alice@gmail.combob@yahoo.com.aucarl@outlook.com")
        #expect(parsed == ["alice@gmail.com", "bob@yahoo.com.au", "carl@outlook.com"])
    }

    /// The cut has to prefer the real ending over a shorter one that also splits
    /// cleanly: `gmail.co|mbob` and `mail.go|ogle.combob` are both traps.
    @Test func theJoinIsNotTakenInsideALongerEnding() {
        #expect(EmailRotationService.parse("a@gmail.combob@x.com") == ["a@gmail.com", "bob@x.com"])
        #expect(EmailRotationService.parse("a@mail.google.combob@x.com") == ["a@mail.google.com", "bob@x.com"])
        #expect(EmailRotationService.parse("a@bigpond.net.aumark@x.com") == ["a@bigpond.net.au", "mark@x.com"])
    }

    /// Names with dots in them are the norm, and they follow a host ending, so the
    /// split cannot simply run to the last dot it can find.
    @Test func aGluedListKeepsNamesThatContainDots() {
        let parsed = EmailRotationService.parse("first.last@x.comjane.doe@y.org")
        #expect(parsed == ["first.last@x.com", "jane.doe@y.org"])
    }

    /// Whatever is thrown away, the pool must never hold something that would be
    /// typed into the PPSR form as an address.
    @Test func nothingMalformedEverReachesThePool() {
        #expect(EmailRotationService.parse("@x.com a@ a@b a@@b.com .@. name only").isEmpty)
        #expect(EmailRotationService.isValidAddress("a@b.com"))
        #expect(EmailRotationService.isValidAddress("TEST@ppsr.org.gov.au"))
        #expect(EmailRotationService.isValidAddress("a@b..com") == false)
        #expect(EmailRotationService.isValidAddress("a@-b.com") == false)
    }

    /// A list copied off a page often has the `@` written out, and one unusable
    /// address in the rotation is a wasted check.
    @Test func bracketedObfuscationIsDecoded() {
        #expect(EmailRotationService.parse("john(at)gmail(dot)com") == ["john@gmail.com"])
        #expect(EmailRotationService.parse("jane at outlook dot com") == ["jane@outlook.com"])
    }

    /// A list that already has separators has to come through untouched — the glue
    /// splitting must not fire on text that never needed it.
    @Test func anOrdinaryListIsLeftExactlyAsWritten() {
        let parsed = EmailRotationService.parse("""
        <Alice Smith> alice.smith@gmail.com
        mailto:bob_99@yahoo.com.au
        "carl-t@proton.me"
        """)
        #expect(parsed == ["alice.smith@gmail.com", "bob_99@yahoo.com.au", "carl-t@proton.me"])
    }

    /// The pool viewer marks the address the next check will take, so the mark has
    /// to name the address that actually comes out next — which, now the order is
    /// shuffled, is no longer arithmetic anyone can do in their head.
    @Test func theNextAddressPositionNamesTheAddressThatComesOut() {
        let service = EmailRotationService()
        _ = service.importFromCSV("a@x.com b@x.com c@x.com")

        for _ in 0..<3 {
            let marked = service.emails[service.nextIndex]
            #expect(service.nextEmail() == marked)
        }
        service.resetToDefault()
    }

    /// Random order, not random repetition: every address is used once before any
    /// is used twice. A plain `randomElement()` would pass a naive test and starve
    /// half the pool in practice.
    @Test func aPassUsesEveryAddressExactlyOnce() {
        let service = EmailRotationService()
        let pool = ["a@x.com", "b@x.com", "c@x.com", "d@x.com", "e@x.com"]
        _ = service.importFromCSV(pool.joined(separator: " "))

        var drawn: [String] = []
        for _ in pool.indices {
            if let email = service.nextEmail() { drawn.append(email) }
        }
        #expect(drawn.count == pool.count)
        #expect(Set(drawn) == Set(pool))
        service.resetToDefault()
    }

    /// Two consecutive laps must not share an order, or the "randomisation" is one
    /// shuffle followed by the same loop the app had before.
    ///
    /// Twenty addresses over four laps: the chance of all four laps matching the
    /// first by luck is far beyond anything that will ever be seen.
    @Test func consecutivePassesDoNotRepeatTheSameOrder() {
        let service = EmailRotationService()
        let pool = (1...20).map { "a\($0)@x.com" }
        _ = service.importFromCSV(pool.joined(separator: " "))

        func lap() -> [String] {
            (0..<pool.count).compactMap { _ in service.nextEmail() }
        }

        let first = lap()
        let laterLaps = [lap(), lap(), lap()]
        #expect(laterLaps.contains { $0 != first }, "every lap came out in the same order")
        service.resetToDefault()
    }

    /// A pool that changes mid-pass must not index past the end of the new list.
    @Test func changingThePoolMidPassCannotOverrunIt() {
        let service = EmailRotationService()
        _ = service.importFromCSV("a@x.com b@x.com c@x.com d@x.com")
        _ = service.nextEmail()
        _ = service.nextEmail()

        _ = service.importFromCSV("z@x.com")
        #expect(service.nextEmail() == "z@x.com")
        #expect(service.nextIndex == 0)
        service.resetToDefault()
    }

    /// An empty pool has no next address and must not be asked for one.
    @Test func anEmptyPoolHandsBackNothing() {
        let service = EmailRotationService()
        service.clear()
        #expect(service.nextEmail() == nil)
        #expect(service.nextIndex == 0)
        service.resetToDefault()
    }

    /// The configured list is picked up again whenever it changes, so the record of
    /// what was last loaded has to notice a re-order and a same-length correction,
    /// not just a different number of addresses.
    @Test func aChangedEnvironmentListIsNoticedByItsContents() {
        let loaded = EmailRotationService.fingerprint(of: ["a@x.com", "b@x.com"])
        #expect(loaded == EmailRotationService.fingerprint(of: ["a@x.com", "b@x.com"]))
        #expect(loaded != EmailRotationService.fingerprint(of: ["b@x.com", "a@x.com"]))
        #expect(loaded != EmailRotationService.fingerprint(of: ["a@x.com", "c@x.com"]))
        #expect(loaded != EmailRotationService.fingerprint(of: ["a@x.com"]))
    }

    /// Picking the configured list up automatically must never undo a deliberate
    /// change, so importing or emptying the pool takes it out of the environment's
    /// hands until the configured list is loaded on purpose.
    @Test func aDeliberateChangeStopsTheEnvironmentTakingOver() {
        let defaults = UserDefaults.standard
        let key = EmailRotationService.manualControlKey
        let previous = defaults.bool(forKey: key)
        defer { defaults.set(previous, forKey: key) }

        let service = EmailRotationService()
        defaults.set(false, forKey: key)
        _ = service.importFromCSV("a@x.com b@x.com")
        #expect(defaults.bool(forKey: key))

        defaults.set(false, forKey: key)
        service.clear()
        #expect(defaults.bool(forKey: key))

        // Loading the configured list hands control back; with nothing configured
        // there is nothing to hand back to, so the mark stands.
        let loaded = service.reloadFromEnvironment()
        #expect(defaults.bool(forKey: key) == (loaded == 0))
        service.resetToDefault()
    }

    /// The list is read through the generated environment view by name, so adding it
    /// later needs no code change. The name itself is what the two sides agree on.
    @Test func theEnvironmentListIsReadByName() {
        #expect(EmailRotationService.environmentKey == "EXPO_PUBLIC_EMAIL_LIST")
        // Whatever the build injected, the parsed view and the count agree.
        #expect(EmailRotationService.environmentEmails.count == EmailRotationService().environmentCount)
    }

    /// With no list configured, the app must still have one usable address rather
    /// than an empty pool that silently stops every check.
    @Test func resetFallsBackToTheBuiltInAddressWhenTheEnvironmentIsEmpty() {
        let service = EmailRotationService()
        service.clear()
        #expect(service.hasEmails == false)

        service.resetToDefault()
        #expect(service.count >= 1)
        if EmailRotationService.environmentEmails.isEmpty {
            #expect(service.emails == EmailRotationService.defaultEmails)
            // An empty environment can never "match", or Settings would offer a
            // reload that loads nothing.
            #expect(service.matchesEnvironment == false)
        } else {
            #expect(service.emails == EmailRotationService.environmentEmails)
            #expect(service.matchesEnvironment)
        }
    }

    /// An import is a deliberate override, so it must leave the environment state
    /// visibly out of sync — that is what surfaces the reload action.
    @Test func importingOverridesTheEnvironmentList() {
        let service = EmailRotationService()
        _ = service.importFromCSV("only@x.com")
        #expect(service.emails == ["only@x.com"])
        #expect(service.matchesEnvironment == false)
        service.resetToDefault()
    }

    @Test func theDefaultConcurrencyIsFour() {
        #expect(PersistenceService.defaultConcurrency == 4)
        #expect(AutomationViewModel().maxConcurrency == 4)
    }
}
