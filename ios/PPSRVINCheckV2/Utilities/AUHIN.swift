import Foundation

/// Australian Hull Identification Numbers — the boat serial BoatFacts bills on.
///
/// A HIN is the hull's serial and nothing else: 14 characters after normalising,
/// always beginning with the Australian country code `AU`. It has no connection
/// to any tax, registration or personal number, and this module treats it purely
/// as a serial in one of the two shapes NSW Maritime issues:
///
/// **Manufacturer** — `AU` + 3-letter manufacturer identification code + 5-character
/// serial + month letter `A`–`L` + 1-digit production year + 2-digit model year.
/// `AU-QNT48291A525` is QNT, serial 48291, built March, production year 5, model 2025.
///
/// **BoatCode Agent** — `AU` + `WW` + 1 letter, then either a 6-digit serial + 2-character
/// agent code + 1-digit year, or a 5-digit serial + 2-character agent code + 2-digit year.
/// `AU-WWA053548AR7` is the agent format's shorter-year shape.
///
/// Before any of that is checked, the raw text is cleaned: hyphens and spaces come
/// out and the remainder is uppercased. `au-wwa 053548-ar7` and `AUWWA053548AR7`
/// are the same serial.
nonisolated enum AUHIN {

    // MARK: - Cleaning

    /// Hyphens and spaces stripped, uppercased — the form every comparison uses.
    static func normalized(_ raw: String) -> String {
        raw.uppercased().filter { !$0.isWhitespace && $0 != "-" }
    }

    // MARK: - Validation

    /// The verdict for one serial: whether it is a valid AU HIN and, when it is,
    /// which format it is and what its parts say.
    struct Validation: Equatable, Sendable {
        /// Exactly as it was handed in.
        let raw: String
        /// Cleaned form the verdict was reached on.
        let normalized: String
        let isValid: Bool
        /// Why it failed, worded for the log. Empty when valid.
        let error: String?
        /// `"Manufacturer"` or `"BoatCode Agent"` when valid.
        let kind: String?
        /// The readable breakdown, when valid.
        let detail: String?
    }

    /// Validates one raw serial and describes what it is.
    static func validate(_ raw: String) -> Validation {
        let cleaned = normalized(raw)

        guard cleaned.count == 14 else {
            return Validation(
                raw: raw, normalized: cleaned, isValid: false,
                error: "Invalid length (\(cleaned.count) chars instead of 14).",
                kind: nil, detail: nil
            )
        }
        guard cleaned.hasPrefix("AU") else {
            return Validation(
                raw: raw, normalized: cleaned, isValid: false,
                error: "Must start with Australian country code 'AU'.",
                kind: nil, detail: nil
            )
        }

        // BoatCode Agent first: the `WW` authority prefix is unambiguous.
        let characters = Array(cleaned)
        let isAgent = characters[2] == "W" && characters[3] == "W"
        if isAgent, let parsed = parseAgent(cleaned) {
            return Validation(
                raw: raw, normalized: cleaned, isValid: true,
                error: nil, kind: "BoatCode Agent (RMS/Maritime)", detail: parsed
            )
        }
        if isAgent {
            return Validation(
                raw: raw, normalized: cleaned, isValid: false,
                error: "Failed BoatCode Agent format validation.",
                kind: nil, detail: nil
            )
        }

        if let parsed = parseManufacturer(cleaned) {
            return Validation(
                raw: raw, normalized: cleaned, isValid: true,
                error: nil, kind: "Manufacturer", detail: parsed
            )
        }

        // Diagnose the two mistakes people actually make, so the log says why
        // rather than only that the shape did not match.
        let serial = String(characters[5..<10])
        let forbidden = serial.filter { "IOQ".contains($0) }
        if !forbidden.isEmpty {
            let listed = forbidden.map(String.init).joined(separator: ", ")
            return Validation(
                raw: raw, normalized: cleaned, isValid: false,
                error: "Serial number contains forbidden character(s): \(listed).",
                kind: nil, detail: nil
            )
        }
        let month = characters[10]
        if monthMonths[month] == nil {
            return Validation(
                raw: raw, normalized: cleaned, isValid: false,
                error: "Invalid production month code '\(month)' (must be A-L).",
                kind: nil, detail: nil
            )
        }
        return Validation(
            raw: raw, normalized: cleaned, isValid: false,
            error: "Does not match Australian Manufacturer or BoatCode Agent format.",
            kind: nil, detail: nil
        )
    }

    /// Convenience for callers that only care one way or the other.
    static func isValid(_ raw: String) -> Bool {
        validate(raw).isValid
    }

    // MARK: - Format parsers

    /// Manufacturer format: `AU` + 3-letter MIC + 5-character serial + month
    /// letter + production year digit + two-digit model year.
    private static func parseManufacturer(_ cleaned: String) -> String? {
        let characters = Array(cleaned)
        guard characters.count == 14 else { return nil }

        let mic = String(characters[2...4])
        guard mic.allSatisfy({ $0.isLetter && $0.isASCII && $0.isUppercase }) else { return nil }

        let serial = String(characters[5...9])
        guard serial.allSatisfy({ serialCharacters.contains($0) }) else { return nil }

        let month = characters[10]
        guard let monthName = monthMonths[month] else { return nil }

        guard let productionYear = Int(String(characters[11])),
              let modelYear = Int(String(characters[12...13])) else {
            return nil
        }

        return "MIC \(mic), serial \(serial), built \(monthName) (year digit \(productionYear)), model year 20\(modelYear)"
    }

    /// BoatCode Agent format: `AU` + `WW` + 1 letter, then either 6 digits +
    /// 2 agent characters + 1-digit year, or 5 digits + 2 agent characters +
    /// 2-digit year.
    private static func parseAgent(_ cleaned: String) -> String? {
        let characters = Array(cleaned)
        guard characters.count == 14 else { return nil }

        let prefix = String(characters[2...4])
        guard prefix.allSatisfy({ $0.isLetter && $0.isASCII && $0.isUppercase }) else { return nil }

        let tail = String(characters[5...13])

        // Longer serial, shorter year: 6 digits + 2 agent + 1-digit year.
        if let parsed = parseAgentTail(tail, serialLength: 6, yearLength: 1) {
            return "Authority \(prefix), serial \(parsed.serial), agent \(parsed.agent), year affixed \(parsed.year)"
        }

        // Shorter serial, longer year: 5 digits + 2 agent + 2-digit year.
        if let parsed = parseAgentTail(tail, serialLength: 5, yearLength: 2) {
            return "Authority \(prefix), serial \(parsed.serial), agent \(parsed.agent), year affixed \(parsed.year)"
        }

        return nil
    }

    private struct AgentTail {
        let serial: String
        let agent: String
        let year: String
    }

    private static func parseAgentTail(_ tail: String, serialLength: Int, yearLength: Int) -> AgentTail? {
        let characters = Array(tail)
        guard characters.count == 9 else { return nil }
        let serial = String(characters[0..<serialLength])
        guard serial.allSatisfy(\.isNumber) else { return nil }
        let agent = String(characters[serialLength..<serialLength + 2])
        guard agent.allSatisfy({ $0.isNumber || ($0.isLetter && $0.isASCII && $0.isUppercase) }) else { return nil }
        let year = String(characters[(serialLength + 2)...])
        guard year.count == yearLength, year.allSatisfy(\.isNumber) else { return nil }
        return AgentTail(serial: serial, agent: agent, year: year)
    }

    // MARK: - Alphabets

    /// Serial characters exclude `I`, `O` and `Q` — easily mistaken for `1` and `0`
    /// on a transom, so the standard leaves them out.
    private static let serialCharacters: Set<Character> = {
        var set: Set<Character> = []
        for value in UnicodeScalar("0").value...UnicodeScalar("9").value {
            guard let scalar = UnicodeScalar(value) else { continue }
            set.insert(Character(scalar))
        }
        for value in UnicodeScalar("A").value...UnicodeScalar("Z").value {
            guard let scalar = UnicodeScalar(value) else { continue }
            let letter = Character(scalar)
            if !"IOQ".contains(letter) { set.insert(letter) }
        }
        return set
    }()

    /// The month letters, `A` for January through `L` for December.
    private static let monthMonths: [Character: String] = [
        "A": "January", "B": "February", "C": "March", "D": "April",
        "E": "May", "F": "June", "G": "July", "H": "August",
        "I": "September", "J": "October", "K": "November", "L": "December",
    ]

    private static let letters: [Character] = {
        (UnicodeScalar("A").value...UnicodeScalar("Z").value).compactMap { value in
            UnicodeScalar(value).map(Character.init)
        }
    }()

    private static let monthLetters: [Character] = Array("ABCDEFGHIJKL")

    // MARK: - Generation

    /// A randomly generated, format-valid Manufacturer HIN, hyphenated for display.
    static func randomManufacturer() -> String {
        guard let micA = letters.randomElement(),
              let micB = letters.randomElement(),
              let micC = letters.randomElement(),
              let month = monthLetters.randomElement() else {
            return "AU-AAA00000A000"
        }
        let serialChars = Array(serialCharacters)
        let serial = String((0..<5).compactMap { _ in serialChars.randomElement() })
        guard serial.count == 5 else { return "AU-AAA00000A000" }
        let productionYear = String(Int.random(in: 0...9))
        let modelYear = String(format: "%02d", Int.random(in: 0...99))
        return "AU-\(micA)\(micB)\(micC)\(serial)\(month)\(productionYear)\(modelYear)"
    }

    /// A randomly generated, format-valid BoatCode Agent HIN, hyphenated for display.
    static func randomAgent() -> String {
        guard let authorityLetter = letters.randomElement() else {
            return "AU-WWA000000AA0"
        }
        let authority = "WW" + String(authorityLetter)
        // Either shape is valid; pick between them the way the register itself
        // does not care which.
        let serial: String
        let year: String
        if Bool.random() {
            serial = String(format: "%06d", Int.random(in: 0...999_999))
            year = String(Int.random(in: 0...9))
        } else {
            serial = String(format: "%05d", Int.random(in: 0...99_999))
            year = String(format: "%02d", Int.random(in: 0...99))
        }
        let serialChars = Array(serialCharacters)
        let agent = String((0..<2).compactMap { _ in serialChars.randomElement() }).uppercased()
        guard agent.count == 2 else { return "AU-WWA000000AA0" }
        return "AU-\(authority)\(serial)\(agent)\(year)"
    }

    /// A randomly generated valid HIN of either format, hyphenated for display.
    ///
    /// Every generated serial passes `validate` by construction; the assertion
    /// below keeps that true if the alphabets above are ever edited.
    static func randomValid() -> String {
        let generated = Bool.random() ? randomManufacturer() : randomAgent()
        assert(isValid(generated), "Generated HIN failed its own validation: \(generated)")
        return generated
    }
}
