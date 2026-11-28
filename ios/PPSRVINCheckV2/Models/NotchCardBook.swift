import Foundation

/// One card, reduced to what a four-point sliver can actually show.
///
/// The two micro looks need more than the pill's own payload carries. A Live
/// Activity's content state holds the *copied* card — number, expiry, code — and
/// nothing else: no cardholder name, no bank, no address, and certainly not five
/// other cards. Those live in the app's own store, which the process drawing the
/// pill cannot reach.
///
/// So the app leaves a small book of them in the App Group, and this is a page.
/// Deliberately flattened and deliberately short: the pill needs strings it can put
/// straight on a line, not a model it has to interpret, and a payload the widget
/// has to decode on every redraw is not the place for a second copy of the card
/// library.
///
/// Nothing here is ever spoken. See `NotchSpeech.copiedCard`.
nonisolated struct NotchCardNote: Codable, Hashable, Sendable, Identifiable {
    /// Digits only, as everything that is not a display value should be.
    var number: String
    /// Always `MM/YY`.
    var expiry: String
    var code: String
    /// The brand word, so a sliver can name a card without the digits.
    var brand: String
    /// Cardholder name, upper-cased by the app before it lands here.
    var name: String
    var bank: String
    /// Street line of the billing address.
    var addressLine: String
    /// City, state and postcode, already joined in postal order.
    var locality: String
    var country: String
    /// True when this card has been tested and came back working.
    ///
    /// Carried rather than inferred from position in the book. The book is written
    /// working-first, and a look that leaned on that ordering would show two untested
    /// cards to a user with no passes yet, under a heading promising working ones.
    /// Order is a presentation decision; this is a fact about the card.
    var isWorking: Bool

    /// The card number is the identity: two pages for one card is a bug, not a pair.
    var id: String { number }

    init(
        number: String,
        expiry: String,
        code: String,
        brand: String = "",
        name: String = "",
        bank: String = "",
        addressLine: String = "",
        locality: String = "",
        country: String = "",
        isWorking: Bool = false
    ) {
        self.number = CardDigits.plain(number)
        self.expiry = expiry
        self.code = code
        self.brand = brand
        self.name = name
        self.bank = bank
        self.addressLine = addressLine
        self.locality = locality
        self.country = country
        self.isWorking = isWorking
    }

    // MARK: - Tolerant coding

    private enum CodingKeys: String, CodingKey {
        case number, expiry, code, brand, name, bank, addressLine, locality, country, isWorking
    }

    /// Decodes what is there and defaults what is not.
    ///
    /// `isWorking` is new, so a book already sitting in shared storage from a previous
    /// version lacks it. The synthesised decoder would throw on the missing key and
    /// fail the whole array, leaving the notch drawing the copied card alone until the
    /// app next ran and rewrote the book — a look silently degraded for the sake of
    /// one flag whose right default is false.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        number = CardDigits.plain(try container.decodeIfPresent(String.self, forKey: .number) ?? "")
        expiry = try container.decodeIfPresent(String.self, forKey: .expiry) ?? ""
        code = try container.decodeIfPresent(String.self, forKey: .code) ?? ""
        brand = try container.decodeIfPresent(String.self, forKey: .brand) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        bank = try container.decodeIfPresent(String.self, forKey: .bank) ?? ""
        addressLine = try container.decodeIfPresent(String.self, forKey: .addressLine) ?? ""
        locality = try container.decodeIfPresent(String.self, forKey: .locality) ?? ""
        country = try container.decodeIfPresent(String.self, forKey: .country) ?? ""
        isWorking = try container.decodeIfPresent(Bool.self, forKey: .isWorking) ?? false
    }

    // MARK: - Lines

    /// The number as every look draws it: in groups of four.
    ///
    /// This used to be the one place in the app that deliberately did not group, on
    /// the grounds that three spaces were the difference between six cards fitting a
    /// sliver at four and a half points and not fitting at all. They are not: they
    /// are the difference between four and a half points and four, a size these two
    /// looks are already built for and already labelled as. Half a point is a cheaper
    /// price than the one shape a card number is never supposed to appear in.
    ///
    /// Routed through `CardDigits.grouped` like every other display value, so the
    /// fours rule has exactly one definition.
    var displayNumber: String {
        CardDigits.grouped(number)
    }

    /// Just the digits. Identity and comparison only — never drawn.
    var plainNumber: String {
        CardDigits.plain(number)
    }

    /// Expiry and security code on one line, which is how they are typed.
    var shortLine: String {
        [expiry, code].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// True when this page carries anything beyond the three numbers.
    ///
    /// What the dossier checks before it claims to be showing a dossier.
    var hasDetails: Bool {
        !(name.isEmpty && bank.isEmpty && addressLine.isEmpty && locality.isEmpty && country.isEmpty)
    }

    // MARK: - Choosing what to show

    /// The card the pill is about, from the book if it is known there.
    ///
    /// Falls back to a page built from the payload alone, so the dossier draws a
    /// card that was copied from somewhere the book has never heard of — a pasted
    /// line, a card read off a screenshot seconds ago — rather than showing nothing.
    static func pinned(
        book: [NotchCardNote],
        number: String,
        expiry: String,
        code: String
    ) -> NotchCardNote {
        let digits = CardDigits.plain(number)
        if let known = book.first(where: { $0.number == digits }) {
            return known
        }
        return NotchCardNote(
            number: digits,
            expiry: expiry,
            code: code,
            brand: NotchBrandMark.word(for: digits)
        )
    }

    /// The cards that have been tested and came back working, in book order.
    static func working(in book: [NotchCardNote]) -> [NotchCardNote] {
        book.filter(\.isWorking)
    }

    /// The two cards the Two cards look shows: the copied one, then the newest pass.
    ///
    /// The copied card leads whenever there is one, because that is the card in your
    /// hand. With nothing copied it falls back to the two most recent working cards,
    /// so the look still says something for a user who has passes but an expired
    /// clipboard. Returns fewer than two only when the book genuinely holds fewer.
    static func pair(
        book: [NotchCardNote],
        number: String,
        expiry: String,
        code: String
    ) -> [NotchCardNote] {
        let digits = CardDigits.plain(number)
        let passed = working(in: book)

        guard !digits.isEmpty else {
            return Array(passed.prefix(2))
        }

        let head = pinned(book: book, number: digits, expiry: expiry, code: code)
        // The newest pass that is not already on the left. Falling through to the
        // rest of the book when there is no second pass beats leaving half the
        // island blank, and the look never claims the right side is a pass.
        let second = passed.first { $0.number != head.number }
            ?? book.first { $0.number != head.number }
        return [head] + (second.map { [$0] } ?? [])
    }

    /// The cards the micro list shows, the copied one first.
    ///
    /// Pinned rather than merely included: the card in your hand is the one you are
    /// about to type, so it goes in the first slot every time and the rest of the
    /// book follows in the order the app left it — newest working cards, then
    /// newest untested ones.
    static func roster(
        book: [NotchCardNote],
        pinning number: String,
        expiry: String,
        code: String,
        limit: Int
    ) -> [NotchCardNote] {
        guard limit > 0 else { return [] }
        let head = pinned(book: book, number: number, expiry: expiry, code: code)
        var out: [NotchCardNote] = [head]
        for note in book where note.number != head.number {
            guard out.count < limit else { break }
            out.append(note)
        }
        return out
    }
}

/// The little book of cards the notch is allowed to read.
///
/// Same App Group and same reasoning as `NotchQuickState`: the process that draws
/// the pills is not the process that owns the cards, and `UserDefaults.standard`
/// reads as empty from the other side. Kept separate from `NotchQuickState`
/// because that one is read on every control redraw and must stay tiny — this is
/// read only by the four looks that draw more than the copied card, and only when
/// one of them is chosen.
///
/// **On writing card numbers here.** It holds full numbers, expiry dates, security
/// codes and billing addresses in shared storage, which is a real cost and is only
/// paid because it is the only way a pill can show them at all. Two things keep it
/// bounded: `capacity`, so it is six cards rather than a library; and `clear()`,
/// called when the app locks, so hiding the app takes the book down with it.
nonisolated enum NotchCardBook {
    private static let key = "notch_card_book_v1"

    /// How many cards the book holds.
    ///
    /// Exactly what the densest look can draw: three cards a side, six in total.
    /// A seventh would be a card written into shared storage that nothing can ever
    /// display.
    ///
    /// Two cards reads from the same six. It only ever shows two, but it picks them
    /// by status rather than by position, so it wants the whole book to choose from
    /// rather than the first two entries.
    static let capacity = 6

    private static var defaults: UserDefaults? {
        AppGroup.defaults
    }

    /// The cards the notch may draw, newest first.
    ///
    /// Returns an empty book rather than throwing: a pill that cannot read this must
    /// still render, and every look that reads it falls back to the copied card alone.
    static var current: [NotchCardNote] {
        guard let data = defaults?.data(forKey: key),
              let decoded = try? JSONDecoder().decode([NotchCardNote].self, from: data) else {
            return []
        }
        return decoded
    }

    /// Replaces the book, trimmed to what can actually be shown.
    static func set(_ notes: [NotchCardNote]) {
        let trimmed = Array(notes.prefix(capacity))
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        defaults?.set(data, forKey: key)
    }

    /// Empties the book. Called when the app locks itself.
    static func clear() {
        defaults?.removeObject(forKey: key)
    }
}
