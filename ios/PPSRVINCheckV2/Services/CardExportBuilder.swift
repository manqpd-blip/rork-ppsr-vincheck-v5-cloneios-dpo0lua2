import Foundation

/// Which of the two builders is being configured.
///
/// They share every control but remember their choices separately, because they
/// are used for different jobs: one feeds a spreadsheet, the other is read by a
/// person.
nonisolated enum CardExportMode: String, CaseIterable, Identifiable, Sendable {
    case custom
    case stacked

    var id: String { rawValue }

    var title: String {
        switch self {
        case .custom: "Custom Export"
        case .stacked: "Stacked Export"
        }
    }

    var menuTitle: String {
        switch self {
        case .custom: "Custom export"
        case .stacked: "Stacked export"
        }
    }

    var icon: String {
        switch self {
        case .custom: "slider.horizontal.3"
        case .stacked: "list.bullet.indent"
        }
    }

    var blurb: String {
        switch self {
        case .custom: "Pick the details, choose a spreadsheet or one line per card."
        case .stacked: "One detail per line, a blank line between cards."
        }
    }
}

/// The shape a custom export is written in, chosen at the moment of exporting.
nonisolated enum CardExportShape: String, CaseIterable, Identifiable, Sendable {
    /// One row per card, one column per field.
    case spreadsheet
    /// One line per card, fields joined by a separator.
    case singleLine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spreadsheet: "Spreadsheet"
        case .singleLine: "Single line"
        }
    }

    var blurb: String {
        switch self {
        case .spreadsheet: "A row per card, a column per detail, with a header row."
        case .singleLine: "A line per card, details joined by a separator."
        }
    }

    var icon: String {
        switch self {
        case .spreadsheet: "tablecells"
        case .singleLine: "text.line.first.and.arrowtriangle.forward"
        }
    }

    var fileExtension: String {
        switch self {
        case .spreadsheet: "csv"
        case .singleLine: "txt"
        }
    }
}

/// What sits between values on a single line.
nonisolated enum CardExportDelimiter: String, CaseIterable, Identifiable, Sendable {
    case pipe
    case comma
    case tab

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pipe: "Bar"
        case .comma: "Comma"
        case .tab: "Tab"
        }
    }

    /// The sample shown next to the name, since a tab is invisible.
    var sample: String {
        switch self {
        case .pipe: "|"
        case .comma: ","
        case .tab: "⇥"
        }
    }

    var character: String {
        switch self {
        case .pipe: "|"
        case .comma: ","
        case .tab: "\t"
        }
    }
}

/// Turns a field order and a set of cards into the text that gets exported.
///
/// Pure and off the main actor: a five-thousand-card export is real string work and
/// has no business happening on the tap that asked for it.
nonisolated enum CardExportBuilder {
    /// One row per card, one column per field, with a header row.
    static func spreadsheet(fields: [CardExportField], rows: [CardExportSource]) -> String {
        guard !fields.isEmpty else { return "" }
        var out = String()
        out.reserveCapacity(rows.count * fields.count * 12 + 64)

        out += fields.map(\.columnName).joined(separator: ",")
        for row in rows {
            out += "\n"
            out += fields
                .map { CSVText.field($0.value(from: row)) }
                .joined(separator: ",")
        }
        return out
    }

    /// One line per card, fields joined by the chosen separator.
    static func singleLine(
        fields: [CardExportField],
        rows: [CardExportSource],
        delimiter: CardExportDelimiter
    ) -> String {
        guard !fields.isEmpty else { return "" }
        let separator = delimiter.character
        var lines: [String] = []
        lines.reserveCapacity(rows.count)

        for row in rows {
            let values = fields.map { CSVText.inline($0.value(from: row), delimiter: separator) }
            lines.append(values.joined(separator: separator))
        }
        return lines.joined(separator: "\n")
    }

    /// One field per line, cards separated by a blank line.
    ///
    /// - Parameter includeLabels: Prefixes each line with the field's name, for when
    ///   a bare column of values would be ambiguous.
    static func stacked(
        fields: [CardExportField],
        rows: [CardExportSource],
        includeLabels: Bool
    ) -> String {
        guard !fields.isEmpty else { return "" }
        var blocks: [String] = []
        blocks.reserveCapacity(rows.count)

        for row in rows {
            var lines: [String] = []
            lines.reserveCapacity(fields.count)
            for field in fields {
                let value = CSVText.inline(field.value(from: row), delimiter: "")
                lines.append(includeLabels ? "\(field.title): \(value)" : value)
            }
            blocks.append(lines.joined(separator: "\n"))
        }
        // A blank line between cards, which is a doubled newline once joined.
        return blocks.joined(separator: "\n\n")
    }

    /// Builds whichever shape the settings describe.
    static func build(
        mode: CardExportMode,
        settings: CardExportSettings,
        rows: [CardExportSource]
    ) -> String {
        let fields = settings.orderedFields
        switch mode {
        case .stacked:
            return stacked(fields: fields, rows: rows, includeLabels: settings.includeLabels)
        case .custom:
            switch settings.shape {
            case .spreadsheet:
                return spreadsheet(fields: fields, rows: rows)
            case .singleLine:
                return singleLine(fields: fields, rows: rows, delimiter: settings.delimiter)
            }
        }
    }

    /// The filename for an export, stamped so two in the same minute do not collide.
    static func filename(mode: CardExportMode, settings: CardExportSettings, stamp: String) -> String {
        switch mode {
        case .stacked:
            return "working_cards_stacked_\(stamp).txt"
        case .custom:
            switch settings.shape {
            case .spreadsheet: return "working_cards_custom_\(stamp).csv"
            case .singleLine: return "working_cards_line_\(stamp).txt"
            }
        }
    }
}

/// One builder's remembered choices.
nonisolated struct CardExportSettings: Sendable, Equatable {
    /// The chosen extras, in the order they will be written.
    var extras: [CardExportField] = []
    var shape: CardExportShape = .spreadsheet
    var delimiter: CardExportDelimiter = .pipe
    var includeLabels: Bool = false

    /// Everything the export writes: the three fixed fields, then the extras.
    var orderedFields: [CardExportField] {
        CardExportField.essentials + extras
    }

    var isDefault: Bool { extras.isEmpty }

    mutating func toggle(_ field: CardExportField) {
        guard !field.isAlwaysIncluded else { return }
        if let index = extras.firstIndex(of: field) {
            extras.remove(at: index)
        } else {
            extras.append(field)
        }
    }

    func contains(_ field: CardExportField) -> Bool {
        field.isAlwaysIncluded || extras.contains(field)
    }
}
