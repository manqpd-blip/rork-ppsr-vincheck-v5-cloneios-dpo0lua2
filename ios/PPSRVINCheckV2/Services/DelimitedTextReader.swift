import Foundation

/// Reads CSV, TSV and pasted text into the same row/cell shape as a workbook.
///
/// Splitting on commas is not good enough: a quoted field may legitimately hold
/// commas, line breaks and escaped quotes, and an address column frequently does.
/// This follows RFC 4180 so a street address containing a comma stays one value.
nonisolated enum DelimitedTextReader {
    /// Candidate delimiters, ordered by how strongly each implies a real format.
    private static let candidateDelimiters: [Character] = ["\t", ",", ";", "|"]

    // MARK: - Pipe records

    /// A record label a seller's export writes in front of every card row.
    ///
    /// The pipe format arrives as `External Order ID: 4444…|01/28|123|…` or
    /// `Order: 4444…|01/28|123|…`, sometimes several records on one line separated
    /// by nothing but a colon. The label has to go before colons can act as record
    /// separators, or every record would be cut at its own label.
    private static let recordLabelPattern = "(?i)\\b(?:external\\s+)?order(?:\\s*(?:id|no|number|#))?\\s*:"

    /// True when the text is the pipe-record format rather than a plain table.
    ///
    /// One line carrying five or more `|` separators is unambiguous; an order-id
    /// label alongside pipe-delimited fields is enough too.
    static func isPipeRecordText(_ text: String) -> Bool {
        if text.contains("|"),
           text.range(of: recordLabelPattern, options: .regularExpression) != nil {
            return true
        }
        return text.components(separatedBy: .newlines).contains { line in
            line.filter { $0 == "|" }.count >= 5
        }
    }

    /// Rewrites pipe-record text into one plain `|`-delimited row per card.
    ///
    /// Records arrive separated by newlines, by colons, or by the "External Order
    /// ID:" label itself repeated down one line. Each record is stripped of its
    /// label, so the surviving fields are exactly the nineteen the format maps:
    /// number, expiry, security code, brand, name, email, password, phone, postcode,
    /// city, state, address, a spare, a note, pay price, base, bank, country and
    /// the order reference. Plain table text is passed through untouched.
    static func prepare(_ text: String) -> String {
        guard isPipeRecordText(text) else { return text }

        // The label marks a record start wherever it appears, so it becomes the
        // same placeholder a colon will become in a moment.
        guard let label = try? NSRegularExpression(pattern: recordLabelPattern) else { return text }
        let labelled = label.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: "\u{0001}"
        )

        // Everything that can separate two records — newline, the label marker,
        // a bare colon — collapses to a newline, and the records that survive
        // are handed to the ordinary delimiter reader.
        let records = labelled
            .components(separatedBy: CharacterSet(charactersIn: "\u{0001}:\n\r"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard !records.isEmpty else { return text }
        return records.joined(separator: "\n")
    }

    /// Reads plain text into spreadsheet rows, handling labelled card blocks as
    /// well as pipe-record and RFC 4180 delimited tables.
    static func rowsFromText(_ text: String) -> [[SpreadsheetCell]] {
        if CardRecordParser.looksLikeRecords(text) {
            return rowsFromLabelledRecords(text)
        }
        return read(text: prepare(text))
    }

    /// Converts `LABEL: value` card blocks into a structured table so `.txt` files
    /// and multi-line pastes in the spreadsheet wizard preserve every billing field
    /// and never treat `"Order:"` lines as standalone malformed card rows.
    private static func rowsFromLabelledRecords(_ text: String) -> [[SpreadsheetCell]] {
        func cell(_ value: String) -> SpreadsheetCell {
            SpreadsheetCell(
                text: value.trimmingCharacters(in: .whitespacesAndNewlines),
                numericValue: nil,
                isDateFormatted: false
            )
        }

        let headers: [SpreadsheetCell] = [
            "Card Num", "Exp Date", "CVV", "Name", "Email", "Phone",
            "Zip", "State", "City", "Full Address", "Pay Price", "Bank", "Country"
        ].map(cell)

        let readings = CardRecordParser.read(text, exclusions: ImportExclusions(
            excludeJCB: false,
            excludeDiscover: false
        ))
        var result: [[SpreadsheetCell]] = [headers]
        result.reserveCapacity(readings.count + 1)

        for reading in readings {
            guard let card = reading.card else { continue }
            let billing = card.billing
            result.append([
                cell(card.number),
                cell(card.formattedExpiry),
                cell(card.cvv),
                cell(billing?.cardholderName ?? ""),
                cell(billing?.email ?? ""),
                cell(billing?.phone ?? ""),
                cell(billing?.postcode ?? ""),
                cell(billing?.state ?? ""),
                cell(billing?.city ?? ""),
                cell(billing?.addressLine1 ?? ""),
                cell(billing?.payPrice ?? ""),
                cell(billing?.bank ?? ""),
                cell(billing?.country ?? ""),
            ])
        }
        return result
    }

    /// Parses text whose delimiter is detected automatically.
    static func read(text: String) -> [[SpreadsheetCell]] {
        let delimiter = detectDelimiter(in: text)
        return read(text: text, delimiter: delimiter)
    }

    /// Parses text with an explicit delimiter.
    static func read(text: String, delimiter: Character) -> [[SpreadsheetCell]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var field = ""
        var isQuoted = false
        var index = text.startIndex

        while index < text.endIndex {
            let character = text[index]

            if isQuoted {
                if character == "\"" {
                    let next = text.index(after: index)
                    // A doubled quote inside a quoted field is a literal quote.
                    if next < text.endIndex, text[next] == "\"" {
                        field.append("\"")
                        index = next
                    } else {
                        isQuoted = false
                    }
                } else {
                    field.append(character)
                }
            } else {
                switch character {
                case "\"":
                    isQuoted = true
                case delimiter:
                    currentRow.append(field)
                    field = ""
                case "\r":
                    currentRow.append(field)
                    field = ""
                    rows.append(currentRow)
                    currentRow = []
                    // Consume the LF of a CRLF pair so it does not open a blank row.
                    let next = text.index(after: index)
                    if next < text.endIndex, text[next] == "\n" { index = next }
                case "\n":
                    currentRow.append(field)
                    field = ""
                    rows.append(currentRow)
                    currentRow = []
                default:
                    field.append(character)
                }
            }
            index = text.index(after: index)
        }

        // Whatever is buffered when the text ends is still a final field.
        if !field.isEmpty || !currentRow.isEmpty {
            currentRow.append(field)
            rows.append(currentRow)
        }

        return rows
            .filter { row in row.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
            .map { row in
                row.map { value in
                    SpreadsheetCell(
                        text: value.trimmingCharacters(in: .whitespacesAndNewlines),
                        numericValue: nil,
                        isDateFormatted: false
                    )
                }
            }
    }

    /// Picks the delimiter that best explains the text's structure.
    ///
    /// Frequency alone is misleading, because an address column is full of commas.
    /// The winner is the delimiter that yields the most *consistent* column count
    /// across lines, which is what a real table looks like.
    static func detectDelimiter(in text: String) -> Character {
        let sampleLines = text
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .prefix(20)
        guard !sampleLines.isEmpty else { return "," }

        var best: Character = ","
        var bestScore = -1.0

        for delimiter in candidateDelimiters {
            let counts = sampleLines.map { line in
                countOutsideQuotes(of: delimiter, in: line)
            }
            guard let first = counts.first, first > 0 else { continue }

            let consistentLines = counts.filter { $0 == first }.count
            let consistency = Double(consistentLines) / Double(counts.count)
            // Consistency dominates; the raw count only breaks ties.
            let score = consistency * 100 + min(Double(first), 30)
            if score > bestScore {
                bestScore = score
                best = delimiter
            }
        }
        return best
    }

    /// Counts a delimiter's occurrences, ignoring any inside quotes.
    private static func countOutsideQuotes(of delimiter: Character, in line: String) -> Int {
        var count = 0
        var isQuoted = false
        for character in line {
            if character == "\"" {
                isQuoted.toggle()
            } else if character == delimiter && !isQuoted {
                count += 1
            }
        }
        return count
    }

    /// Decodes file bytes into text, honouring byte-order marks.
    ///
    /// Exports from Windows tooling are frequently UTF-16 or Windows-1252 rather
    /// than UTF-8, and guessing wrong turns every non-ASCII name into rubble.
    static func decodeText(from data: Data) -> String? {
        let bomEncodings: [(bytes: [UInt8], encoding: String.Encoding)] = [
            ([0xEF, 0xBB, 0xBF], .utf8),
            ([0xFF, 0xFE], .utf16LittleEndian),
            ([0xFE, 0xFF], .utf16BigEndian),
        ]

        for candidate in bomEncodings where data.count >= candidate.bytes.count {
            guard Array(data.prefix(candidate.bytes.count)) == candidate.bytes else { continue }
            let body = data.dropFirst(candidate.bytes.count)
            if let text = String(data: body, encoding: candidate.encoding) { return text }
        }

        if let text = String(data: data, encoding: .utf8) { return text }
        // Windows-1252 maps every byte, so it is the last resort that always
        // yields something legible rather than nothing at all.
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        return String(data: data, encoding: .isoLatin1)
    }
}
