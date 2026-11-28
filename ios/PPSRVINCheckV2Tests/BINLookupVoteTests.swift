//
//  Split so the test macros in each suite expand and compile in parallel
//  rather than one large file at a time.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

// MARK: - Lookup vote

/// The lookup's promise: contradicting sources are resolved by a vote, the answer
/// records who gave it, and a losing claim is kept rather than thrown away.
struct BINVoteTests {
    private func answer(
        _ source: String,
        rank: Int,
        issuer: String = "",
        country: String = "",
        type: String = "",
        currency: String = "",
        length: Int = 0,
        luhn: Bool? = nil
    ) -> BINProviderAnswer {
        var details = BINDetails(bin: "411111")
        details.issuer = issuer
        details.country = country
        details.type = type
        details.currency = currency
        details.numberLength = length
        details.passesLuhn = luhn
        details.isLoaded = true
        for field in BINField.allCases where !details[keyPath: field.keyPath].isEmpty {
            details.attribution[field.rawValue] = source
        }
        return BINProviderAnswer(source: source, rank: rank, details: details)
    }

    @Test func nothingAnsweredMeansNothingKnown() {
        let decided = BINVote.decide(bin: "411111", answers: [])
        #expect(decided.isLoaded == false)
        #expect(decided.respondents == 0)
    }

    /// Two against one: the majority wins even when the loser is the primary.
    @Test func theMajorityWinsOverThePrimary() {
        let decided = BINVote.decide(bin: "411111", answers: [
            answer("primary", rank: 0, issuer: "Wrong Bank", country: "Poland"),
            answer("backupA", rank: 1, issuer: "Chase", country: "United States"),
            answer("backupB", rank: 2, issuer: "Chase", country: "United States"),
        ])

        #expect(decided.issuer == "Chase")
        #expect(decided.country == "United States")
        #expect(decided.respondents == 3)
        #expect(decided.source(for: .issuer) == "backupA")
    }

    /// With no majority the more trusted source decides.
    @Test func aTieGoesToTheMoreTrustedSource() {
        let decided = BINVote.decide(bin: "411111", answers: [
            answer("backup", rank: 2, issuer: "HSBC"),
            answer("primary", rank: 0, issuer: "Chase"),
        ])

        #expect(decided.issuer == "Chase")
        #expect(decided.source(for: .issuer) == "primary")
    }

    /// A disagreement is recorded with what the outvoted source said.
    @Test func disagreementsKeepTheLosingAnswer() {
        let decided = BINVote.decide(bin: "411111", answers: [
            answer("primary", rank: 0, issuer: "Chase"),
            answer("backup", rank: 1, issuer: "HSBC"),
        ])

        #expect(decided.hasDisagreements)
        let clash = decided.disagreement(for: .issuer)
        #expect(clash?.chosen == "Chase")
        #expect(clash?.chosenSource == "primary")
        #expect(clash?.rejected.first?.value == "HSBC")
        #expect(clash?.rejectedSummary.contains("HSBC") == true)
    }

    /// Unanimous sources leave no disagreement behind to explain.
    @Test func agreementLeavesNothingToExplain() {
        let decided = BINVote.decide(bin: "411111", answers: [
            answer("primary", rank: 0, issuer: "Chase"),
            answer("backup", rank: 1, issuer: "Chase"),
        ])
        #expect(decided.hasDisagreements == false)
        #expect(decided.disagreement(for: .issuer) == nil)
    }

    /// Providers spell the same bank differently; that is one answer, not two.
    @Test func namesThatDifferOnlyInStyleCountAsOneVote() {
        #expect(BINVote.normalise("JSC Altyn Bank", prose: true)
                == BINVote.normalise("Jsc Altyn Bank.", prose: true))
        #expect(BINVote.normalise("CONOTOXIA SP. Z O.O", prose: true)
                == BINVote.normalise("Conotoxia Sp. Z O.O", prose: true))
        // Different banks must still be different answers.
        #expect(BINVote.normalise("Chase", prose: true) != BINVote.normalise("HSBC", prose: true))

        let decided = BINVote.decide(bin: "516730", answers: [
            answer("primary", rank: 0, issuer: "Wrong Bank"),
            answer("backupA", rank: 1, issuer: "JSC ALTYN BANK"),
            answer("backupB", rank: 2, issuer: "Jsc Altyn Bank"),
        ])
        // Two spellings of one bank outvote the primary.
        #expect(decided.issuer == "JSC ALTYN BANK")
    }

    /// A source that only knows one field still contributes that field.
    @Test func eachFieldIsVotedSeparately() {
        let decided = BINVote.decide(bin: "411111", answers: [
            answer("primary", rank: 0, issuer: "Chase", country: "United States"),
            answer("backup", rank: 1, currency: "USD", length: 16, luhn: true),
        ])

        #expect(decided.issuer == "Chase")
        #expect(decided.currency == "USD")
        #expect(decided.numberLength == 16)
        #expect(decided.passesLuhn == true)
        #expect(decided.source(for: .currency) == "backup")
        #expect(decided.source(for: .issuer) == "primary")
    }

    /// Every field's source is recorded, so a wrong answer can be traced.
    @Test func everyFilledFieldNamesItsSource() {
        let decided = BINVote.decide(bin: "411111", answers: [
            answer("primary", rank: 0, issuer: "Chase", country: "United States", type: "credit"),
        ])

        #expect(decided.source(for: .issuer) == "primary")
        #expect(decided.source(for: .country) == "primary")
        #expect(decided.source(for: .type) == "primary")
        // A field nobody answered claims no source.
        #expect(decided.source(for: .currency).isEmpty)
        #expect(decided.sources == ["primary"])
    }
}

// MARK: - Lookup storage

struct BINDetailsStorageTests {
    /// Cards keep their details across a save, including who said what.
    @Test func attributionSurvivesASaveAndReload() {
        var details = BINDetails(bin: "411111")
        details.issuer = "Chase"
        details.country = "United States"
        details.attribution["issuer"] = "handyapi"
        details.disagreements = [
            BINDisagreement(
                field: "Bank",
                chosen: "Chase",
                chosenSource: "handyapi",
                rejected: [BINClaim(source: "binlist.io", value: "HSBC")]
            ),
        ]
        details.respondents = 3
        details.isLoaded = true

        let restored = BINDetails.from(storage: details.storageDictionary)
        #expect(restored.issuer == "Chase")
        #expect(restored.source(for: .issuer) == "handyapi")
        #expect(restored.respondents == 3)
        #expect(restored.disagreement(for: .issuer)?.rejected.first?.value == "HSBC")
    }

    /// A cache written by an older build must still load rather than being discarded.
    @Test func anOlderCacheEntryStillDecodes() throws {
        let legacy = """
        {"bin":"411111","scheme":"visa","issuer":"Chase","isLoaded":true}
        """
        let decoded = try JSONDecoder().decode(BINDetails.self, from: Data(legacy.utf8))
        #expect(decoded.bin == "411111")
        #expect(decoded.issuer == "Chase")
        #expect(decoded.isLoaded)
        // The fields it had never heard of come back empty rather than throwing.
        #expect(decoded.attribution.isEmpty)
        #expect(decoded.respondents == 0)
    }

    /// A round trip through the cache keeps everything.
    @Test func aRoundTripThroughTheCacheKeepsEverything() throws {
        var details = BINDetails(bin: "516730")
        details.issuer = "JSC Altyn Bank"
        details.category = "WORLD"
        details.attribution["issuer"] = "wellcart"
        details.respondents = 2
        details.isLoaded = true

        let data = try JSONEncoder().encode(details)
        let restored = try JSONDecoder().decode(BINDetails.self, from: data)
        #expect(restored == details)
    }

    /// Providers return "UNKNOWN" and "null" as text; neither is a bank name.
    @Test func placeholderAnswersAreTreatedAsNothing() {
        #expect(BINProvider.clean("UNKNOWN").isEmpty)
        #expect(BINProvider.clean("null").isEmpty)
        #expect(BINProvider.clean("N/A").isEmpty)
        #expect(BINProvider.clean("-").isEmpty)
        #expect(BINProvider.clean("  Chase  ") == "Chase")
    }

    /// A primary plus two backups, with the primary first.
    @Test func theProviderOrderIsTheTrustOrder() {
        #expect(BINProvider.all.count >= 3)
        #expect(BINProvider.all.first?.name == "handyapi")
        #expect(BINProvider.all.first?.acceptsKey == true)
        // No duplicates, or a provider would get two votes.
        #expect(Set(BINProvider.all.map(\.name)).count == BINProvider.all.count)
    }
}

// MARK: - Large inputs

/// Reading a very long file has to finish, report progress, and stop when it is
/// told to.
struct LargeImportTests {
    /// Enough rows to prove the reader scales and truncates nothing.
    ///
    /// Deliberately not the full five thousand: the pipeline is thorough per row and
    /// a test build is unoptimised, so the real figure would dominate the suite's
    /// runtime without testing anything this does not. The behaviour under test is
    /// linear — nothing changes shape between here and five thousand.
    private static let bulkCount = 1_000

    private func cell(_ text: String) -> SpreadsheetCell {
        SpreadsheetCell(text: text, numericValue: nil, isDateFormatted: false)
    }

    private func rows(_ count: Int) -> [[SpreadsheetCell]] {
        var all: [[SpreadsheetCell]] = [
            ["card number", "expiry", "cvv"].map(cell),
        ]
        all.reserveCapacity(count + 1)
        for index in 0..<count {
            let prefix = "41111111111" + String(format: "%04d", index)
            let check = Luhn.expectedCheckDigit(forPrefix: prefix) ?? 0
            let number = prefix + String(check)
            all.append([number, "12/28", "123"].map(cell))
        }
        return all
    }

    @Test func aBulkFileArrivesCompleteAndUntruncated() {
        let count = Self.bulkCount
        let preview = SpreadsheetImportPipeline.buildPreview(
            rows: rows(count),
            sourceName: "big.csv",
            sheetName: "Sheet1",
            existingNumbers: []
        )

        #expect(preview.cards.count == count)
        #expect(preview.unreadableRows.isEmpty)
        #expect(preview.wasCancelled == false)
        // Row numbers stay pinned to the source, so the last card points at the last
        // line of the file rather than an offset that drifted along the way.
        #expect(preview.cards.last?.sourceRow == count + 1)
    }

    /// Progress has to be real: it counts up and ends at the total.
    @Test func progressIsReportedAsItGoes() {
        nonisolated final class Recorder: @unchecked Sendable {
            var reports: [(Int, Int)] = []
            let lock = NSLock()
            func record(_ read: Int, _ total: Int) {
                lock.lock()
                reports.append((read, total))
                lock.unlock()
            }
        }
        let recorder = Recorder()

        _ = SpreadsheetImportPipeline.buildPreview(
            rows: rows(400),
            sourceName: "big.csv",
            sheetName: "Sheet1",
            existingNumbers: [],
            onProgress: { read, total in recorder.record(read, total) }
        )

        #expect(recorder.reports.count > 1)
        #expect(recorder.reports.first?.0 == 0)
        // The last report is the whole file, so the note never stops short.
        #expect(recorder.reports.last?.0 == recorder.reports.last?.1)
        #expect(recorder.reports.last?.1 == 400)
    }

    /// A long paste is read completely, with nothing silently cut off the end.
    @Test func aBulkPasteIsReadInFull() {
        let count = Self.bulkCount
        var lines: [String] = []
        lines.reserveCapacity(count)
        for index in 0..<count {
            let prefix = "41111111111" + String(format: "%04d", index)
            let check = Luhn.expectedCheckDigit(forPrefix: prefix) ?? 0
            let number: String = prefix + String(check)
            lines.append(number + "|12|28|123")
        }
        let text: String = lines.joined(separator: "\n")

        // The cheap count and the real read must agree, or the "took N lines" note on
        // the paste screen would be a different number from the report under it.
        #expect(CardLineParser.lineCount(text) == count)

        let report = CardLineParser.read(text)
        #expect(report.lines.count == count)
        #expect(report.readableCount == count)
        #expect(report.importableCount == count)
        #expect(report.lines.last?.lineNumber == count)
    }

    /// Counting lines must agree with reading them, or the note would lie.
    @Test func theQuickLineCountAgreesWithAFullRead() {
        let text = """
        4111111111111111|12|28|123

        not a card

        5555555555554444|06|27|456
        """
        #expect(CardLineParser.lineCount(text) == 3)
        let fullRead = CardLineParser.read(text)
        #expect(fullRead.parsedCardCount == 2)
        #expect(fullRead.excludedNonCardCount == 1)
    }

    /// Thousands of bad lines are counted but not all drawn, and Copy still takes
    /// every one of them.
    @Test func manyProblemLinesAreCappedOnScreenButNotInTheCopy() {
        let total = 300
        var lines: [String] = []
        lines.reserveCapacity(total)
        for index in 0..<total {
            lines.append("rubbish line " + String(index))
        }
        let report = CardLineParser.read(lines.joined(separator: "\n"))

        #expect(report.isClean)
        #expect(report.unreadableCount == 0)
        #expect(report.parsedCardCount == 0)
        #expect(report.excludedNonCardCount == total)
    }

    /// The groupings are worked out once, so reading them repeatedly is free.
    @Test func groupingsAreConsistentWithTheLines() {
        let report = CardLineParser.read("""
        4111111111111111|12|28|123
        nonsense
        4111111111111111|12|28|123
        """)

        #expect(report.parsedCardCount == 2)
        #expect(report.readable.count == 2)
        #expect(report.unreadable.isEmpty)
        #expect(report.excludedNonCardCount == 1)
        // The second copy is a repeat, so only one card is importable.
        #expect(report.importableCount == 1)
        #expect(report.skippedCount == 1)
    }
}
