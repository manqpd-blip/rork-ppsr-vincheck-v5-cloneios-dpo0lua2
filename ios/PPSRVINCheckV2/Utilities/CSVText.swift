import Foundation

/// Writing values into delimited text without corrupting the columns.
nonisolated enum CSVText {
    /// Quotes a field only when it has to be.
    ///
    /// Bank names carry commas often enough that an unquoted export would silently
    /// shift every column after the issuer, and a note with a line break in it would
    /// split one card into two rows.
    static func field(_ value: String) -> String {
        let text = defused(value)
        guard text.contains(",") || text.contains("\"") || text.contains("\n")
                || text.contains("\r") else {
            return text
        }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// The characters a spreadsheet treats as the start of a formula.
    ///
    /// A note beginning `=` or `+` is a note. Excel, Numbers and Sheets all read
    /// it as an expression to evaluate instead, which at best mangles the cell
    /// into `#NAME?` and at worst runs something the person opening the file
    /// never asked for. `-` and `@` are in the same family.
    private static let formulaLeaders: Set<Character> = ["=", "+", "-", "@"]

    /// Keeps a value that starts like a formula as text.
    ///
    /// A single leading apostrophe is what every spreadsheet reads as "this cell
    /// is text", and it is not displayed. Tab and carriage return are included
    /// because Excel strips them before deciding, so a value hiding behind one
    /// still reaches the parser.
    static func defused(_ value: String) -> String {
        guard let first = value.first else { return value }
        if formulaLeaders.contains(first) { return "'" + value }
        if first == "\t" || first == "\r" {
            let rest = value.drop(while: { $0 == "\t" || $0 == "\r" })
            if let leader = rest.first, formulaLeaders.contains(leader) { return "'" + value }
        }
        return value
    }

    /// Flattens a value for a single-line export.
    ///
    /// A line-per-card format has no way to quote anything, so an embedded newline
    /// would break the one rule the format has. Notes are the usual culprit.
    static func inline(_ value: String, delimiter: String) -> String {
        var flattened = value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        if !delimiter.isEmpty, delimiter != " " {
            flattened = flattened.replacingOccurrences(of: delimiter, with: " ")
        }
        return flattened
    }
}
