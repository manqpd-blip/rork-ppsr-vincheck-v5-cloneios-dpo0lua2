//
//  Split so the test macros in each suite expand and compile in parallel
//  rather than one large file at a time.
//

import Testing
import Foundation
@testable import PPSRVINCheckV2

// MARK: - Exports

/// Both builders write every chosen field in the chosen order, and a blank value
/// holds its place rather than shifting everything after it.
struct CardExportBuilderTests {
    private func source(
        number: String,
        expiry: String = "12/28",
        cvv: String = "123",
        bank: String = "",
        issuer: String = "",
        country: String = "",
        notes: String = ""
    ) -> CardExportSource {
        var value = CardExportSource()
        value.number = number
        value.expiry = expiry
        value.cvv = cvv
        value.brand = "Visa"
        value.bin = String(number.prefix(6))
        value.status = "Working"
        if !issuer.isEmpty || !country.isEmpty {
            var details = BINDetails(bin: value.bin)
            details.issuer = issuer
            details.country = country
            details.type = "credit"
            details.currency = "USD"
            details.isLoaded = true
            value.details = details
        }
        if !bank.isEmpty || !notes.isEmpty {
            var billing = BillingAddress()
            billing.bank = bank
            billing.notes = notes
            value.billing = billing
        }
        return value
    }

    /// The three fixed fields always lead, in their fixed order.
    @Test func essentialsAlwaysComeFirst() {
        var settings = CardExportSettings()
        settings.toggle(.bank)
        settings.toggle(.country)

        #expect(settings.orderedFields.prefix(3) == [.number, .expiry, .cvv])
        #expect(settings.orderedFields.count == 5)
        // A locked field cannot be turned off, even by asking directly.
        settings.toggle(.number)
        #expect(settings.contains(.number))
    }

    @Test func draggedOrderIsTheOrderWritten() {
        var settings = CardExportSettings()
        settings.extras = [.country, .bank]
        let rows = [source(number: "4111111111111111", issuer: "Chase", country: "United States")]

        let line = CardExportBuilder.singleLine(
            fields: settings.orderedFields,
            rows: rows,
            delimiter: .pipe
        )
        #expect(line == "4111111111111111|12/28|123|United States|Chase")

        settings.extras = [.bank, .country]
        let swapped = CardExportBuilder.singleLine(
            fields: settings.orderedFields,
            rows: rows,
            delimiter: .pipe
        )
        #expect(swapped == "4111111111111111|12/28|123|Chase|United States")
    }

    @Test func spreadsheetWritesAHeaderAndARowPerCard() {
        var settings = CardExportSettings()
        settings.extras = [.bank]
        let rows = [
            source(number: "4111111111111111", issuer: "Chase"),
            source(number: "5555555555554444", issuer: "HSBC"),
        ]

        let csv = CardExportBuilder.spreadsheet(fields: settings.orderedFields, rows: rows)
        let lines = csv.components(separatedBy: "\n")
        #expect(lines.count == 3)
        #expect(lines[0] == "number,expiry,cvv,bank")
        #expect(lines[1] == "4111111111111111,12/28,123,Chase")
        #expect(lines[2] == "5555555555554444,12/28,123,HSBC")
    }

    /// A bank name with a comma in it must not shift every later column.
    @Test func commasInValuesAreQuoted() {
        var settings = CardExportSettings()
        settings.extras = [.bank]
        let rows = [source(number: "4111111111111111", issuer: "Bank of Africa Ghana, Ltd.")]

        let csv = CardExportBuilder.spreadsheet(fields: settings.orderedFields, rows: rows)
        #expect(csv.contains("\"Bank of Africa Ghana, Ltd.\""))
        // Quoted once, so the row still has four fields.
        #expect(csv.components(separatedBy: "\n").count == 2)
    }

    /// A blank field writes as nothing rather than being skipped.
    @Test func blankValuesHoldTheirPlace() {
        var settings = CardExportSettings()
        settings.extras = [.bank, .country, .currency]
        let rows = [source(number: "4111111111111111")]

        let line = CardExportBuilder.singleLine(
            fields: settings.orderedFields,
            rows: rows,
            delimiter: .pipe
        )
        #expect(line == "4111111111111111|12/28|123|||")
        #expect(line.components(separatedBy: "|").count == 6)
    }

    /// The user's own entry wins over the looked-up one, and only one field appears.
    @Test func bankAndCountryPreferTheTypedValue() {
        let both = source(
            number: "4111111111111111",
            bank: "My Bank",
            issuer: "Looked Up Bank",
            country: "Italy"
        )
        #expect(CardExportField.bank.value(from: both) == "My Bank")
        #expect(CardExportField.country.value(from: both) == "Italy")

        let lookedUpOnly = source(number: "4111111111111111", issuer: "Looked Up Bank")
        #expect(CardExportField.bank.value(from: lookedUpOnly) == "Looked Up Bank")
    }

    /// The cardholder's phone and the bank's phone are two different numbers.
    @Test func phoneFieldsStaySeparate() {
        var value = source(number: "4111111111111111")
        var billing = BillingAddress()
        billing.phone = "0400 000 000"
        value.billing = billing
        var details = BINDetails(bin: "411111")
        details.issuerPhone = "1-800-935-9935"
        details.isLoaded = true
        value.details = details

        #expect(CardExportField.cardholderPhone.value(from: value) == "0400 000 000")
        #expect(CardExportField.bankPhone.value(from: value) == "1-800-935-9935")
    }

    @Test func stackedWritesOneFieldPerLineWithABlankLineBetweenCards() {
        var settings = CardExportSettings()
        settings.extras = [.bank]
        let rows = [
            source(number: "4111111111111111", issuer: "Chase"),
            source(number: "5555555555554444", issuer: "HSBC"),
        ]

        let text = CardExportBuilder.stacked(
            fields: settings.orderedFields,
            rows: rows,
            includeLabels: false
        )
        #expect(text == """
        4111111111111111
        12/28
        123
        Chase

        5555555555554444
        12/28
        123
        HSBC
        """)
    }

    @Test func stackedCanLabelEachLine() {
        var settings = CardExportSettings()
        settings.extras = [.bank]
        let rows = [source(number: "4111111111111111", issuer: "Chase")]

        let text = CardExportBuilder.stacked(
            fields: settings.orderedFields,
            rows: rows,
            includeLabels: true
        )
        #expect(text == """
        Card number: 4111111111111111
        Expiry: 12/28
        CVV: 123
        Bank: Chase
        """)
    }

    /// A note with a line break in it must not split one card into two.
    @Test func newlinesInValuesCannotBreakALineFormat() {
        var settings = CardExportSettings()
        settings.extras = [.notes]
        let rows = [source(number: "4111111111111111", notes: "first\nsecond")]

        let line = CardExportBuilder.singleLine(
            fields: settings.orderedFields,
            rows: rows,
            delimiter: .pipe
        )
        #expect(!line.contains("\n"))

        let stacked = CardExportBuilder.stacked(
            fields: settings.orderedFields,
            rows: rows,
            includeLabels: false
        )
        #expect(stacked.components(separatedBy: "\n").count == 4)
    }

    /// A value containing the chosen separator would otherwise invent a column.
    @Test func theSeparatorIsStrippedFromValues() {
        var settings = CardExportSettings()
        settings.extras = [.notes]
        let rows = [source(number: "4111111111111111", notes: "a|b")]

        let line = CardExportBuilder.singleLine(
            fields: settings.orderedFields,
            rows: rows,
            delimiter: .pipe
        )
        #expect(line.components(separatedBy: "|").count == 4)
    }

    @Test func delimitersAndFilenamesFollowTheChosenShape() {
        var settings = CardExportSettings()
        settings.shape = .spreadsheet
        let csvName = CardExportBuilder.filename(mode: .custom, settings: settings, stamp: "x")
        #expect(csvName.hasSuffix(".csv"))

        settings.shape = .singleLine
        settings.delimiter = .tab
        let txtName = CardExportBuilder.filename(mode: .custom, settings: settings, stamp: "x")
        #expect(txtName.hasSuffix(".txt"))
        #expect(CardExportDelimiter.tab.character == "\t")

        let stackedName = CardExportBuilder.filename(mode: .stacked, settings: settings, stamp: "x")
        #expect(stackedName.contains("stacked"))
    }

    /// Every catalogue field must render for a card that knows nothing.
    @Test func everyFieldSurvivesAnEmptyCard() {
        let bare = CardExportSource()
        for field in CardExportField.allCases {
            // No crash, and never the word "nil" leaking into a file.
            #expect(!field.value(from: bare).contains("nil"))
            #expect(!field.columnName.isEmpty)
            #expect(!field.title.isEmpty)
        }
        // An untested card has no success rate rather than a misleading 0%.
        #expect(CardExportField.successRate.value(from: bare).isEmpty)
    }

    /// Five thousand cards must build without falling over.
    @Test func aFiveThousandCardExportBuildsCompletely() {
        var settings = CardExportSettings()
        settings.extras = [.bank, .country, .cardType]
        var rows: [CardExportSource] = []
        rows.reserveCapacity(5_000)
        for index in 0..<5_000 {
            let number: String = "411111111111" + String(format: "%04d", index)
            let issuer: String = "Bank " + String(index % 50)
            rows.append(source(number: number, issuer: issuer, country: "United States"))
        }

        let csv = CardExportBuilder.spreadsheet(fields: settings.orderedFields, rows: rows)
        // A header plus one row per card, and no row lost along the way.
        #expect(csv.components(separatedBy: "\n").count == 5_001)

        let stacked = CardExportBuilder.stacked(
            fields: settings.orderedFields,
            rows: rows,
            includeLabels: false
        )
        // Six fields per card, separated by one blank line.
        #expect(stacked.components(separatedBy: "\n\n").count == 5_000)
        #expect(stacked.components(separatedBy: "\n").count == 5_000 * 6 + 4_999)
    }
}

// MARK: - Export memory

struct CardExportSettingsTests {
    @Test func theTwoModesRememberSeparately() {
        var custom = CardExportSettings()
        custom.extras = [.bank]
        custom.shape = .singleLine
        CardExportStore.save(custom, for: .custom)

        var stacked = CardExportSettings()
        stacked.extras = [.country, .payPrice]
        stacked.includeLabels = true
        CardExportStore.save(stacked, for: .stacked)

        #expect(CardExportStore.load(.custom).extras == [.bank])
        #expect(CardExportStore.load(.custom).shape == .singleLine)
        #expect(CardExportStore.load(.stacked).extras == [.country, .payPrice])
        #expect(CardExportStore.load(.stacked).includeLabels == true)

        // Resetting one leaves the other alone.
        CardExportStore.save(CardExportSettings(), for: .custom)
        #expect(CardExportStore.load(.custom).extras.isEmpty)
        #expect(CardExportStore.load(.stacked).extras == [.country, .payPrice])
    }
}
