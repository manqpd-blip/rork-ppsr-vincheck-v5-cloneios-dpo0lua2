//
//  EpicRegressionTests.swift
//  PPSRVINCheckV2Tests
//
//  E10 must-have regression guards that do not need UI.
//

import Foundation
import Testing
@testable import PPSRVINCheckV2

// MARK: - Unmask + redaction policy

struct EpicUnmaskPolicyTests {
    @Test func cardDigitsMaskedReturnsFullGroupedPAN() {
        let shown = CardDigits.masked("5555555555554444")
        #expect(shown == "5555 5555 5555 4444")
        #expect(!shown.contains("•"))
        #expect(!shown.contains("*"))
    }

    @Test func payWayExportRedactionScrubsPANAndCVV() {
        // Operator UI shows full CHD; shared PayWay dumps still scrub.
        let body = #"{"cardNumber":"4111111111111111","cvv":"123","securityCode":"999"}"#
        let redacted = PayWayRedaction.redactCardData(in: body)
        #expect(!redacted.contains("4111111111111111"))
        #expect(redacted.contains(PayWayRedaction.panPlaceholder))
        #expect(redacted.contains(PayWayRedaction.cvvPlaceholder))
    }
}

// MARK: - Money unclear gate

@MainActor
struct EpicMoneyUnclearGateTests {
    /// Minimal service that would succeed if ever called — the gate must stop it.
    private actor GateProbeMoney: MoneyServicing {
        private(set) var chargeCalls = 0

        func charge(
            accountCode: String,
            amount: String,
            externalID: String,
            description: String
        ) async -> PayAdvantageMoneyResult {
            chargeCalls += 1
            return .succeeded(
                MoneyReceipt(authorizationCode: "A1", paymentCode: "P1", amountCaptured: amount)
            )
        }

        func hold(
            accountCode: String,
            amount: String,
            externalID: String,
            description: String
        ) async -> PayAdvantageMoneyResult {
            .notAttempted(reason: "unused")
        }

        func capture(authorizationCode: String, amount: String) async -> PayAdvantageMoneyResult {
            .notAttempted(reason: "unused")
        }

        func release(authorizationCode: String) async -> PayAdvantageMoneyResult {
            .notAttempted(reason: "unused")
        }

        func checkMoneyStatus(
            authorizationCode: String?,
            paymentCode: String?,
            externalID: String,
            kind: MoneyRequestKind
        ) async -> PayAdvantageMoneyResult {
            .undetermined(reason: "unused")
        }
    }

    private func makeTempLedgerDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("epic-money-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func seedUnclearCharge(in directory: URL, cardID: String) throws {
        let unclear = MoneyActionRecord(
            cardID: cardID,
            kind: .charge,
            outcome: .undetermined,
            amount: "25.00",
            externalID: "epic-ref-\(UUID().uuidString)",
            message: "the service did not answer"
        )
        let data = try JSONSerialization.data(withJSONObject: [unclear.storageDictionary()])
        try data.write(to: directory.appendingPathComponent("money_actions_v1.json"), options: .atomic)
    }

    private func makeCard(id: String = "epic-card") -> TestCard {
        let card = TestCard(
            number: "4631770080000000",
            expiryMonth: "09",
            expiryYear: "30",
            cvv: "123"
        )
        card.overrideId(id)
        var billing = BillingAddress()
        billing.payPrice = "25.00"
        card.billing = billing
        card.tokenisation = TokenisationRecord.make(
            cardID: card.id,
            number: card.number,
            brand: "Visa",
            formattedExpiry: "09/30",
            externalID: "tok-epic",
            outcome: .tokenised,
            accountCode: "YBRU6A"
        )
        return card
    }

    @Test func hasUnclearActionReadsSeededUndeterminedRow() throws {
        let directory = try makeTempLedgerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try seedUnclearCharge(in: directory, cardID: "epic-card")

        let ledger = MoneyLedger(directory: directory)
        #expect(ledger.hasUnclearAction(for: "epic-card"))
        #expect(!ledger.hasUnclearAction(for: "other-card"))
        #expect(ledger.unclearActions.count == 1)
    }

    @Test func unclearActionGatesASecondCharge() async throws {
        let directory = try makeTempLedgerDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let card = makeCard()
        try seedUnclearCharge(in: directory, cardID: card.id)

        let ledger = MoneyLedger(directory: directory)
        let probe = GateProbeMoney()
        #expect(ledger.hasUnclearAction(for: card.id))

        let blocked = await ledger.charge(card, using: probe)
        #expect(blocked?.outcome == .failed)
        #expect(blocked?.message?.contains("unclear") == true)
        let calls = await probe.chargeCalls
        #expect(calls == 0, "an unclear card must never re-send money")
    }
}

// MARK: - Notch lock wipe

@MainActor
struct EpicNotchQuickStoreTests {
    @Test func clearCardLinesLeavesBrandEmptyString() throws {
        let previous = NotchQuickStore.current
        defer { NotchQuickStore.set(previous) }

        NotchQuickStore.set(
            NotchQuickState(
                newestLine: "4111111111111111|01|29|123",
                visibleLine: "4111 1111 1111 1111|01|29|123",
                brand: "Visa",
                workingCount: 2,
                standbyRaised: true,
                untestedCount: 1
            )
        )
        #expect(NotchQuickStore.current.brand == "Visa")

        NotchQuickStore.clearCardLines()
        let cleared = NotchQuickStore.current
        #expect(cleared.brand == "")
        #expect(cleared.newestLine == "")
        #expect(cleared.visibleLine == "")
        // Counts / standby are not card lines — leave them alone.
        #expect(cleared.workingCount == 2)
        #expect(cleared.standbyRaised == true)
        #expect(cleared.untestedCount == 1)
    }
}

// MARK: - Shared import lock wipe

struct EpicSharedImportInboxTests {
    @Test func clearAllRemovesPendingFiles() throws {
        try #require(AppGroup.containerURL != nil)

        let stored = try SharedImportInbox.store(
            data: Data("4111111111111111|12|29|123\n".utf8),
            originalName: "lock-wipe-probe.csv"
        )
        #expect(SharedImportInbox.pending().contains(where: { $0.id == stored.id }))

        SharedImportInbox.clearAll()
        #expect(SharedImportInbox.pending().isEmpty)
    }
}

// MARK: - App lock phrase (DEBUG only)

struct EpicAppLockPhraseTests {
    #if DEBUG
    @Test func debugPhraseStillMatches() {
        #expect(AppLockState.matches("sitch"))
        #expect(AppLockState.matches(" SITCH "))
        #expect(!AppLockState.matches("other"))
    }
    #else
    @Test func releaseBuildHasNoPhraseAPI() {
        // `AppLockState.matches` is compiled out of Release — production unlock
        // is LocalAuthentication only. This empty test documents that contract.
        #expect(Bool(true))
    }
    #endif
}

// MARK: - Deep links

struct EpicRunDeepLinkTests {
    @Test func deepLinksRequirePpsrScheme() throws {
        let run = try #require(RunDeepLink.activeRun)
        let last = try #require(RunDeepLink.lastRun)
        let list = try #require(RunDeepLink.oneTapList)

        #expect(run.scheme == "ppsr")
        #expect(last.scheme == "ppsr")
        #expect(list.scheme == "ppsr")

        #expect(RunDeepLink.isActiveRun(run))
        #expect(RunDeepLink.isLastRun(last))
        #expect(RunDeepLink.isOneTapList(list))

        let https = try #require(URL(string: "https://example.com/run"))
        #expect(!RunDeepLink.isActiveRun(https))
        #expect(!RunDeepLink.isLastRun(https))
        #expect(!RunDeepLink.isOneTapList(https))

        let wrongScheme = try #require(URL(string: "https://run"))
        #expect(!RunDeepLink.isActiveRun(wrongScheme))
    }
}
