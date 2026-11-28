import Foundation

/// The sandbox's documented test cards.
///
/// Two separate tables, and the same outcome has a *different* number in each
/// one. Only the two "Success" numbers are shared. Using a payments number in a
/// hold test exercises whatever that number happens to mean on the holds table,
/// which is usually a different outcome entirely — so every fixture here is
/// named for the table it came from.
///
/// The documented refunds table is deliberately absent. The app cannot send a
/// refund, so numbers for one would be eighteen fixtures nothing can exercise.
///
/// In the app target rather than the test target because the in-app test suite
/// runs these against the live sandbox, and a second hand-copied set of numbers
/// is exactly how the tables drifted apart in the first place.
nonisolated enum PayAdvantageTestCards {
    /// What a test number is documented to produce.
    enum Outcome: String, CaseIterable, Sendable {
        case success = "Success"
        case declined = "Declined"
        case insufficientFunds = "Insufficient Funds"
        case fraud = "Fraud"
        case processingError = "Processing Error"
        case undetermined = "Undetermined"
        case lost = "Lost"
        case expired = "Expired"
        case providerIssue = "Provider Issue"

        /// The documented fail code this outcome should come back with, when it
        /// is one the bank reports.
        var expectedFailCode: PayAdvantageFailCode? {
            switch self {
            case .success: nil
            case .declined: .declined
            case .insufficientFunds: .insufficientFunds
            case .fraud: .suspectedFraud
            case .processingError: .processingError
            case .undetermined: .undetermined
            case .lost: .declined
            case .expired: .expired
            case .providerIssue: .processingError
            }
        }
    }

    /// Which documented table a number came from.
    enum Table: String, CaseIterable, Sendable {
        /// Charges taken immediately.
        case payments = "Payments"
        /// Payment authorisations — which is also what a tokenisation is.
        case holds = "Holds"

        var visa: [Outcome: String] {
            switch self {
            case .payments: Payments.visa
            case .holds: Holds.visa
            }
        }

        var mastercard: [Outcome: String] {
            switch self {
            case .payments: Payments.mastercard
            case .holds: Holds.mastercard
            }
        }
    }

    // MARK: - Payments

    enum Payments {
        static let visa: [Outcome: String] = [
            .success: "4631770080000000",
            .declined: "4631770030000001",
            .insufficientFunds: "4631770070000002",
            .fraud: "4631770020000003",
            .processingError: "4631770060000004",
            .undetermined: "4631770010000005",
            .lost: "4631770050000006",
            .expired: "4631770000000007",
            .providerIssue: "4631770040000009",
        ]

        static let mastercard: [Outcome: String] = [
            .success: "5162270010000000",
            .declined: "5162270050000001",
            .insufficientFunds: "5162270000000002",
            .fraud: "5162270090000003",
            .processingError: "5162270040000004",
            .undetermined: "5162270080000005",
            .lost: "5162270030000006",
            .expired: "5162270070000007",
            .providerIssue: "5162270060000009",
        ]
    }

    // MARK: - Holds

    /// Payment authorisations. Note how far these drift from the payments
    /// table: `4631770030000001` is *Declined* for a payment but is not on this
    /// table at all, and `4631770030000050` — which looks nothing like it — is
    /// the Undetermined hold.
    enum Holds {
        static let visa: [Outcome: String] = [
            .success: "4631770080000000",
            .declined: "4631770070000010",
            .insufficientFunds: "4631770060000020",
            .fraud: "4631770050000030",
            .processingError: "4631770090000040",
            .undetermined: "4631770030000050",
            .lost: "4631770020000060",
            .expired: "4631770010000070",
            .providerIssue: "4631770040000090",
        ]

        static let mastercard: [Outcome: String] = [
            .success: "5162270010000000",
            .declined: "5162270000000010",
            .insufficientFunds: "5162270040000020",
            .fraud: "5162270030000030",
            .processingError: "5162270020000040",
            .undetermined: "5162270050000050",
            .lost: "5162270090000060",
            .expired: "5162270080000070",
            .providerIssue: "5162270060000090",
        ]

        /// A hold that goes through and then fails on capture as fraud.
        ///
        /// The Mastercard one sits on a different prefix from every other
        /// Mastercard in these tables — `516222`, not `516227` — which is
        /// exactly the sort of thing a hand-copied number gets wrong.
        static let visaFailsOnCapture = "4631770020000003"
        static let mastercardFailsOnCapture = "5162220020000003"
    }

    // MARK: - Other documented triggers

    /// Security codes that force a particular CVN answer.
    ///
    /// Measured rather than read: only `000` is accepted. Both `111` and `222`
    /// come back as HTTP 422 "Incorrect CVN." — not as a reply carrying a
    /// failed or unknown security-code verdict, which is what the documentation
    /// implies.
    enum CVN {
        static let matched = "000"
        static let failed = "111"
        static let unknown = "222"
    }

    /// A real customer code from the sandbox: the first in its own customer
    /// list, "Test Customer1".
    ///
    /// Was `ABC123`, which has the right shape and reads like a real code but
    /// exists nowhere. Every request carrying it came back "not found", so the
    /// suite failed on setup before it could test a single card.
    static let customerCode = "CJNVSA"

    /// A card number from a named table, or the empty string when the table has
    /// no entry for that outcome.
    static func number(_ outcome: Outcome, from table: Table) -> String {
        table.visa[outcome] ?? ""
    }

    // MARK: - Expiry

    /// An expiry comfortably in the future, so a test card is never refused for
    /// the one reason the test is not about.
    static func futureExpiry(from now: Date = Date()) -> (month: Int, year: Int) {
        let calendar = Calendar(identifier: .gregorian)
        let future = calendar.date(byAdding: .year, value: 3, to: now) ?? now
        let parts = calendar.dateComponents([.month, .year], from: future)
        return (parts.month ?? 12, parts.year ?? 2030)
    }
}
