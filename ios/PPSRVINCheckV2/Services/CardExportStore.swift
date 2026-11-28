import Foundation

/// Remembers each export builder's tick-boxes, order and output choices.
///
/// One store, two sets of keys. The custom and stacked builders are used for
/// different jobs — one feeds a spreadsheet, the other is read by a person — so
/// tuning one must not disturb the other.
nonisolated enum CardExportStore {
    private static var defaults: UserDefaults { .standard }

    private static func fieldsKey(_ mode: CardExportMode) -> String {
        "card_export_fields_\(mode.rawValue)_v1"
    }

    private static func shapeKey(_ mode: CardExportMode) -> String {
        "card_export_shape_\(mode.rawValue)_v1"
    }

    private static func delimiterKey(_ mode: CardExportMode) -> String {
        "card_export_delimiter_\(mode.rawValue)_v1"
    }

    private static func labelsKey(_ mode: CardExportMode) -> String {
        "card_export_labels_\(mode.rawValue)_v1"
    }

    static func load(_ mode: CardExportMode) -> CardExportSettings {
        var settings = CardExportSettings()

        // Unknown names are dropped rather than crashing an older save, and the
        // always-included three are filtered out in case an earlier build stored them.
        let stored = defaults.stringArray(forKey: fieldsKey(mode)) ?? []
        settings.extras = stored
            .compactMap(CardExportField.init(rawValue:))
            .filter { !$0.isAlwaysIncluded }

        if let raw = defaults.string(forKey: shapeKey(mode)),
           let shape = CardExportShape(rawValue: raw) {
            settings.shape = shape
        }
        if let raw = defaults.string(forKey: delimiterKey(mode)),
           let delimiter = CardExportDelimiter(rawValue: raw) {
            settings.delimiter = delimiter
        }
        settings.includeLabels = defaults.bool(forKey: labelsKey(mode))
        return settings
    }

    static func save(_ settings: CardExportSettings, for mode: CardExportMode) {
        defaults.set(settings.extras.map(\.rawValue), forKey: fieldsKey(mode))
        defaults.set(settings.shape.rawValue, forKey: shapeKey(mode))
        defaults.set(settings.delimiter.rawValue, forKey: delimiterKey(mode))
        defaults.set(settings.includeLabels, forKey: labelsKey(mode))
    }
}
