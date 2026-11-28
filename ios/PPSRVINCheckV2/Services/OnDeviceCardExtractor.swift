import Foundation
import FoundationModels

/// The four fields the model is asked to pull out of recognised screen text.
///
/// Declared as a generable type rather than parsed out of free prose: asking the
/// model for a typed answer removes the whole class of failure where it replies
/// with a helpful sentence instead of the digits.
@Generable
nonisolated struct ExtractedCardFields {
    @Guide(description: "The payment card number, digits only, no spaces. Empty string if the text contains no card number.")
    var number: String

    @Guide(description: "Expiry month as exactly two digits, 01 through 12. Empty string if absent.")
    var expiryMonth: String

    @Guide(description: "Expiry year as exactly two digits, for example 28 for 2028. Empty string if absent.")
    var expiryYear: String

    @Guide(description: "The card security code, 3 or 4 digits, labelled CVV, CVC, CSC or similar. Empty string if absent.")
    var securityCode: String
}

/// Tier two of the card reader: the on-device language model.
///
/// Given the text tier one already recognised, this handles the layouts a line
/// parser cannot — details buried mid-sentence in a chat message, spread across a
/// table, labelled in an unusual way, or sitting among other long numbers that are
/// not cards. It reasons about which digits are the card rather than pattern
/// matching, which is exactly the gap tier one leaves.
///
/// Everything stays on the phone. The model's answer is never trusted on its own:
/// it is handed straight back to the same validation gate every other tier uses.
nonisolated enum OnDeviceCardExtractor {
    /// Most characters of screen text sent to the model.
    ///
    /// The context window covers input and output together, and a busy screenshot
    /// can recognise into a great deal of text. Card details are almost never at
    /// the very bottom of a long page, so the head of the text is kept.
    private static let maximumInputCharacters = 4_000

    /// Pulls card fields out of recognised screen text, or returns nil.
    static func extract(from texts: [String]) async -> ParsedCardLine? {
        // The only remaining check is whether this particular device has the model
        // switched on and downloaded — a runtime fact, not a version one.
        guard SystemLanguageModel.default.isAvailable else { return nil }

        let joined = texts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        guard !joined.isEmpty else { return nil }
        let input = String(joined.prefix(maximumInputCharacters))

        let session = LanguageModelSession {
            "You extract payment card details from text captured off a phone screen."
            "The text comes from optical character recognition, so it may be noisy, out of order, or contain unrelated numbers."
            "Return ONLY digits in each field, with no spaces, dashes or labels."
            "A card number is 13 to 19 digits. DO NOT return a phone number, an order number, a reference number, an account number or a date as the card number."
            "The security code is the 3 or 4 digit value near the card, often labelled CVV, CVC, CSC or Security Code."
            "If a field genuinely is not present, return an empty string for it. DO NOT invent or guess any value."
        }

        do {
            let response = try await session.respond(
                to: "Extract the payment card details from this screen text:\n\n\(input)",
                generating: ExtractedCardFields.self,
                // Deterministic: the same screen must always read the same way, and
                // there is exactly one right answer here to sample towards.
                options: GenerationOptions(sampling: .greedy)
            )
            return assemble(response.content)
        } catch {
            // A refusal, a context overflow or an unavailable model must never take
            // the whole chain down — tier three is still to come.
            return nil
        }
    }

    /// Loads the model ahead of time so tier two is not paying a cold start.
    static func prewarm() async {
        guard SystemLanguageModel.default.isAvailable else { return }
        LanguageModelSession().prewarm()
    }

    /// Turns the model's answer into a parsed line, rejecting anything malformed.
    ///
    /// The model is treated as an untrusted witness. Its output is reassembled into
    /// the app's own pipe format and handed to the same parser that reads a pasted
    /// line, so a hallucinated field cannot enter through a side door.
    private static func assemble(_ fields: ExtractedCardFields) -> ParsedCardLine? {
        let number = fields.number.filter(\.isNumber)
        let month = CardLineParser.twoDigit(fields.expiryMonth)
        let year = CardLineParser.twoDigit(fields.expiryYear)
        let cvv = fields.securityCode.filter(\.isNumber)

        guard number.count >= 13, number.count <= 19 else { return nil }
        guard cvv.count == 3 || cvv.count == 4 else { return nil }
        guard let monthValue = Int(month), (1...12).contains(monthValue) else { return nil }
        guard year != "00" else { return nil }

        return CardLineParser.card(in: "\(number)|\(month)|\(year)|\(cvv)", requireLuhn: false)
    }
}
