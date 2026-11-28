import Foundation

/// One provider's complete answer, with how much it is trusted.
nonisolated struct BINProviderAnswer: Sendable {
    let source: String
    /// Position in the trust order. Lower is more trusted.
    let rank: Int
    let details: BINDetails
}

/// Decides a single set of details from several providers' answers.
///
/// Free BIN sources genuinely contradict each other — the same range comes back
/// as a Polish debit card from one and a US credit card from another — so taking
/// whoever answered first is a coin toss dressed up as data. Each field is voted
/// on separately, because a provider can be right about the country and wrong
/// about the bank.
nonisolated enum BINVote {
    /// Votes every field and returns the decided details.
    ///
    /// - Parameters:
    ///   - bin: The range being decided.
    ///   - answers: Every provider that replied, in any order.
    static func decide(bin: String, answers: [BINProviderAnswer]) -> BINDetails {
        var result = BINDetails.empty(bin: bin)
        let usable = answers
            .filter(\.details.hasAnyDetail)
            .sorted { $0.rank < $1.rank }
        guard !usable.isEmpty else { return result }

        result.respondents = usable.count
        result.sources = usable.map(\.source)

        for field in BINField.allCases {
            guard let outcome = decideField(field, among: usable) else { continue }
            result[keyPath: field.keyPath] = outcome.value
            result.attribution[field.rawValue] = outcome.source
            if let disagreement = outcome.disagreement {
                result.disagreements.append(disagreement)
            }
        }

        result.numberLength = decideNumberLength(among: usable)
        result.passesLuhn = decideFlag(among: usable) { $0.passesLuhn }
        result.isPrepaid = decideFlag(among: usable) { $0.isPrepaid }
        result.isLoaded = result.hasAnyDetail
        return result
    }

    // MARK: - One field

    nonisolated private struct FieldOutcome {
        let value: String
        let source: String
        let disagreement: BINDisagreement?
    }

    /// Groups the ballots for one field by normalised value and returns the winner.
    ///
    /// The largest group wins; a tie goes to the group containing the most trusted
    /// provider, which is what makes the primary a primary.
    private static func decideField(
        _ field: BINField,
        among answers: [BINProviderAnswer]
    ) -> FieldOutcome? {
        var groups: [String: [BINProviderAnswer]] = [:]
        var order: [String] = []

        for answer in answers {
            let raw = answer.details[keyPath: field.keyPath]
            guard !raw.isEmpty else { continue }
            let key = normalise(raw, prose: field.isProseValue)
            guard !key.isEmpty else { continue }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(answer)
        }

        guard !order.isEmpty else { return nil }

        var winner = order[0]
        for key in order.dropFirst() {
            let challenger = groups[key] ?? []
            let holder = groups[winner] ?? []
            if challenger.count > holder.count {
                winner = key
            } else if challenger.count == holder.count, bestRank(challenger) < bestRank(holder) {
                winner = key
            }
        }

        guard let winning = groups[winner], let best = winning.first else { return nil }
        let value = best.details[keyPath: field.keyPath]

        // Only worth recording when someone was actually outvoted.
        var disagreement: BINDisagreement?
        if order.count > 1 {
            let rejected = order
                .filter { $0 != winner }
                .compactMap { key -> BINClaim? in
                    guard let loser = groups[key]?.first else { return nil }
                    return BINClaim(source: loser.source, value: loser.details[keyPath: field.keyPath])
                }
            disagreement = BINDisagreement(
                field: field.title,
                chosen: value,
                chosenSource: best.source,
                rejected: rejected
            )
        }

        return FieldOutcome(value: value, source: best.source, disagreement: disagreement)
    }

    /// The best (lowest) rank in a group, used to break ties.
    private static func bestRank(_ group: [BINProviderAnswer]) -> Int {
        group.map(\.rank).min() ?? Int.max
    }

    // MARK: - Non-text fields

    private static func decideNumberLength(among answers: [BINProviderAnswer]) -> Int {
        var counts: [Int: Int] = [:]
        var bestRankFor: [Int: Int] = [:]
        for answer in answers {
            let length = answer.details.numberLength
            guard length > 0 else { continue }
            counts[length, default: 0] += 1
            bestRankFor[length] = min(bestRankFor[length] ?? Int.max, answer.rank)
        }
        return winner(counts: counts, ranks: bestRankFor) ?? 0
    }

    private static func decideFlag(
        among answers: [BINProviderAnswer],
        _ pick: (BINDetails) -> Bool?
    ) -> Bool? {
        var counts: [Bool: Int] = [:]
        var bestRankFor: [Bool: Int] = [:]
        for answer in answers {
            guard let value = pick(answer.details) else { continue }
            counts[value, default: 0] += 1
            bestRankFor[value] = min(bestRankFor[value] ?? Int.max, answer.rank)
        }
        return winner(counts: counts, ranks: bestRankFor)
    }

    /// Most votes wins; a tie goes to whichever value the most trusted source gave.
    private static func winner<T: Hashable>(counts: [T: Int], ranks: [T: Int]) -> T? {
        var champion: T?
        for (value, count) in counts {
            guard let current = champion else {
                champion = value
                continue
            }
            let currentCount = counts[current] ?? 0
            if count > currentCount {
                champion = value
            } else if count == currentCount, (ranks[value] ?? Int.max) < (ranks[current] ?? Int.max) {
                champion = value
            }
        }
        return champion
    }

    // MARK: - Comparison

    /// Reduces a value to the form ballots are counted in.
    ///
    /// Codes compare exactly once cased alike. Names need more: providers vary in
    /// punctuation and legal suffixes, so "JSC Altyn Bank" and "Jsc Altyn Bank."
    /// must land in the same pile or a genuine majority reads as a three-way split.
    static func normalise(_ value: String, prose: Bool) -> String {
        let upper = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard prose else { return upper }
        let stripped = upper.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        let words = String(stripped)
            .split(separator: " ", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !Self.ignoredWords.contains($0) }
        return words.joined(separator: " ")
    }

    /// Company-form words that carry no identity, dropped before comparing names.
    private static let ignoredWords: Set<String> = [
        "SA", "SPA", "SPZOO", "ZOO", "OO", "LTD", "LIMITED", "LLC", "INC", "PLC",
        "NV", "BV", "AG", "GMBH", "AB", "AS", "OY", "NA", "THE", "AND", "CO",
        "COMPANY", "CORP", "CORPORATION", "GROUP", "SP", "Z", "O", "PJSC", "JSC",
        "OJSC", "CJSC", "PT", "SAS", "SARL", "SRL", "KGAA", "EG",
    ]
}
