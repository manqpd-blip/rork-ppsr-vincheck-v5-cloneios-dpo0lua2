import Foundation

/// Shared, pre-built date format styles.
///
/// These were previously constructed as a brand-new `DateFormatter` on every
/// single access — including inside `List` row bodies, which SwiftUI re-reads on
/// every redraw. `DateFormatter` allocation is comparatively expensive, and a
/// long automation log redrawing hundreds of rows paid that cost repeatedly.
/// `FormatStyle` values are cheap, `Sendable`, and built exactly once here.
nonisolated enum DateFormatting {
    /// Fixed 24-hour `HH:mm:ss`.
    ///
    /// Deliberately locale-independent: these timestamps sit in monospaced log
    /// and debug columns, so they must not gain an AM/PM suffix or change width
    /// based on device region.
    static let clockTime = Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    /// Fixed 24-hour `HH:mm:ss.SSS` for high-frequency automation logs, where
    /// sub-second ordering matters when diagnosing a failed step.
    static let clockTimeMillis = Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    /// Localized date + time for user-facing history rows.
    static let mediumDateTime = Date.FormatStyle(date: .abbreviated, time: .shortened)

    /// `yyyy-MM-dd` for exported files.
    ///
    /// Locale-independent on purpose: an exported column has to sort and parse the
    /// same way wherever the file is opened, which a localised date does not.
    static let exportDate = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    /// `yyyy-MM-dd HH:mm` for exported timestamps.
    static let exportDateTime = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )
}
