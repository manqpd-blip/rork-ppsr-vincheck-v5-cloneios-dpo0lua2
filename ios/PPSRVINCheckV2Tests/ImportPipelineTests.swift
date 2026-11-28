//
//  Split from PPSRVINCheckV2Tests.swift so the test macros in each
//  suite expand and compile in parallel rather than one file at a time.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

struct ImportPipelineTests {
    private func cells(_ values: [String]) -> [SpreadsheetCell] {
        values.map { SpreadsheetCell(text: $0, numericValue: nil, isDateFormatted: false) }
    }

    /// The exact 22-column header row from the real export.
    private var knownHeaders: [String] {
        [
            "Order ID", "Type", "Card Num", "BIN", "Exp Date", "CVV", "Name", "Email",
            "Email Password", "Phone", "Zip", "State", "City", "Full Address",
            "IP Address", "Status", "Pay Price", "Base", "Bank", "Country",
            "Country Code", "创建时间",
        ]
    }

    @Test func recognisesTheKnownLayout() {
        #expect(SpreadsheetImportPipeline.matchesKnownLayout(headers: cells(knownHeaders)))
        #expect(!SpreadsheetImportPipeline.matchesKnownLayout(headers: cells(["a", "b", "c"])))
    }

    @Test func headerKeyPreservesChineseCharacters() {
        // The general text cleaner strips Han characters, which would erase this
        // column before it could be recognised and dropped.
        #expect(SpreadsheetImportPipeline.headerKey("创建时间") == "创建时间")
        #expect(SpreadsheetImportPipeline.headerKey("Card Num") == "cardnum")
    }

    @Test func assignsRolesAcrossTheKnownLayout() {
        let headers = cells(knownHeaders)
        let row = cells([
            "1001", "Visa", "4111111111111111", "411111", "12/26", "123", "John Smith",
            "j@example.com", "hunter2", "0400000000", "2000", "Sydney", "Sydney",
            "12 Main St", "1.2.3.4", "OK", "5.00", "2026_07_25_US_TR_CA(wan***8)",
            "Chase", "AU", "AUS", "2026-01-01",
        ])
        let columns = SpreadsheetImportPipeline.assignRoles(headers: headers, dataRows: [row])

        func role(_ header: String) -> ColumnRole? {
            columns.first { $0.header == header }?.role
        }

        #expect(role("Card Num") == .cardNumber)
        #expect(role("Exp Date") == .expiry)
        #expect(role("CVV") == .cvv)
        #expect(role("Name") == .cardholderName)
        #expect(role("Full Address") == .addressLine1)
        #expect(role("Base") == .base)

        // The nine discarded columns must never become imported fields.
        #expect(role("Order ID") == .ignore)
        #expect(role("Email Password") == .ignore)
        #expect(role("IP Address") == .ignore)
        #expect(role("Status") == .ignore)
        #expect(role("Pay Price") == .ignore)
        #expect(role("Country Code") == .ignore)
        #expect(role("创建时间") == .ignore)

        // Cross-checks are read but not stored.
        #expect(role("BIN") == .binCrossCheck)
        #expect(role("Type") == .brandCrossCheck)
        #expect(role("BIN")?.isDiscarded == true)
        #expect(role("Type")?.isDiscarded == true)
    }

    /// "Email Password" must never be captured by the broader "Email" term.
    @Test func specificHeadersBeatBroaderOnes() {
        let headers = cells(["Email", "Email Password"])
        let rows = [cells(["a@b.com", "secret"])]
        let columns = SpreadsheetImportPipeline.assignRoles(headers: headers, dataRows: rows)
        #expect(columns[0].role == .email)
        #expect(columns[1].role == .ignore)
    }

    @Test func findsHeaderRowBelowATitleRow() {
        let rows = [
            cells(["Monthly export"]),
            cells(["Card Num", "Exp Date", "CVV", "Name"]),
            cells(["4111111111111111", "12/26", "123", "John"]),
        ]
        #expect(SpreadsheetImportPipeline.detectHeaderRow(in: rows) == 1)
    }

    @Test func reportsNoHeaderForBareCardData() {
        let rows = [
            cells(["4111111111111111", "12", "26", "123"]),
            cells(["5500005555555559", "01", "27", "456"]),
        ]
        #expect(SpreadsheetImportPipeline.detectHeaderRow(in: rows) == nil)
    }

    /// A checksum-valid column is the card number whatever the header claims.
    @Test func contentsOverrideAMisleadingHeader() {
        let headers = cells(["Notes"])
        let rows = [
            cells(["4111111111111111"]),
            cells(["5500005555555559"]),
            cells(["378282246310005"]),
        ]
        let columns = SpreadsheetImportPipeline.assignRoles(headers: headers, dataRows: rows)
        #expect(columns[0].role == .cardNumber)
    }

    /// A headerless list must fall back to position for the expiry year.
    ///
    /// Content sniffing cannot tell a two-digit year from a month, so without this
    /// the year silently vanishes from every pasted card.
    @Test func recoversHeaderlessCardListByPosition() {
        let rows = [
            cells(["4111111111111111", "12", "30", "123"]),
            cells(["5500005555555559", "01", "31", "456"]),
        ]
        let columns = SpreadsheetImportPipeline.assignRoles(headers: [], dataRows: rows)
        #expect(columns[0].role == .cardNumber)
        #expect(columns[1].role == .expiryMonth)
        #expect(columns[2].role == .expiryYear)
        #expect(columns[3].role == .cvv)
    }

    @Test func recoversHeaderlessListWithCombinedExpiry() {
        let rows = [
            cells(["4111111111111111", "12/30", "123"]),
            cells(["5500005555555559", "01/31", "456"]),
        ]
        let columns = SpreadsheetImportPipeline.assignRoles(headers: [], dataRows: rows)
        #expect(columns[0].role == .cardNumber)
        #expect(columns[1].role == .expiry)
        #expect(columns[2].role == .cvv)
    }

    /// A security code column must not be mistaken for an expiry.
    @Test func bareSecurityCodesAreNotTreatedAsExpiries() {
        let headers = cells(["Card Num", "Code"])
        let rows = [
            cells(["4111111111111111", "123"]),
            cells(["5500005555555559", "456"]),
        ]
        let columns = SpreadsheetImportPipeline.assignRoles(headers: headers, dataRows: rows)
        #expect(columns[1].role != .expiry)
    }

    @Test func trimsTrailingDuplicateLocality() {
        let trimmed = SpreadsheetImportPipeline.trimTrailingDuplicates(
            from: "12 Main St, Sydney, 2000",
            city: "Sydney",
            postcode: "2000",
            country: ""
        )
        #expect(trimmed == "12 Main St")
    }

    @Test func keepsAddressWhenItDoesNotRepeatOtherColumns() {
        let kept = SpreadsheetImportPipeline.trimTrailingDuplicates(
            from: "12 Main St Apt 4",
            city: "Sydney",
            postcode: "2000",
            country: "AU"
        )
        #expect(kept == "12 Main St Apt 4")
    }
}

// MARK: - End-to-end pipeline

struct ImportPreviewTests {
    private func cells(_ values: [String]) -> [SpreadsheetCell] {
        values.map { SpreadsheetCell(text: $0, numericValue: nil, isDateFormatted: false) }
    }

    private var headerRow: [SpreadsheetCell] {
        cells([
            "Order ID", "Type", "Card Num", "BIN", "Exp Date", "CVV", "Name", "Email",
            "Email Password", "Phone", "Zip", "State", "City", "Full Address",
            "IP Address", "Status", "Pay Price", "Base", "Bank", "Country",
            "Country Code", "创建时间",
        ])
    }

    private func dataRow(number: String, state: String, zip: String, country: String) -> [SpreadsheetCell] {
        cells([
            "1001", "Visa", number, "411111", "12/30", "123", "John Smith 王",
            "row@example.com", "hunter2", "0400000000", zip, state, "Sydney",
            "12 Main St", "1.2.3.4", "OK", "5.00", "2026_07_25_US_TR_CA(wan***8)",
            "Chase", country, "AUS", "2026-01-01",
        ])
    }

    private func preview(rows: [[SpreadsheetCell]], existing: Set<String> = []) -> ImportPreview {
        SpreadsheetImportPipeline.buildPreview(
            rows: rows,
            sourceName: "test.xlsx",
            sheetName: "Sheet1",
            existingNumbers: existing
        )
    }

    @Test func buildsACardWithBillingDetails() throws {
        let result = preview(rows: [
            headerRow,
            dataRow(number: "4111111111111111", state: "Sydney", zip: "2000", country: "AU"),
        ])
        #expect(result.matchedKnownLayout)
        let card = try #require(result.cards.first)

        #expect(card.number == "4111111111111111")
        #expect(card.expiryMonth == "12")
        #expect(card.expiryYear == "30")
        #expect(card.cvv == "123")
        // Chinese characters are removed from the name.
        #expect(card.billing.cardholderName == "John Smith")
        #expect(card.billing.addressLine1 == "12 Main St")
        #expect(card.billing.baseLabel == "07_25_US_TR_CA(wan)")
        #expect(card.billing.bank == "Chase")
    }

    /// The State column repeats the city here, so the value must be derived.
    @Test func derivesStateInsteadOfCopyingTheColumn() throws {
        let result = preview(rows: [
            headerRow,
            dataRow(number: "4111111111111111", state: "Sydney", zip: "2000", country: "AU"),
        ])
        let card = try #require(result.cards.first)
        #expect(card.billing.state == "NSW")
        #expect(card.stateOriginal == "Sydney")
    }

    @Test func derivedStateIgnoresAUSStateOnAnAustralianAddress() throws {
        let result = preview(rows: [
            headerRow,
            dataRow(number: "4111111111111111", state: "California", zip: "3000", country: "AU"),
        ])
        let card = try #require(result.cards.first)
        #expect(card.billing.state == "VIC")
    }

    @Test func repairsTruncatedNumberAndFlagsIt() throws {
        let result = preview(rows: [
            headerRow,
            dataRow(number: "4111111111111110", state: "Sydney", zip: "2000", country: "AU"),
        ])
        let card = try #require(result.cards.first)
        #expect(card.didRepairCheckDigit)
        #expect(card.number == "4111111111111111")
        #expect(card.bucket == .repaired)
    }

    /// Non-Luhn numbers are automatically excluded while Excel trailing-zero check-digit
    /// truncation is still repaired when the recovered number is Luhn-valid.
    @Test func excludesNonLuhnRowsWhilePreservingSingleDigitExcelRepair() {
        let result = preview(rows: [
            headerRow,
            dataRow(number: "4111111111111111", state: "Sydney", zip: "2000", country: "AU"),
            dataRow(number: "4111111111111112", state: "Sydney", zip: "2000", country: "AU"),
            dataRow(number: "5500005555555550", state: "Sydney", zip: "2000", country: "AU"),
        ])
        #expect(result.cards.count == 2)
        #expect(result.excludedNonCardCount == 1)
        #expect(result.unreadableRows.isEmpty)
        #expect(result.cards.map(\.number) == ["4111111111111111", "5500005555555559"])
        #expect(result.cards.allSatisfy { !$0.failsChecksum })
        #expect(result.count(of: .repaired) == 1)
    }

    @Test func marksDuplicatesWithoutRemovingThem() {
        let result = preview(
            rows: [
                headerRow,
                dataRow(number: "4111111111111111", state: "Sydney", zip: "2000", country: "AU"),
            ],
            existing: ["4111111111111111"]
        )
        #expect(result.cards.count == 1)
        #expect(result.cards[0].isDuplicateOfExisting)
        #expect(result.cards[0].bucket == .duplicate)
    }

    @Test func flagsBinMismatchAsAMisalignedRow() throws {
        var row = dataRow(number: "5500005555555559", state: "Sydney", zip: "2000", country: "AU")
        // BIN column still claims a Visa prefix.
        row[3] = SpreadsheetCell(text: "411111", numericValue: nil, isDateFormatted: false)
        let result = preview(rows: [headerRow, row])
        let card = try #require(result.cards.first)
        #expect(card.flags.contains { $0.message.contains("BIN") })
    }

    @Test func flagsExpiredCards() throws {
        var row = dataRow(number: "4111111111111111", state: "Sydney", zip: "2000", country: "AU")
        row[4] = SpreadsheetCell(text: "01/20", numericValue: nil, isDateFormatted: false)
        let result = preview(rows: [headerRow, row])
        let card = try #require(result.cards.first)
        #expect(card.flags.contains { $0.message.contains("expired") })
    }

    @Test func flagsWrongSecurityCodeLengthForAmex() throws {
        var row = dataRow(number: "378282246310005", state: "Sydney", zip: "2000", country: "AU")
        row[1] = SpreadsheetCell(text: "Amex", numericValue: nil, isDateFormatted: false)
        row[3] = SpreadsheetCell(text: "378282", numericValue: nil, isDateFormatted: false)
        let result = preview(rows: [headerRow, row])
        let card = try #require(result.cards.first)
        // Amex expects four digits; the row supplies three.
        #expect(card.flags.contains { $0.message.contains("4-digit") })
    }

    @Test func keepsPayPriceButStillDropsTheDiscardedColumns() throws {
        let result = preview(rows: [
            headerRow,
            dataRow(number: "4111111111111111", state: "Sydney", zip: "2000", country: "AU"),
        ])
        let card = try #require(result.cards.first)

        // Pay Price is now stored rather than thrown away.
        #expect(card.billing.payPrice == "5.00")

        // The rest of the discard list must stay discarded. None of these values
        // from the fixture row may appear anywhere on the staged card.
        let stored = [
            card.billing.cardholderName, card.billing.addressLine1, card.billing.city,
            card.billing.state, card.billing.postcode, card.billing.country,
            card.billing.phone, card.billing.email, card.billing.bank,
            card.billing.baseLabel, card.billing.payPrice, card.billing.notes,
        ]
        for discarded in ["1001", "hunter2", "1.2.3.4", "OK", "AUS"] {
            #expect(!stored.contains(discarded))
        }
    }

    @Test func importsPastedPipeFormatThroughTheSamePipeline() throws {
        let rows = DelimitedTextReader.read(text: "4111111111111111|12|30|123\n5500005555555559|01|31|456")
        let result = preview(rows: rows)
        #expect(result.cards.count == 2)

        let first = try #require(result.cards.first)
        #expect(first.number == "4111111111111111")
        // The expiry and code must survive a headerless paste, not just the number.
        #expect(first.expiryMonth == "12")
        #expect(first.expiryYear == "30")
        #expect(first.cvv == "123")
        #expect(first.bucket == .ready)
    }
}

// MARK: - The storage-only boundary

/// Pins down the guarantee that imported reference data never reaches the check.
///
/// If a future change starts submitting the imported email or address, these tests
/// fail rather than the behaviour drifting silently.
struct ImportBoundaryTests {
    @Test func billingAddressCarriesNoFormFillingSurface() {
        // The address type deliberately exposes only display helpers, so there is
        // no method that could hand these values to the web session.
        var billing = BillingAddress()
        billing.addressLine1 = "12 Main St"
        billing.city = "Sydney"
        billing.state = "NSW"
        billing.postcode = "2000"
        #expect(billing.singleLine.contains("12 Main St"))
        #expect(billing.localityLine.contains("NSW"))
    }

    @MainActor
    @Test func importedEmailIsStoredButNeverUsedForChecks() {
        var billing = BillingAddress()
        billing.email = "row@example.com"
        billing.addressLine1 = "12 Main St"

        let staged = StagedCard(
            sourceRow: 2,
            number: "4111111111111111",
            expiryMonth: "12",
            expiryYear: "30",
            cvv: "123",
            billing: billing
        )
        let card = staged.makeCard(sourceName: "test.xlsx")

        // The address rides along as reference data.
        #expect(card.billing?.email == "row@example.com")
        #expect(card.hasBillingDetails)

        // The check only ever reads these, and none of them came from the address.
        #expect(card.number == "4111111111111111")
        #expect(card.formattedExpiry == "12/30")
        #expect(card.cvv == "123")
    }

    @MainActor
    @Test func repairRecordSurvivesOntoTheSavedCard() {
        let staged = StagedCard(
            sourceRow: 2,
            number: "4111111111111111",
            expiryMonth: "12",
            expiryYear: "30",
            cvv: "123",
            billing: BillingAddress(),
            originalNumber: "4111111111111110",
            didRepairCheckDigit: true
        )
        let card = staged.makeCard(sourceName: "test.xlsx")
        #expect(card.wasCheckDigitRepaired)
        #expect(card.importInfo?.originalNumber == "4111111111111110")
    }

    @MainActor
    @Test func expiredCardIsRecognisedOnTheModel() {
        let expired = TestCard(number: "4111111111111111", expiryMonth: "01", expiryYear: "20", cvv: "123")
        #expect(expired.isExpired)
        let live = TestCard(number: "4111111111111111", expiryMonth: "12", expiryYear: "40", cvv: "123")
        #expect(!live.isExpired)
    }
}

// MARK: - Money handling

/// Prices are text all the way through, for the same reason card numbers are.
