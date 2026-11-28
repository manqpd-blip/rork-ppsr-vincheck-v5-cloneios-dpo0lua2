import Foundation

/// A single parsed cell, carrying enough context to undo Excel's mangling.
///
/// The raw stored text is kept separately from the display text because a card
/// number must be read exactly as stored, never reformatted.
nonisolated struct SpreadsheetCell: Sendable {
    let text: String
    /// Present when the cell was stored as a number rather than text.
    let numericValue: Double?
    /// True when a numeric cell carries a date or time number format, which is how
    /// an expiry typed as `12/26` betrays that Excel converted it to a real date.
    let isDateFormatted: Bool

    static let empty = SpreadsheetCell(text: "", numericValue: nil, isDateFormatted: false)

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

nonisolated struct SpreadsheetSheet: Sendable, Identifiable {
    let id: Int
    let name: String
    let rows: [[SpreadsheetCell]]

    /// Rows that contain at least one non-empty cell.
    var populatedRowCount: Int {
        rows.filter { row in row.contains { !$0.isEmpty } }.count
    }
}

nonisolated enum SpreadsheetReadError: LocalizedError {
    case notAZipContainer
    case legacyExcelFormat
    case appleNumbersFormat
    case missingWorkbook
    case noSheets
    case unreadableText

    var errorDescription: String? {
        switch self {
        case .notAZipContainer:
            "This file is not a readable Excel workbook."
        case .legacyExcelFormat:
            "This is an older .xls file. Open it in Excel and re-save as .xlsx, or export as CSV."
        case .appleNumbersFormat:
            "Numbers files are not supported. In Numbers, use Export To and choose Excel or CSV."
        case .missingWorkbook:
            "The workbook is missing its main sheet index and cannot be read."
        case .noSheets:
            "This workbook has no sheets with any data in them."
        case .unreadableText:
            "The text in this file could not be decoded."
        }
    }
}

/// Reads `.xlsx` workbooks without any third-party dependency.
nonisolated enum XLSXReader {
    /// Parses every sheet in a workbook, in the order Excel shows them.
    static func read(data: Data) throws -> [SpreadsheetSheet] {
        try assertNotUnsupportedFormat(data)

        guard let archive = ZIPArchive(data: data) else {
            throw SpreadsheetReadError.notAZipContainer
        }

        let sharedStrings = archive.data(for: "xl/sharedStrings.xml")
            .map { SharedStringsParser.parse($0) } ?? []
        let styles = archive.data(for: "xl/styles.xml")
            .map { StylesParser.parse($0) } ?? StylesParser.Result(dateFormattedStyleIndices: [])

        guard let workbookData = archive.data(for: "xl/workbook.xml") else {
            throw SpreadsheetReadError.missingWorkbook
        }
        let references = WorkbookParser.parse(workbookData)
        let relationships = archive.data(for: "xl/_rels/workbook.xml.rels")
            .map { RelationshipsParser.parse($0) } ?? [:]

        var sheets: [SpreadsheetSheet] = []
        for (index, reference) in references.enumerated() {
            guard let path = resolvePath(
                for: reference,
                relationships: relationships,
                archive: archive,
                fallbackIndex: index
            ), let sheetData = archive.data(for: path) else { continue }

            let rows = SheetParser.parse(
                sheetData,
                sharedStrings: sharedStrings,
                dateFormattedStyleIndices: styles.dateFormattedStyleIndices
            )
            sheets.append(SpreadsheetSheet(id: index, name: reference.name, rows: rows))
        }

        guard !sheets.isEmpty else { throw SpreadsheetReadError.noSheets }
        return sheets
    }

    /// Rejects lookalike formats early with advice rather than a parse failure.
    private static func assertNotUnsupportedFormat(_ data: Data) throws {
        // Legacy .xls is an OLE2 compound file, identified by this fixed header.
        let ole2Signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
        if data.count >= ole2Signature.count, Array(data.prefix(ole2Signature.count)) == ole2Signature {
            throw SpreadsheetReadError.legacyExcelFormat
        }
        // A Numbers document is also a ZIP, so it is distinguished by its contents.
        if let archive = ZIPArchive(data: data),
           archive.entryNames.contains(where: { $0.hasPrefix("Index/") || $0.hasSuffix(".iwa") }) {
            throw SpreadsheetReadError.appleNumbersFormat
        }
    }

    /// Maps a workbook sheet reference onto its part path inside the archive.
    private static func resolvePath(
        for reference: WorkbookParser.SheetReference,
        relationships: [String: String],
        archive: ZIPArchive,
        fallbackIndex: Int
    ) -> String? {
        if let relationshipID = reference.relationshipID, let target = relationships[relationshipID] {
            let normalised = target.hasPrefix("/")
                ? String(target.dropFirst())
                : (target.hasPrefix("xl/") ? target : "xl/" + target)
            if archive.entryNames.contains(normalised) { return normalised }
        }
        // Some generators omit relationships entirely, in which case the
        // conventional numbering is the only way through.
        let conventional = "xl/worksheets/sheet\(fallbackIndex + 1).xml"
        return archive.entryNames.contains(conventional) ? conventional : nil
    }
}

// MARK: - workbook.xml

private nonisolated final class WorkbookParser: NSObject, XMLParserDelegate {
    struct SheetReference {
        let name: String
        let relationshipID: String?
    }

    private var references: [SheetReference] = []

    static func parse(_ data: Data) -> [SheetReference] {
        let handler = WorkbookParser()
        let parser = XMLParser(data: data)
        parser.delegate = handler
        parser.parse()
        return handler.references
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        guard elementName == "sheet" else { return }
        let name = attributeDict["name"] ?? "Sheet \(references.count + 1)"
        // The namespace prefix on the relationship attribute varies between
        // producers, so both spellings are accepted.
        let relationshipID = attributeDict["r:id"] ?? attributeDict["id"]
        references.append(SheetReference(name: name, relationshipID: relationshipID))
    }
}

// MARK: - workbook.xml.rels

private nonisolated final class RelationshipsParser: NSObject, XMLParserDelegate {
    private var map: [String: String] = [:]

    static func parse(_ data: Data) -> [String: String] {
        let handler = RelationshipsParser()
        let parser = XMLParser(data: data)
        parser.delegate = handler
        parser.parse()
        return handler.map
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        guard elementName == "Relationship",
              let id = attributeDict["Id"],
              let target = attributeDict["Target"] else { return }
        map[id] = target
    }
}

// MARK: - sharedStrings.xml

private nonisolated final class SharedStringsParser: NSObject, XMLParserDelegate {
    private var strings: [String] = []
    private var current = ""
    private var isCapturing = false
    private var phoneticDepth = 0

    static func parse(_ data: Data) -> [String] {
        let handler = SharedStringsParser()
        let parser = XMLParser(data: data)
        parser.delegate = handler
        parser.parse()
        return handler.strings
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        switch elementName {
        case "si":
            current = ""
        case "rPh":
            // Phonetic hints duplicate the value in furigana and would otherwise
            // be concatenated onto the real string.
            phoneticDepth += 1
        case "t":
            isCapturing = phoneticDepth == 0
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard isCapturing else { return }
        current += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "si":
            strings.append(current)
            current = ""
        case "rPh":
            phoneticDepth = max(0, phoneticDepth - 1)
        case "t":
            isCapturing = false
        default:
            break
        }
    }
}

// MARK: - styles.xml

private nonisolated final class StylesParser: NSObject, XMLParserDelegate {
    struct Result: Sendable {
        /// Indices into `cellXfs`, which is what a cell's `s` attribute points at.
        let dateFormattedStyleIndices: Set<Int>
    }

    private var customFormats: [Int: String] = [:]
    private var cellFormatIDs: [Int] = []
    private var isInsideCellXfs = false

    static func parse(_ data: Data) -> Result {
        let handler = StylesParser()
        let parser = XMLParser(data: data)
        parser.delegate = handler
        parser.parse()

        var dateIndices: Set<Int> = []
        for (index, formatID) in handler.cellFormatIDs.enumerated() {
            if ExcelDate.isDateFormat(id: formatID, customCode: handler.customFormats[formatID]) {
                dateIndices.insert(index)
            }
        }
        return Result(dateFormattedStyleIndices: dateIndices)
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        switch elementName {
        case "numFmt":
            if let idText = attributeDict["numFmtId"], let id = Int(idText),
               let code = attributeDict["formatCode"] {
                customFormats[id] = code
            }
        case "cellXfs":
            isInsideCellXfs = true
        case "xf":
            // `xf` also appears under cellStyleXfs, which cells never reference.
            guard isInsideCellXfs else { return }
            let id = Int(attributeDict["numFmtId"] ?? "0") ?? 0
            cellFormatIDs.append(id)
        default:
            break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName == "cellXfs" { isInsideCellXfs = false }
    }
}

// MARK: - worksheet XML

private nonisolated final class SheetParser: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    private let dateFormattedStyleIndices: Set<Int>

    private var rows: [[SpreadsheetCell]] = []
    private var currentRow: [SpreadsheetCell] = []
    private var currentRowIndex = 0

    private var cellType = ""
    private var cellStyleIndex: Int?
    private var cellColumnIndex = 0
    private var valueBuffer = ""
    private var isCapturingValue = false
    private var isInsideFormula = false

    /// Guards against a corrupt reference claiming a runaway column count.
    private static let maximumColumns = 4_096

    /// Guards against a corrupt reference claiming a runaway row count.
    ///
    /// Excel's own ceiling, and the point past which a declared index is a
    /// malformed file rather than a big one. A sheet claiming row 900,000,000
    /// used to be taken at its word and padded out one empty array at a time,
    /// which exhausts memory long before the parse finishes.
    private static let maximumRows = 1_048_576

    private init(sharedStrings: [String], dateFormattedStyleIndices: Set<Int>) {
        self.sharedStrings = sharedStrings
        self.dateFormattedStyleIndices = dateFormattedStyleIndices
        super.init()
    }

    static func parse(
        _ data: Data,
        sharedStrings: [String],
        dateFormattedStyleIndices: Set<Int>
    ) -> [[SpreadsheetCell]] {
        let handler = SheetParser(
            sharedStrings: sharedStrings,
            dateFormattedStyleIndices: dateFormattedStyleIndices
        )
        let parser = XMLParser(data: data)
        parser.delegate = handler
        parser.parse()
        return handler.rows
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        switch elementName {
        case "row":
            currentRow = []
            cellColumnIndex = 0
            // Excel omits entirely empty rows, so the declared index is what keeps
            // later rows aligned with the header. Clamped: a claimed index is
            // only padded up to the format's own ceiling, and anything beyond it
            // simply takes the next position rather than allocating its way
            // there.
            if let reference = attributeDict["r"],
               let index = Int(reference),
               index > 0,
               index <= Self.maximumRows {
                let target = index - 1
                while rows.count < target { rows.append([]) }
                currentRowIndex = target
            } else {
                currentRowIndex = rows.count
            }
        case "c":
            cellType = attributeDict["t"] ?? ""
            cellStyleIndex = attributeDict["s"].flatMap { Int($0) }
            valueBuffer = ""
            // Empty cells are skipped too, so the column letters position each value.
            if let reference = attributeDict["r"],
               let column = Self.columnIndex(fromReference: reference) {
                cellColumnIndex = column
            }
        case "v", "t":
            isCapturingValue = !isInsideFormula
        case "f":
            // A formula's source text is not the cell's value.
            isInsideFormula = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard isCapturingValue else { return }
        valueBuffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "f":
            isInsideFormula = false
        case "v", "t":
            isCapturingValue = false
        case "c":
            appendCurrentCell()
        case "row":
            if currentRowIndex < rows.count {
                rows[currentRowIndex] = currentRow
            } else {
                rows.append(currentRow)
            }
            currentRow = []
        default:
            break
        }
    }

    private func appendCurrentCell() {
        guard cellColumnIndex < Self.maximumColumns else { return }
        while currentRow.count < cellColumnIndex { currentRow.append(.empty) }

        let cell = makeCell()
        if currentRow.count == cellColumnIndex {
            currentRow.append(cell)
        } else {
            currentRow[cellColumnIndex] = cell
        }
        cellColumnIndex += 1
    }

    private func makeCell() -> SpreadsheetCell {
        let raw = valueBuffer

        switch cellType {
        case "s":
            // A shared-string cell stores an index into the string table.
            guard let index = Int(raw.trimmingCharacters(in: .whitespaces)),
                  index >= 0, index < sharedStrings.count else { return .empty }
            return SpreadsheetCell(text: sharedStrings[index], numericValue: nil, isDateFormatted: false)

        case "inlineStr", "str":
            return SpreadsheetCell(text: raw, numericValue: nil, isDateFormatted: false)

        case "b":
            return SpreadsheetCell(
                text: raw.trimmingCharacters(in: .whitespaces) == "1" ? "TRUE" : "FALSE",
                numericValue: nil,
                isDateFormatted: false
            )

        case "e":
            // Error cells such as #REF! carry no usable value.
            return .empty

        case "d":
            return SpreadsheetCell(text: raw, numericValue: nil, isDateFormatted: true)

        default:
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .empty }
            let isDate = cellStyleIndex.map { dateFormattedStyleIndices.contains($0) } ?? false
            // The stored text is kept verbatim so a long number keeps every digit
            // it still has; the Double is only for date-serial conversion.
            return SpreadsheetCell(
                text: trimmed,
                numericValue: Double(trimmed),
                isDateFormatted: isDate
            )
        }
    }

    /// Converts the letters of a cell reference such as `AB12` into a zero-based column.
    static func columnIndex(fromReference reference: String) -> Int? {
        var index = 0
        var sawLetter = false
        for character in reference.uppercased() {
            guard let ascii = character.asciiValue else { break }
            if ascii >= 65 && ascii <= 90 {
                index = index * 26 + Int(ascii - 64)
                sawLetter = true
            } else {
                break
            }
        }
        return sawLetter ? index - 1 : nil
    }
}
