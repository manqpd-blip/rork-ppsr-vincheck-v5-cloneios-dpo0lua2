import SwiftUI

extension CardBrand {
    /// The one definition of a brand's colour.
    ///
    /// This was duplicated across four views and had already drifted: `.unknown`
    /// resolved to `.gray` in one place and `.secondary` in another.
    var color: Color {
        switch self {
        case .visa: .blue
        case .mastercard: .orange
        case .amex: .green
        case .jcb: .red
        case .discover: .purple
        case .dinersClub: .indigo
        case .unionPay: .teal
        case .unknown: .gray
        }
    }
}

extension CardStatus {
    var color: Color {
        switch self {
        case .working: .green
        case .dead: .red
        case .testing: .teal
        case .untested: .secondary
        }
    }

    var iconName: String {
        switch self {
        case .working: "checkmark.seal.fill"
        case .dead: "xmark.octagon.fill"
        case .testing: "arrow.triangle.2.circlepath"
        case .untested: "clock"
        }
    }
}

extension CardBadgeTone {
    /// The one definition of a badge's colour.
    ///
    /// Deliberately quieter than the statuses above: a badge sits under the
    /// result and must never compete with it, because the moment a badge reads
    /// as loudly as a verdict people start treating it as one.
    var color: Color {
        switch self {
        case .paid: .teal
        case .stored: .mint
        case .declined: .red
        case .unclear: .orange
        case .idle: .secondary
        }
    }
}

extension LogEntry.Level {
    var color: Color {
        switch self {
        case .info: .blue
        case .success: .green
        case .warning: .orange
        case .error: .red
        }
    }
}
