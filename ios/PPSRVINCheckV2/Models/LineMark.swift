import Foundation

/// A place-keeping mark the user puts against one line of the one-tap list.
///
/// Marks say nothing about the card itself — a card's real state is its
/// `CardStatus`. These exist purely so a long copy session can be worked through
/// without losing your place, which is why they are stored separately from the
/// card and never affect a run.
nonisolated enum LineMark: String, CaseIterable, Sendable, Codable, Identifiable {
    case check
    case good
    case highlight
    case flag

    var id: String { rawValue }

    var label: String {
        switch self {
        case .check: "Check"
        case .good: "Good"
        case .highlight: "Highlight"
        case .flag: "Flag"
        }
    }

    var icon: String {
        switch self {
        case .check: "checkmark.circle.fill"
        case .good: "hand.thumbsup.fill"
        case .highlight: "highlighter"
        case .flag: "flag.fill"
        }
    }

    /// Marks reachable by a leading swipe, in the order they appear.
    static let leadingSwipe: [LineMark] = [.highlight, .good]

    /// Marks reachable by a trailing swipe, in the order they appear.
    static let trailingSwipe: [LineMark] = [.flag, .check]
}

/// The orders the one-tap list can be read in.
///
/// The spec this screen follows also offered Length and Complexity. Both are
/// dropped here because every line is a card in the same fixed shape — same digit
/// count, same three separators — so those two would have sorted nothing. Newest
/// Pass and Brand are the distinctions that actually exist in this data.
nonisolated enum OneTapSort: String, CaseIterable, Sendable, Codable, Identifiable {
    /// Export order: exactly the order `exportWorkingCards()` writes.
    case recent
    case alphabetical
    case newestPass
    case brand

    var id: String { rawValue }

    var label: String {
        switch self {
        case .recent: "Recent"
        case .alphabetical: "Alphabetical"
        case .newestPass: "Newest Pass"
        case .brand: "Brand"
        }
    }

    var icon: String {
        switch self {
        case .recent: "clock.arrow.circlepath"
        case .alphabetical: "textformat.abc"
        case .newestPass: "checkmark.seal"
        case .brand: "creditcard"
        }
    }
}
