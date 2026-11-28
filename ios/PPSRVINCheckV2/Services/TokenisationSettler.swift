import Foundation

/// Waits for an unclear tokenisation to become a real answer.
///
/// The payment service does not always finish inside one request. A slow
/// authorisation comes back wrapped in `{"Result": …}` under an HTTP 504, and
/// there is nothing wrong with that reply except that it is not finished yet —
/// ask again a moment later and the same attempt reads as stored or refused.
///
/// Until now the app recorded that first non-answer as the verdict and left the
/// card looking unknown until somebody opened it and pressed refresh. This does
/// by itself exactly what that person was doing by hand: re-asks about the
/// attempt already made, by its own reference, several times over about half a
/// minute. Nothing is ever re-sent — a second send would be a second card
/// authorisation, which is the one thing this whole area exists to avoid.
nonisolated enum TokenisationSettler {
    /// Waits between re-asks, in milliseconds.
    ///
    /// Front-loaded and then backed off: most slow answers settle within a few
    /// seconds, and the long tail is not worth hammering. Six re-asks spanning
    /// about thirty-one seconds, which is roughly how long a person waits before
    /// pressing refresh themselves.
    static let waitsMilliseconds: [Int] = [1_200, 2_000, 3_000, 5_000, 8_000, 12_000]

    /// What the settling produced.
    struct Settled: Sendable {
        /// The answer to record: the last one received, whatever it is.
        let result: PayAdvantageTokeniseResult
        /// How many times the attempt was re-asked about.
        let reasks: Int
        /// True when a re-ask turned an unclear answer into a real one.
        var didSettle: Bool { reasks > 0 && !Self.isUnclear(result) }

        static func isUnclear(_ result: PayAdvantageTokeniseResult) -> Bool {
            if case .undetermined = result { return true }
            return false
        }
    }

    /// Re-asks about an attempt until it settles, the waits run out, or the run
    /// is cancelled.
    ///
    /// - Parameters:
    ///   - initial: The answer the send produced. Returned untouched unless it
    ///     is unclear — a decline or a stored card is already final, and
    ///     re-asking about a finished attempt would only invite a different
    ///     answer to the same question.
    ///   - externalID: The attempt's own reference, which is what the lookup
    ///     asks by.
    ///   - authorizationCode: The service's code, when the attempt produced one.
    ///   - sleep: Injected so tests settle instantly instead of waiting half a
    ///     minute of real time.
    static func settle(
        initial: PayAdvantageTokeniseResult,
        externalID: String,
        authorizationCode: String? = nil,
        service: any TokenisationServicing,
        waits: [Int] = waitsMilliseconds,
        sleep: @Sendable (Int) async -> Void = { milliseconds in
            try? await Task.sleep(for: .milliseconds(milliseconds))
        }
    ) async -> Settled {
        guard Settled.isUnclear(initial) else { return Settled(result: initial, reasks: 0) }

        var latest = initial
        var reasks = 0

        for wait in waits {
            if Task.isCancelled { break }
            await sleep(wait)
            if Task.isCancelled { break }

            let answer = await service.checkStatus(
                externalID: externalID,
                authorizationCode: authorizationCode
            )
            reasks += 1

            switch answer {
            case .tokenised, .declined:
                // A real verdict. Nothing later can improve on it.
                return Settled(result: answer, reasks: reasks)
            case .requestRejected:
                // The service is refusing requests, not answering about this
                // card. Asking again would produce the same refusal, and the
                // caller needs to hear about it rather than about the card.
                return Settled(result: answer, reasks: reasks)
            case .notAttempted:
                // The *lookup* could not be made — no login, or the run was
                // stopped. That says nothing about the send, so the original
                // unclear answer stands rather than being overwritten by a
                // problem with the question.
                return Settled(result: latest, reasks: reasks)
            case .undetermined:
                // Still in flight, or genuinely unknown. Keep the newest wording,
                // since a later reason describes the situation better than the
                // transport error that started it, and wait again.
                latest = answer
            }
        }

        return Settled(result: latest, reasks: reasks)
    }
}
