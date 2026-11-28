import Foundation

/// The amounts a $Way payment can ask the biller for.
///
/// Five fixed figures rather than a free-text field: a $Way payment is real
/// money the moment the form is pressed, and a typo in an amount is the one
/// mistake this mode cannot take back. Choosing from a short list keeps every
/// payment an amount somebody actually decided on. The $20 entry exists for
/// the Needs PayWay Verify runs, where a small confirm-or-deny payment is the
/// whole point.
nonisolated enum WayAmount: Int, CaseIterable, Sendable, Codable, Identifiable {
    case twenty = 20
    case fifty = 50
    case oneHundred = 100
    case twoHundred = 200
    case fiveHundred = 500

    var id: Int { rawValue }

    /// The word on the chip: "$50".
    var label: String { "$\(rawValue)" }

    /// The figure the payment page's amount field takes: "50.00".
    var amountValue: String { String(format: "%.2f", Double(rawValue)) }
}
