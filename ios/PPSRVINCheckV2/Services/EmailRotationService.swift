import Foundation

@MainActor
final class EmailRotationService {
    static let shared = EmailRotationService()

    /// How far through the current shuffled pass we are.
    private var currentIndex: Int = 0

    /// The order this pass through the pool will use.
    ///
    /// Positions into `emails`, shuffled. Addresses used to be handed out strictly
    /// top to bottom, which meant every run began with the same address, the fifth
    /// check of one run used the same address as the fifth check of the next, and
    /// anything watching the far end saw an identical sequence every time.
    ///
    /// A shuffled *pass* rather than an independent random pick each time, because
    /// the two are quite different: picking at random repeats addresses and starves
    /// others by luck, whereas this still uses every address once before any is
    /// used twice — random order, not random repetition. The pass is reshuffled
    /// when it runs out, so two consecutive laps do not share an order either.
    private var order: [Int] = []

    private let storageKey = "email_csv_list_v1"

    /// Set once the ~490 bundled addresses have been purged from this device.
    ///
    /// Clearing the saved list alone is not enough: `init()` re-seeds from the
    /// default whenever the saved list is empty, so a device that already has the
    /// old list saved would keep it forever without this marker.
    private let purgeKey = "email_list_purged_to_single_v1"

    /// Set once the environment list has replaced the single built-in address.
    ///
    /// Separate from the purge marker so devices that already ran the purge still
    /// pick the environment list up, and so a later edit to the environment does
    /// not silently overwrite a list the user imported by hand afterwards.
    ///
    /// Bumped to v2 when address detection learned to split a list written with no
    /// separators: a device that seeded one unusable blob under v1 has to be given
    /// the corrected split, and this marker is the only record that it ran.
    private let environmentSeedKey = "email_list_seeded_from_environment_v2"

    /// A record of the environment list that was last loaded.
    ///
    /// A one-time marker is not enough: editing the environment entry afterwards
    /// has to reach the device, and the only way to notice an edit is to remember
    /// what was loaded and compare. Holding the list itself rather than a count
    /// catches a re-ordering and a same-length correction too.
    static let environmentFingerprintKey = "email_list_environment_fingerprint_v1"

    /// Set once the pool has been changed by hand, and cleared when the
    /// environment list is deliberately loaded again.
    ///
    /// This is what keeps the automatic pick-up safe. An imported CSV or a
    /// cleared pool is an explicit instruction, so the environment stops
    /// overriding it until "Reload from Environment" is used.
    static let manualControlKey = "email_list_hand_edited_v1"

    /// The name of the public environment entry holding the address list.
    static let environmentKey = "EXPO_PUBLIC_EMAIL_LIST"

    /// The only address the app ships with, used when the environment is empty.
    static let defaultEmails: [String] = ["TEST@ppsr.org.gov.au"]

    var emails: [String] = [] {
        didSet {
            UserDefaults.standard.set(emails, forKey: storageKey)
            // Any change to the pool invalidates the pass built over it: stale
            // positions would either skip new addresses or index past the end.
            reshuffle()
        }
    }

    init() {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: purgeKey) {
            defaults.removeObject(forKey: storageKey)
            defaults.set(true, forKey: purgeKey)
        }

        let fromEnvironment = Self.environmentEmails
        if !fromEnvironment.isEmpty {
            let neverSeeded = !defaults.bool(forKey: environmentSeedKey)
            let configuration = Self.fingerprint(of: fromEnvironment)
            let changed = defaults.string(forKey: Self.environmentFingerprintKey) != configuration
            let handEdited = defaults.bool(forKey: Self.manualControlKey)
            if neverSeeded || (changed && !handEdited) {
                defaults.set(true, forKey: environmentSeedKey)
                defaults.set(configuration, forKey: Self.environmentFingerprintKey)
                defaults.set(false, forKey: Self.manualControlKey)
                store(fromEnvironment, in: defaults)
                return
            }
        }

        let saved = defaults.stringArray(forKey: storageKey) ?? []
        if !saved.isEmpty {
            // Re-run detection over what was saved. A list stored by an older,
            // blunter parser can hold one glued blob or a stray bracket, and a
            // malformed address is typed into the form verbatim.
            let repaired = Self.parse(saved.joined(separator: "\n"))
            if !repaired.isEmpty {
                store(repaired, in: defaults)
                return
            }
        }
        store(fromEnvironment.isEmpty ? Self.defaultEmails : fromEnvironment, in: defaults)
    }

    /// Loads a list and writes it through.
    ///
    /// Property observers do not run during initialisation, so an assignment made
    /// in `init()` would not reach storage on its own.
    private func store(_ list: [String], in defaults: UserDefaults) {
        emails = list
        defaults.set(list, forKey: storageKey)
        // The observer that would normally do this does not run during `init`.
        reshuffle()
    }

    /// A comparable record of one configured list, sensitive to order and case.
    static func fingerprint(of list: [String]) -> String {
        "\(list.count)|" + list.joined(separator: "\n")
    }

    /// The addresses configured in the environment, in the order they were written.
    ///
    /// Read through `allValues` rather than a named property: the environment view
    /// is generated at build time, so a list added later appears here without this
    /// file having to change.
    static var environmentEmails: [String] {
        parse(Config.allValues[environmentKey] ?? "")
    }

    // MARK: - Address detection

    /// Characters that cannot appear in an address, so any of them ends one.
    ///
    /// Includes the quotes and brackets a mail client wraps a name in, the bullets
    /// and dashes a list picks up from a document, and `:` so a `mailto:` prefix
    /// falls away on its own.
    private static let breakCharacters: CharacterSet = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: ",;:|<>()[]{}\"'`\\/*\u{201C}\u{201D}\u{2018}\u{2019}\u{2022}\u{2023}\u{2013}\u{2014}"))

    /// Punctuation that is meaningful inside an address but never at either end.
    private static let edgeNoise = CharacterSet(charactersIn: ".,-_+=&!?#~^%$")

    /// Splits a pasted or imported blob into unique addresses.
    ///
    /// The shape of a pasted list is never predictable: one per line, all on one
    /// line, comma separated, wrapped in angle brackets by a mail client, or — as
    /// happens when a column is copied out of a table or a note — one long run with
    /// no separator at all. Every one of those has to produce the same pool, and
    /// anything that is not a usable address has to be dropped rather than typed
    /// into the PPSR form verbatim.
    static func parse(_ text: String) -> [String] {
        var seen = Set<String>()
        var unique: [String] = []
        for token in normalize(text).components(separatedBy: breakCharacters) {
            let trimmed = token.trimmingCharacters(in: edgeNoise)
            guard trimmed.contains("@") else { continue }
            for address in addresses(in: trimmed) where seen.insert(address.lowercased()).inserted {
                unique.append(address)
            }
        }
        return unique
    }

    /// Repairs the characters a copy/paste round trip introduces.
    ///
    /// The obfuscated `name (at) host (dot) com` spellings are only unwrapped from
    /// brackets unconditionally; the bare word forms are far riskier, so they are
    /// used only when the text holds no `@` at all and is therefore obfuscated
    /// throughout.
    private static func normalize(_ text: String) -> String {
        var result = text
        for invisible in ["\u{FEFF}", "\u{200B}", "\u{200C}", "\u{200D}"] {
            result = result.replacingOccurrences(of: invisible, with: "")
        }
        for fullWidth in ["\u{FF20}", "\u{FE6B}"] {
            result = result.replacingOccurrences(of: fullWidth, with: "@")
        }
        for wrapped in ["(at)", "[at]", "{at}", "(@)"] {
            result = result.replacingOccurrences(of: wrapped, with: "@", options: [.caseInsensitive])
        }
        for wrapped in ["(dot)", "[dot]", "{dot}", "(.)"] {
            result = result.replacingOccurrences(of: wrapped, with: ".", options: [.caseInsensitive])
        }
        if !result.contains("@") {
            result = result.replacingOccurrences(of: " at ", with: "@", options: [.caseInsensitive])
            result = result.replacingOccurrences(of: " dot ", with: ".", options: [.caseInsensitive])
        }
        return result
    }

    /// Every address inside one separator-free token.
    ///
    /// A token holding two `@` signs is two addresses that were written without a
    /// separator between them, so the join has to be found inside the run of text
    /// between the two — the end of one host and the start of the next name.
    private static func addresses(in token: String) -> [String] {
        let characters = Array(token)
        let ats = characters.indices.filter { characters[$0] == "@" }
        guard !ats.isEmpty else { return [] }
        guard ats.count > 1 else {
            return isValidAddress(token) ? [token] : []
        }

        var cuts: [Int] = []
        for index in 0..<(ats.count - 1) {
            if let cut = boundary(in: characters, from: ats[index] + 1, to: ats[index + 1]) {
                cuts.append(cut)
            }
        }

        var pieces: [String] = []
        var start = 0
        for cut in cuts where cut > start {
            pieces.append(String(characters[start..<cut]))
            start = cut
        }
        pieces.append(String(characters[start...]))
        // A run whose join could not be found stays fused and fails validation
        // here, so only the ambiguous pair is lost instead of the whole list.
        return pieces.filter { isValidAddress($0) }
    }

    /// Where a host ends and the next address's name begins, inside `from..<to`.
    ///
    /// Several cuts usually look plausible (`gmail.com|bob` and `gmail.co|mbob`
    /// both split cleanly), so each candidate is scored on how much it looks like
    /// real-world addressing and the strongest one wins. Scoring beats taking the
    /// first or last match: the first would cut `mail.go|ogle.combob` and the last
    /// would cut `x.comfirst.la|st`.
    private static func boundary(in characters: [Character], from start: Int, to end: Int) -> Int? {
        guard start < end else { return nil }

        var best: (cut: Int, score: Int)?
        var index = start
        while index < end {
            guard characters[index] == "." else {
                index += 1
                continue
            }

            let labelStart = index + 1
            var labelEnd = labelStart
            while labelEnd < end, characters[labelEnd] != "." { labelEnd += 1 }

            var length = min(labelEnd - labelStart, longestSuffixLength)
            while length >= 2 {
                let cut = labelStart + length
                // The next address needs a name, so a cut at the very end of the
                // run cannot be the join.
                guard cut < end else {
                    length -= 1
                    continue
                }
                let suffix = String(characters[labelStart..<cut]).lowercased()
                guard let suffixScore = score(forSuffix: suffix) else {
                    length -= 1
                    continue
                }
                let host = String(characters[start..<cut])
                let nextName = String(characters[cut..<end])
                guard isValidDomain(host), isValidLocalPart(nextName) else {
                    length -= 1
                    continue
                }

                var total = suffixScore
                // `com.au`, `co.uk`, `ne.jp`: a country code behind one of these
                // labels is the strongest signal a host is complete.
                if suffix.count == 2,
                   let previous = previousLabel(in: characters, endingAt: index, from: start),
                   countryHierarchyLabels.contains(previous) {
                    total += 30
                }
                // A cut that lands inside a longer suffix — `co` out of `com` —
                // is nearly always the wrong join.
                if let next = nextName.first, isInsideLongerSuffix(suffix + String(next)) {
                    total -= 12
                }
                if knownProviders.contains(registrableName(of: host)) { total += 12 }
                if host.split(separator: ".").count == 2 { total += 5 }
                if nextName.count >= 3 { total += 5 }

                if best == nil || total > best!.score {
                    best = (cut, total)
                }
                length -= 1
            }
            index += 1
        }
        return best?.cut
    }

    /// The dot-delimited label immediately before `endingAt`, within the run.
    private static func previousLabel(in characters: [Character], endingAt: Int, from start: Int) -> String? {
        guard endingAt > start else { return nil }
        var labelStart = endingAt
        while labelStart > start, characters[labelStart - 1] != "." { labelStart -= 1 }
        guard labelStart < endingAt else { return nil }
        return String(characters[labelStart..<endingAt]).lowercased()
    }

    /// The name a host is known by: `gmail` in both `gmail.com` and `gmail.com.au`.
    private static func registrableName(of host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return labels.first ?? "" }
        let last = labels[labels.count - 1]
        if last.count == 2, labels.count >= 3, countryHierarchyLabels.contains(labels[labels.count - 2]) {
            return labels[labels.count - 3]
        }
        return labels[labels.count - 2]
    }

    // MARK: - Validation

    /// Whether a candidate is shaped like something the PPSR form will accept.
    static func isValidAddress(_ candidate: String) -> Bool {
        let halves = candidate.split(separator: "@", omittingEmptySubsequences: false)
        guard halves.count == 2 else { return false }
        return isValidLocalPart(String(halves[0])) && isValidDomain(String(halves[1]))
    }

    private static func isValidLocalPart(_ local: String) -> Bool {
        guard !local.isEmpty, local.count <= 64, !local.contains("..") else { return false }
        guard let first = local.first, let last = local.last else { return false }
        guard first.isLetter || first.isNumber || first == "_" else { return false }
        guard last.isLetter || last.isNumber || last == "_" else { return false }
        let allowed = Set("._%+-'&/=!?^{}|~$*#")
        return local.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || allowed.contains($0)) }
    }

    private static func isValidDomain(_ domain: String) -> Bool {
        guard !domain.isEmpty, domain.count <= 255, !domain.hasPrefix("."), !domain.hasSuffix(".") else {
            return false
        }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard !label.isEmpty, label.count <= 63, !label.hasPrefix("-"), !label.hasSuffix("-") else {
                return false
            }
            guard label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
                return false
            }
        }
        guard let last = labels.last, last.count >= 2, last.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return false
        }
        return true
    }

    // MARK: - Suffix knowledge

    /// The endings that carry almost every real address, scored highest because a
    /// cut at one of them is rarely the wrong guess.
    private static let primarySuffixes: Set<String> = [
        "com", "net", "org", "edu", "gov", "mil", "int", "info", "biz", "mail", "email",
    ]

    /// Endings that are real but far less common, so they lose a tie to the above.
    private static let secondarySuffixes: Set<String> = [
        "name", "pro", "club", "live", "online", "site", "shop", "store", "cloud",
        "tech", "app", "dev", "blog", "news", "xyz", "space", "website", "digital",
        "media", "group", "agency", "solutions", "services", "systems", "network",
        "company", "world", "today", "life", "link", "click", "host", "page", "fun",
        "top", "icu", "vip", "work", "one", "ltd", "inc", "llc", "plus", "zone",
        "team", "run", "fyi", "cyou", "asia", "eu", "art", "bio", "care", "cash",
        "center", "chat", "city", "design", "direct", "energy", "events", "expert",
        "family", "finance", "fit", "global", "guru", "help", "home", "house",
        "institute", "land", "legal", "market", "money", "photo", "pics", "place",
        "plumbing", "post", "press", "pub", "rocks", "sale", "school", "science",
        "show", "social", "software", "studio", "style", "support", "surf", "tax",
        "tips", "tours", "trade", "training", "travel", "video", "wiki", "works",
        "wtf", "zip", "asn", "coop", "aero", "jobs", "mobi", "museum", "tel",
    ]

    /// Labels that sit in front of a country code in a hierarchy: `com.au`, `co.uk`.
    private static let countryHierarchyLabels: Set<String> = [
        "com", "co", "net", "ne", "org", "or", "edu", "ac", "gov", "go", "mil",
        "id", "asn", "in", "gen", "web", "sch", "res", "nom", "info", "biz",
    ]

    /// Hosts common enough that recognising one confirms a cut.
    private static let knownProviders: Set<String> = [
        "gmail", "googlemail", "google", "yahoo", "ymail", "rocketmail", "hotmail",
        "outlook", "live", "msn", "icloud", "me", "mac", "aol", "proton",
        "protonmail", "pm", "gmx", "web", "mail", "yandex", "zoho", "fastmail",
        "tutanota", "tuta", "hushmail", "inbox", "mailfence", "posteo", "runbox",
        "bigpond", "optusnet", "optus", "iinet", "tpg", "telstra", "internode",
        "westnet", "dodo", "exetel", "ozemail", "netspace", "aussiebroadband",
        "comcast", "verizon", "att", "sbcglobal", "bellsouth", "cox", "charter",
        "earthlink", "juno", "netzero", "shaw", "rogers", "sympatico", "telus",
        "btinternet", "sky", "virginmedia", "talktalk", "orange", "wanadoo",
        "free", "laposte", "t-online", "freenet", "libero", "virgilio", "alice",
        "seznam", "onet", "wp", "interia", "mail-ru", "list", "bk", "rambler",
        "qq", "163", "126", "sina", "naver", "daum", "hanmail", "nate", "rediffmail",
    ]

    /// The longest suffix considered, so a candidate scan has a fixed ceiling.
    private static let longestSuffixLength: Int = {
        let longest = primarySuffixes.union(secondarySuffixes).map(\.count).max() ?? 3
        return max(longest, 3)
    }()

    /// Every proper prefix of a known suffix, used to spot a cut inside one.
    private static let suffixPrefixes: Set<String> = {
        var prefixes = Set<String>()
        for suffix in primarySuffixes.union(secondarySuffixes) {
            var partial = ""
            for character in suffix.dropLast() {
                partial.append(character)
                if partial.count >= 2 { prefixes.insert(partial) }
            }
        }
        return prefixes
    }()

    /// How strongly a suffix says "the host ends here", or `nil` if unrecognised.
    ///
    /// Any two-letter label counts as a country code: the list of those changes,
    /// and a two-letter host label that is not one is vanishingly rare.
    private static func score(forSuffix suffix: String) -> Int? {
        if primarySuffixes.contains(suffix) { return 40 }
        if secondarySuffixes.contains(suffix) { return 25 }
        if suffix.count == 2, suffix.allSatisfy({ $0.isASCII && $0.isLetter }) { return 20 }
        return nil
    }

    private static func isInsideLongerSuffix(_ candidate: String) -> Bool {
        let lowered = candidate.lowercased()
        return primarySuffixes.contains(lowered)
            || secondarySuffixes.contains(lowered)
            || suffixPrefixes.contains(lowered)
    }

    // MARK: - Rotation

    /// Builds a fresh random order over the current pool.
    ///
    /// A single-address pool is left alone rather than shuffled: there is nothing
    /// to randomise, and a lap of one would otherwise reshuffle on every check.
    private func reshuffle() {
        currentIndex = 0
        order = emails.isEmpty ? [] : Array(emails.indices).shuffled()
    }

    /// The next address, drawn from the shuffled pass.
    ///
    /// Two guards worth keeping: the pass is rebuilt whenever it has run out *or*
    /// no longer matches the pool, so an address added or removed between checks
    /// can never produce an index past the end of the list.
    func nextEmail() -> String? {
        guard !emails.isEmpty else { return nil }

        if order.count != emails.count || currentIndex >= order.count {
            reshuffle()
        }
        guard currentIndex < order.count else { return nil }

        let position = order[currentIndex]
        currentIndex += 1
        guard emails.indices.contains(position) else { return nil }
        return emails[position]
    }

    /// Which position in the pool the next check will use.
    ///
    /// Read by the pool screen to mark one row NEXT. With a shuffled order this is
    /// genuinely useful information rather than the arithmetic it used to be.
    var nextIndex: Int {
        guard !emails.isEmpty else { return 0 }
        guard order.count == emails.count, currentIndex < order.count else { return 0 }
        return order[currentIndex]
    }

    /// How many addresses are left before the pool is reshuffled.
    var remainingInPass: Int {
        guard order.count == emails.count else { return emails.count }
        return max(0, order.count - currentIndex)
    }

    func importFromCSV(_ text: String) -> Int {
        let unique = Self.parse(text)
        emails = unique
        // An import is an explicit instruction, so stop the environment list from
        // taking over again on the next launch.
        UserDefaults.standard.set(true, forKey: Self.manualControlKey)
        return unique.count
    }

    /// Pulls the environment list in again, for when it changes after first launch.
    ///
    /// - Returns: How many addresses were loaded, or `0` if the environment is empty.
    func reloadFromEnvironment() -> Int {
        let fromEnvironment = Self.environmentEmails
        guard !fromEnvironment.isEmpty else { return 0 }
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: environmentSeedKey)
        defaults.set(Self.fingerprint(of: fromEnvironment), forKey: Self.environmentFingerprintKey)
        defaults.set(false, forKey: Self.manualControlKey)
        emails = fromEnvironment
        return fromEnvironment.count
    }

    /// How many addresses the environment offers, whether or not they are loaded.
    var environmentCount: Int {
        Self.environmentEmails.count
    }

    /// Whether the loaded list is exactly what the environment holds.
    var matchesEnvironment: Bool {
        let fromEnvironment = Self.environmentEmails
        return !fromEnvironment.isEmpty && fromEnvironment == emails
    }

    /// Back to the environment list when there is one, else the built-in address.
    func resetToDefault() {
        let fromEnvironment = Self.environmentEmails
        if fromEnvironment.isEmpty {
            emails = Self.defaultEmails
        } else {
            let defaults = UserDefaults.standard
            defaults.set(Self.fingerprint(of: fromEnvironment), forKey: Self.environmentFingerprintKey)
            defaults.set(false, forKey: Self.manualControlKey)
            emails = fromEnvironment
        }
    }

    func clear() {
        emails.removeAll()
        // Emptying the pool has to survive a relaunch, so it counts as taking
        // the list over by hand.
        UserDefaults.standard.set(true, forKey: Self.manualControlKey)
    }

    var count: Int { emails.count }
    var hasEmails: Bool { !emails.isEmpty }
}
