import Foundation

/// The one rule for reading a card's expiry.
///
/// Three places used to work this out for themselves — the card model, the
/// import exclusions, and the screen reader's validation gate — and all three
/// wrote `2000 + Int(year)`. That expression has two failures in it:
///
/// - A four-digit year became the year 4027, so the card never expired and kept
///   being handed paid searches.
/// - `"00"` became the year 2000, so a card whose year could not be read looked
///   long expired and was dropped on the next launch.
///
/// Neither is a year. Both read as unknown here, which is the truth, and every
/// caller now gets the same answer.
///
/// **A card expiring this month is valid.** That is what the date on the
/// plastic means: `09/26` is good until the last day of September 2026, so the
/// card only stops being valid once the calendar reaches October. The
/// judgement is therefore made month against month rather than instant against
/// instant — see `hasPassed`.
nonisolated enum CardExpiry {
    /// The time zone every expiry judgement is made in.
    ///
    /// Fixed to Australian eastern time rather than the device's own. The cards
    /// and the biller are Australian, and the answer to "is this card still
    /// good" must not change because a phone is roaming or because a run
    /// started late at night.
    static let timeZone = TimeZone(identifier: "Australia/Sydney") ?? .gmt

    /// The calendar every expiry judgement is made against.
    ///
    /// Deliberately not `ExcelDate.calendar`, which is UTC. UTC is right for
    /// reading spreadsheet serials and wrong here: judged in UTC, a card would
    /// keep counting as valid through the first ten hours of an Australian
    /// month in which it had already lapsed.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// The month as a number, or `nil` when it is not a month.
    static func month(from value: String) -> Int? {
        guard let month = Int(value.filter(\.isNumber)), (1...12).contains(month) else {
            return nil
        }
        return month
    }

    /// The year as a four-digit year, or `nil` when it cannot be read.
    ///
    /// Two digits are a 2000s year. Four digits are taken as written, within the
    /// century a payment card can plausibly carry. `"00"` and anything else are
    /// unknown.
    static func fullYear(from value: String) -> Int? {
        let digits = value.filter(\.isNumber)
        if digits.count == 4 {
            guard let year = Int(digits), (2000...2099).contains(year) else { return nil }
            return year
        }
        guard digits.count == 2, let shortYear = Int(digits), shortYear > 0 else { return nil }
        return 2000 + shortYear
    }

    /// The first moment the card is no longer valid.
    ///
    /// Cards are valid to the end of their stated month, so the boundary is
    /// midnight at the start of the following month, Australian time. `nil`
    /// when either half cannot be read.
    ///
    /// A December expiry rolls into January of the next year without a special
    /// case: the calendar normalises month 13 itself.
    static func expiresAt(month: String, year: String) -> Date? {
        guard let monthNumber = self.month(from: month),
              let yearNumber = fullYear(from: year) else { return nil }
        var components = DateComponents()
        components.year = yearNumber
        components.month = monthNumber + 1
        components.day = 1
        return calendar.date(from: components)
    }

    /// True when both halves can be read as a date.
    static func isReadable(month: String, year: String) -> Bool {
        expiresAt(month: month, year: year) != nil
    }

    /// True when the expiry has passed. An unreadable expiry is not expired —
    /// it is unknown, and callers must refuse to spend on it rather than
    /// treating it as either.
    ///
    /// Compared month against month, not instant against instant. The two
    /// differ exactly where it matters: a card marked `09/26` is valid on the
    /// last day of September, and an instant comparison decides that on which
    /// side of midnight the question was asked. Whole months have no such
    /// edge — the card's month either is or is not earlier than this one.
    static func hasPassed(month: String, year: String, on referenceDate: Date) -> Bool {
        guard let monthNumber = self.month(from: month),
              let yearNumber = fullYear(from: year) else { return false }
        let now = calendar.dateComponents([.year, .month], from: referenceDate)
        guard let thisYear = now.year, let thisMonth = now.month else { return false }
        guard yearNumber == thisYear else { return yearNumber < thisYear }
        return monthNumber < thisMonth
    }

    /// True when the card expires in the month we are in right now.
    ///
    /// Still valid, and worth being able to name: a card in its final month is
    /// the one most worth getting a run out of before it lapses.
    static func expiresThisMonth(month: String, year: String, on referenceDate: Date) -> Bool {
        guard let monthNumber = self.month(from: month),
              let yearNumber = fullYear(from: year) else { return false }
        let now = calendar.dateComponents([.year, .month], from: referenceDate)
        return yearNumber == now.year && monthNumber == now.month
    }
}
