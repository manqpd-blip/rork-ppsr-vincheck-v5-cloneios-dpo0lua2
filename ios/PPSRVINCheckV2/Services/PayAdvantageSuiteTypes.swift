import Foundation

// MARK: - Groups

/// The four kinds of thing the suite proves, from cheapest to most expensive.
///
/// Split this way because they cost different things. Reading and request
/// checks touch nothing and can be run any time. Connection checks talk to the
/// service but only ever read. Card and money checks send real requests to a
/// real gateway, and the money ones genuinely move money.
nonisolated enum PayAdvantageSuiteGroup: String, CaseIterable, Identifiable, Sendable {
    case reading = "Reading replies"
    case requests = "What gets sent"
    case connection = "Connection"
    case cards = "Live cards"
    case money = "Live money"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .reading: "text.magnifyingglass"
        case .requests: "arrow.up.forward.square"
        case .connection: "antenna.radiowaves.left.and.right"
        case .cards: "creditcard"
        case .money: "dollarsign.circle"
        }
    }

    /// What this group is for, in one line.
    var blurb: String {
        switch self {
        case .reading:
            "Every verdict the service can send, read against the documentation. No network."
        case .requests:
            "The exact body of each request, checked before it can reach anybody. No network."
        case .connection:
            "Signs in, confirms the customer, and proves a lookup finds a record. Read-only."
        case .cards:
            "Stores the documented test cards and checks each verdict is classified correctly."
        case .money:
            "Holds, captures, releases and charges real sandbox money. Nothing gives it back."
        }
    }

    var needsNetwork: Bool {
        switch self {
        case .reading, .requests: false
        case .connection, .cards, .money: true
        }
    }

    /// True when running this group actually moves money at the gateway.
    var movesMoney: Bool { self == .money }

    /// The groups that are on by default: everything that cannot cost anything.
    static var safeByDefault: Set<PayAdvantageSuiteGroup> {
        [.reading, .requests, .connection]
    }
}

// MARK: - Checks

/// One thing the suite proves.
nonisolated struct PayAdvantageCheck: Identifiable, Sendable {
    let id: String
    let title: String
    /// What a failure here would actually mean for a real run — written for
    /// somebody reading the results, not for whoever wrote the check.
    let matters: String
    let group: PayAdvantageSuiteGroup
}

/// How one check came out.
nonisolated enum PayAdvantageCheckState: Sendable, Equatable {
    case passed
    case failed(String)
    /// Not run, and why. Never counted as a pass.
    case skipped(String)

    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }

    var isPass: Bool { self == .passed }

    var isSkip: Bool {
        if case .skipped = self { return true }
        return false
    }

    var detail: String? {
        switch self {
        case .passed: nil
        case .failed(let text), .skipped(let text): text
        }
    }

    var label: String {
        switch self {
        case .passed: "Passed"
        case .failed: "Failed"
        case .skipped: "Skipped"
        }
    }

    var icon: String {
        switch self {
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .skipped: "minus.circle.fill"
        }
    }
}

/// A check, its verdict, and what the service actually said.
nonisolated struct PayAdvantageCheckResult: Identifiable, Sendable {
    let check: PayAdvantageCheck
    var state: PayAdvantageCheckState
    /// What was observed, kept whether the check passed or failed — a passing
    /// check that took eleven seconds is worth knowing about too.
    var evidence: [String]
    var duration: TimeInterval

    var id: String { check.id }
}

// MARK: - Collecting a verdict

/// Gathers the claims one check makes, so a check body reads as a list of
/// statements rather than a pile of early returns.
///
/// Every claim is evaluated — the first failure does not stop the rest — so one
/// run reports everything wrong with a reply instead of only the first thing.
nonisolated struct CheckProof: Sendable {
    private(set) var failures: [String] = []
    private(set) var evidence: [String] = []
    private(set) var skipReason: String?

    init() {}

    /// Records a claim. The description is only built when the claim fails.
    mutating func expect(_ passed: Bool, _ complaint: @autoclosure () -> String) {
        if !passed { failures.append(complaint()) }
    }

    /// Records something observed, pass or fail.
    mutating func note(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        evidence.append(trimmed)
    }

    /// Abandons the check. Used when a prerequisite never happened — a money
    /// check cannot prove anything if no card could be stored first.
    mutating func skip(_ reason: String) {
        skipReason = reason
    }

    var state: PayAdvantageCheckState {
        if let skipReason { return .skipped(skipReason) }
        if !failures.isEmpty { return .failed(failures.joined(separator: "\n")) }
        return .passed
    }
}

// MARK: - Check bodies

/// A check that needs nothing but the code in this app.
///
/// Main-actor isolated rather than `Sendable`: some of what it inspects is UI
/// state (the ledger's own record mapping), and the whole suite runs from one
/// screen anyway, so there is no boundary to cross.
struct OfflineCheck {
    let check: PayAdvantageCheck
    let run: (inout CheckProof) -> Void
}

/// A check that sends something, whether to a recording double or to the real
/// gateway.
struct LiveCheck {
    let check: PayAdvantageCheck
    let run: (PayAdvantageSuiteContext) async -> CheckProof
}

/// What the live checks share as they go.
///
/// The money group cannot prove anything until a card has been stored, and it
/// must not leave a hold open behind it, so the intermediate codes are carried
/// here rather than each check starting from nothing.
final class PayAdvantageSuiteContext {
    let service: PayAdvantageService
    let baseURL: String
    let customerCode: String

    /// The stored-card code the card group produced, if it produced one.
    var storedAccountCode: String?
    /// The reference the storing attempt went out under.
    var storedExternalID: String?
    /// The authorisation code the storing attempt came back with.
    var storedAuthorizationCode: String?
    /// A hold this suite opened. Released before the run ends, always.
    var openHoldCode: String?
    /// The payment behind a charge the suite made.
    var paymentCode: String?
    var chargeExternalID: String?

    init(service: PayAdvantageService, baseURL: String, customerCode: String) {
        self.service = service
        self.baseURL = baseURL
        self.customerCode = customerCode
    }

    /// A reference unique to this run, so nothing collides with a real attempt.
    func reference(_ label: String) -> String {
        "suite-\(label)-\(UUID().uuidString.prefix(8))"
    }
}

// MARK: - Report

/// Everything one run produced, ready to be read or shared.
nonisolated struct PayAdvantageSuiteReport: Sendable {
    var results: [PayAdvantageCheckResult]
    var startedAt: Date
    var finishedAt: Date
    var host: String
    var customerCode: String

    var passed: Int { results.filter { $0.state.isPass }.count }
    var failed: Int { results.filter { $0.state.isFailure }.count }
    var skipped: Int { results.filter { $0.state.isSkip }.count }
    var duration: TimeInterval { finishedAt.timeIntervalSince(startedAt) }

    var isClean: Bool { failed == 0 && passed > 0 }

    var headline: String {
        if results.isEmpty { return "Nothing ran" }
        if failed > 0 { return "\(failed) of \(results.count) failed" }
        if skipped > 0 { return "\(passed) passed, \(skipped) skipped" }
        return "All \(passed) passed"
    }

    func results(in group: PayAdvantageSuiteGroup) -> [PayAdvantageCheckResult] {
        results.filter { $0.check.group == group }
    }

    /// The whole run as plain text, for pasting somewhere it can be read.
    ///
    /// Deliberately contains no card numbers and no security codes: the numbers
    /// used are the published sandbox ones, and naming the outcome is enough.
    func plainText() -> String {
        var lines: [String] = []
        let stamp = DateFormatter()
        stamp.dateFormat = "d MMM yyyy, HH:mm:ss"
        lines.append("Pay Advantage API test suite")
        lines.append(stamp.string(from: startedAt))
        lines.append("Service: \(host)")
        lines.append("Customer: \(customerCode.isEmpty ? "(not set)" : customerCode)")
        lines.append("Result: \(headline) in \(String(format: "%.1f", duration))s")
        lines.append("")

        for group in PayAdvantageSuiteGroup.allCases {
            let rows = results(in: group)
            guard !rows.isEmpty else { continue }
            lines.append("── \(group.rawValue.uppercased()) ──")
            for row in rows {
                let mark = switch row.state {
                case .passed: "PASS"
                case .failed: "FAIL"
                case .skipped: "SKIP"
                }
                lines.append("\(mark)  \(row.check.title)  (\(String(format: "%.2f", row.duration))s)")
                if let detail = row.state.detail {
                    for line in detail.split(separator: "\n") {
                        lines.append("      \(line)")
                    }
                }
                for note in row.evidence {
                    lines.append("      · \(note)")
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
