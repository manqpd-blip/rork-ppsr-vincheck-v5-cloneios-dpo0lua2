import Foundation
import UIKit
import Vision

/// What became of a number that only passed its checksum after a repair.
///
/// Carried on the read rather than worked out again by the caller, because the
/// decision it drives — whether to spend a paid search — must be made from the
/// same evidence the reader used, not from a second guess about it.
nonisolated enum RepairConfirmation: String, Sendable, Equatable {
    /// The number added up as read. Nothing was corrected and nothing was checked.
    case notRepaired
    /// A digit was corrected and the second look is switched off.
    case notChecked
    /// A clean reading of the same line replaced the corrected guess.
    case replacedByAlternative
    /// An independent clean reading landed on exactly the corrected number.
    case upheldByAlternative
    /// The on-device model, given the text again, agreed with the correction.
    case upheldByModel
    /// A digit was corrected and nothing in the evidence corroborates it.
    case unconfirmed

    /// True when a paid search must not be spent on this read.
    var blocksSpending: Bool { self == .unconfirmed }

    /// How the pill and the log explain this read, or nil when there is nothing
    /// worth saying — an ordinary clean read needs no footnote.
    var note: String? {
        switch self {
        case .notRepaired:
            nil
        case .notChecked:
            "One digit did not check out and was corrected."
        case .replacedByAlternative:
            "A digit looked wrong, and a second reading of the same line settled it."
        case .upheldByAlternative:
            "A digit was corrected, and a second reading agreed."
        case .upheldByModel:
            "A digit was corrected, and a second look confirmed it."
        case .unconfirmed:
            "A digit was corrected and nothing confirmed it."
        }
    }
}

/// A card successfully lifted off a screenshot.
nonisolated struct ScreenCardRead: Sendable {
    let card: ParsedCardLine
    let tier: ScreenCheckActivityAttributes.ReadTier
    /// True when a confused digit had to be corrected to make the number valid.
    let didRepairDigit: Bool
    /// The number exactly as it was read, before any correction.
    ///
    /// Empty when nothing was corrected. Kept because the second look needs to
    /// compare rival readings against what was actually on screen, not against the
    /// reader's own guess about it.
    var preRepairNumber: String = ""
    /// What the second look made of a corrected number.
    var confirmation: RepairConfirmation = .notRepaired

    /// How the card is named on the pill: brand and the number in full.
    ///
    /// This used to be brand and last four, with the rest replaced by dots. The
    /// dots are gone — nothing in this app hides a card from the person who owns
    /// it. The pill's own budget shrinks the type if the number is long; it does
    /// not drop digits.
    var cardLabel: String {
        let brand = CardBrand.detect(card.number).rawValue
        return "\(brand) \(card.number)"
    }

    /// The same read, carrying the second look's conclusion.
    func confirmed(as confirmation: RepairConfirmation) -> ScreenCardRead {
        var copy = self
        copy.confirmation = confirmation
        return copy
    }

    /// The same read with a clean reading swapped in for the corrected guess.
    ///
    /// The repair flag is cleared along with it: the number now standing is one the
    /// recognizer actually produced and which adds up on its own, so calling it
    /// repaired afterwards would misreport how it was arrived at.
    func replacingNumber(with number: String) -> ScreenCardRead {
        ScreenCardRead(
            card: ParsedCardLine(
                number: number,
                month: card.month,
                year: card.year,
                cvv: card.cvv,
                didReorderExpiry: card.didReorderExpiry,
                billing: card.billing
            ),
            tier: tier,
            didRepairDigit: false,
            preRepairNumber: preRepairNumber,
            confirmation: .replacedByAlternative
        )
    }
}

/// Reads payment card details off a screenshot, escalating only as far as needed.
///
/// Three tiers, cheapest first. Most screens are settled by tier one without any
/// model inference at all, which is what keeps a press feeling instant; the
/// expensive tiers exist for the screens that genuinely need them.
///
/// Every tier funnels through the same validation gate at the bottom of this file,
/// so no route into the app can produce a card that has not passed its checksum.
/// That gate is the difference between a misread and a wasted paid search.
///
/// ## The fourth tier, and why it is not here
///
/// Handing the screenshot to the on-device model as a *picture* rather than as a
/// transcription is parked, not abandoned. Every spelling of the multimodal prompt
/// API was probed directly against this project's build machine and none of them
/// exist in the SDK it compiles against:
///
/// - `Attachment` — cannot find type 'Attachment' in scope
/// - `Prompt.Attachment` — not a member type of struct 'FoundationModels.Prompt'
/// - `ImageAttachment` — cannot find type 'ImageAttachment' in scope
/// - `LanguageModelSession.Attachment` — not a member type of that class
/// - `PromptAttachment` — cannot find type 'PromptAttachment' in scope
///
/// `PrivateCloudComputeLanguageModel` is absent for the same reason. The capability
/// exists on shipping iPhones; the SDK this project builds against does not carry
/// it, and a deployment target cannot conjure an API the SDK has never heard of.
///
/// The trigger for revisiting is narrow: re-probe one of the five spellings above.
/// If it compiles, the tier slots in ahead of `.cloudVision` with the design already
/// settled — downscale the screenshot, hand it over as a picture, funnel the answer
/// through `validated(_:tier:)` exactly as every other tier does.
///
/// A language-version check (`#if swift(>=…)`) is **not** a substitute for that
/// probe. It reports the compiler's language mode, not the SDK's contents, and
/// reading it as a proxy for SDK age produced a false positive the first time.
nonisolated enum CardScreenReader {
    /// How many alternative readings to take from the recognizer per line.
    ///
    /// The recognizer's own runner-up hypotheses are far better evidence than any
    /// substitution we could invent, because they come from the glyphs actually on
    /// screen. Trying them is the single most effective accuracy win here, and they
    /// are what the second look re-examines when a digit has had to be repaired.
    private static let candidateDepth = 3

    /// Largest run of neighbouring lines joined before parsing.
    ///
    /// Details are routinely split across rows — number on one line, `12/28` and
    /// the code on the next. Four is enough to reunite them while keeping a code
    /// from the far side of the screen out of an unrelated card.
    private static let maximumJoinWindow = 4

    // MARK: - Entry point

    /// Reads the best card on a screenshot, reporting each escalation as it happens.
    ///
    /// - Parameters:
    ///   - imageData: Raw screenshot bytes. Discarded when this call returns.
    ///   - policy: The user's two reader choices, resolved before the read starts.
    ///   - onEscalate: Called before a slower tier starts, so the pill can explain
    ///     why this particular press is taking longer than usual.
    static func read(
        imageData: Data,
        policy: ScreenReaderPolicy = .default,
        onEscalate: @Sendable (ScreenCheckActivityAttributes.ReadTier) async -> Void
    ) async -> ScreenCardRead? {
        guard let cgImage = UIImage(data: imageData)?.cgImage else { return nil }

        // Tier one: on-device text and document recognition. No model inference,
        // no network, typically a fraction of a second.
        let lines = await recognisedLines(in: cgImage)
        var texts = flattened(lines)
        if let transcript = await documentTranscript(in: cgImage) {
            texts.append(contentsOf: transcript.components(separatedBy: .newlines))
        }

        if let read = bestCard(in: texts, tier: .document) {
            return await confirming(read, texts: texts, policy: policy, onEscalate: onEscalate)
        }

        // Tier two: the on-device language model, given the text the recognizer
        // already found. Handles labelling and layouts the parser cannot.
        await onEscalate(.onDeviceModel)
        if let card = await OnDeviceCardExtractor.extract(from: texts),
           let read = validated(card, tier: .onDeviceModel) {
            return await confirming(read, texts: texts, policy: policy, onEscalate: onEscalate)
        }

        // Tier three: a full vision model over the network. The only tier that
        // leaves the device — so it is also the only one the user can switch off,
        // and with it off the chain stops here rather than quietly going anyway.
        guard policy.permittedTiers.contains(.cloudVision) else {
            ScreenCheckLog.info("Cloud reader is off — stopping after the on-device tiers")
            return nil
        }

        // Do not even begin the only network tier until the transport boundary
        // authorizes the current route. Local tiers above remain available while
        // blocked, so this does not unnecessarily restrict on-device reading.
        do {
            try await NetworkController.shared.authorizeTraffic()
        } catch {
            ScreenCheckLog.warning("Cloud reader skipped because the route is blocked: \(error.localizedDescription)")
            return nil
        }

        await onEscalate(.cloudVision)
        if let card = await CloudVisionCardExtractor.extract(imageData: imageData),
           let read = validated(card, tier: .cloudVision) {
            return await confirming(read, texts: texts, policy: policy, onEscalate: onEscalate)
        }

        return nil
    }

    /// Warms the recognition stack so the first press of the day is not the slow one.
    ///
    /// Vision loads its models lazily on first use, which puts roughly a second of
    /// cold start on whichever request happens to be first. Paying that during app
    /// launch instead means the chain is uniformly fast when it actually matters.
    static func prewarm() async {
        let size = CGSize(width: 64, height: 64)
        let renderer = UIGraphicsImageRenderer(size: size)
        let warmup = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ("42" as NSString).draw(
                at: CGPoint(x: 8, y: 8),
                withAttributes: [.font: UIFont.systemFont(ofSize: 24)]
            )
        }
        guard let cgImage = warmup.cgImage else { return }
        _ = await recognisedLines(in: cgImage)
        await OnDeviceCardExtractor.prewarm()
    }

    // MARK: - The second look

    /// Checks a repaired number against the evidence before anything is spent.
    ///
    /// Only ever engages when a digit was actually corrected, which is rare, so an
    /// ordinary press pays nothing for this. A clean read returns untouched.
    private static func confirming(
        _ read: ScreenCardRead,
        texts: [String],
        policy: ScreenReaderPolicy,
        onEscalate: @Sendable (ScreenCheckActivityAttributes.ReadTier) async -> Void
    ) async -> ScreenCardRead {
        guard read.didRepairDigit else { return read }
        guard policy.confirmsRepairedNumber else { return read.confirmed(as: .notChecked) }

        switch RepairedNumberSecondLook.verdict(
            preRepair: read.preRepairNumber,
            repaired: read.card.number,
            texts: texts
        ) {
        case .upheld:
            ScreenCheckLog.info("Repaired number confirmed by a second reading of the same line")
            return read.confirmed(as: .upheldByAlternative)

        case .replaced(let number):
            ScreenCheckLog.info("A clean reading replaced the repaired number")
            return read.replacingNumber(with: number)

        case .unconfirmed:
            return await askingTheModel(about: read, texts: texts, onEscalate: onEscalate)
        }
    }

    /// The fallback pass: the on-device model, on the text, before a search is spent.
    ///
    /// Deliberately skipped when the read came from tier two or three, because in
    /// those cases the model has already had a full pass at exactly this text and
    /// asking it the same question twice is a second wait for the same answer.
    private static func askingTheModel(
        about read: ScreenCardRead,
        texts: [String],
        onEscalate: @Sendable (ScreenCheckActivityAttributes.ReadTier) async -> Void
    ) async -> ScreenCardRead {
        guard read.tier == .document else { return read.confirmed(as: .unconfirmed) }

        await onEscalate(.onDeviceModel)
        guard let card = await OnDeviceCardExtractor.extract(from: texts) else {
            return read.confirmed(as: .unconfirmed)
        }

        if card.number == read.card.number {
            ScreenCheckLog.info("Repaired number confirmed by the on-device model")
            return read.confirmed(as: .upheldByModel)
        }

        // A different number is only worth taking if it stands on its own and is
        // plainly a reading of the same line rather than something else on screen.
        let isCleanRival = Luhn.isValid(card.number)
            && CardBrand.detect(card.number) != .unknown
            && RepairedNumberSecondLook.drift(card.number, read.preRepairNumber)
                <= RepairedNumberSecondLook.maximumDrift
        guard isCleanRival else { return read.confirmed(as: .unconfirmed) }

        ScreenCheckLog.info("The on-device model read the number differently and cleanly")
        return read.replacingNumber(with: card.number)
    }

    // MARK: - Tier one: Vision

    /// Every recognised line with its alternative readings, best first.
    private static func recognisedLines(in image: CGImage) async -> [[String]] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Language correction is actively harmful here: it rewrites digit runs
        // into words the model finds more plausible, which is exactly the wrong
        // instinct when the text is a card number.
        request.usesLanguageCorrection = false
        request.recognitionLanguages = [Locale.Language(identifier: "en-US")]

        do {
            let observations = try await request.perform(on: image)
            return observations.map { observation in
                observation.topCandidates(candidateDepth).map(\.string)
            }
        } catch {
            return []
        }
    }

    /// The structure-aware transcript.
    ///
    /// The document reader keeps a value attached to its label and treats a run of
    /// digits split across a row as one field, which plain line recognition does
    /// not. It is additive rather than a replacement: both readings are parsed and
    /// the better card wins.
    private static func documentTranscript(in image: CGImage) async -> String? {
        var request = RecognizeDocumentsRequest()
        // Same reasoning as the text request: correction rewrites digit runs into
        // words the model prefers, which is the opposite of what a card needs.
        request.textRecognitionOptions.useLanguageCorrection = false
        do {
            let observations = try await request.perform(on: image)
            guard let document = observations.first?.document else { return nil }

            // Paragraphs first, then the whole transcript. The paragraph grouping is
            // the part worth having — it keeps a label with its value and holds a
            // number split across a row together — while the flat transcript is a
            // cheap extra reading for anything the grouping split up.
            var lines = document.paragraphs.map(\.transcript)
            lines.append(document.text.transcript)
            return lines.joined(separator: "\n")
        } catch {
            return nil
        }
    }

    /// Flattens per-line alternatives into a list of texts worth parsing.
    ///
    /// The top reading of every line comes first as a block, so neighbouring lines
    /// can be rejoined in their original order; the runners-up follow individually.
    /// Keeping the runners-up is what makes the second look possible at all.
    private static func flattened(_ lines: [[String]]) -> [String] {
        var texts = lines.compactMap(\.first)
        for line in lines {
            texts.append(contentsOf: line.dropFirst())
        }
        return texts
    }

    // MARK: - Assembly

    /// The most plausible card obtainable from a set of recognised texts.
    private static func bestCard(
        in texts: [String],
        tier: ScreenCheckActivityAttributes.ReadTier
    ) -> ScreenCardRead? {
        var best: ScreenCardRead?
        var bestScore = Int.min

        for candidate in parseCandidates(from: texts) {
            guard let read = validated(candidate, tier: tier) else { continue }
            let candidateScore = score(read)
            if candidateScore > bestScore {
                bestScore = candidateScore
                best = read
            }
        }
        return best
    }

    /// Every card any reading of the text could yield, before validation.
    private static func parseCandidates(from texts: [String]) -> [ParsedCardLine] {
        var found: [ParsedCardLine] = []

        // Each line on its own, raw and with misread letters mapped back to digits.
        for text in texts {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let card = CardLineParser.card(in: trimmed, requireLuhn: false) { found.append(card) }

            let normalised = OCRDigitRepair.normalisingLetters(in: trimmed)
            if normalised != trimmed, let card = CardLineParser.card(in: normalised, requireLuhn: false) {
                found.append(card)
            }
        }

        // Neighbouring lines rejoined, for details split across rows.
        guard texts.count > 1 else { return found }
        for start in texts.indices {
            let limit = min(start + maximumJoinWindow, texts.count)
            guard start + 1 < limit else { continue }
            for end in (start + 1)..<limit {
                let joined = texts[start...end]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                guard !joined.isEmpty else { continue }
                if let card = CardLineParser.card(in: joined, requireLuhn: false) { found.append(card) }

                let normalised = OCRDigitRepair.normalisingLetters(in: joined)
                if normalised != joined, let card = CardLineParser.card(in: normalised, requireLuhn: false) {
                    found.append(card)
                }
            }
        }
        return found
    }

    // MARK: - Validation

    /// The gate every tier passes through before a card can cost money.
    ///
    /// A number that fails its checksum is given exactly one chance: if a single
    /// modelled character confusion explains the failure unambiguously, it is
    /// corrected. Anything else is refused. Rejecting a real card merely means the
    /// user tries again; accepting an invented one spends a paid search.
    private static func validated(
        _ card: ParsedCardLine,
        tier: ScreenCheckActivityAttributes.ReadTier
    ) -> ScreenCardRead? {
        // Month, year and code all have to read as real values before a search
        // is spent. The year used to be skipped entirely, so a misread year
        // reached the form, was rejected there, and cost a paid search to find
        // out what could have been known here for nothing.
        guard CardExpiry.month(from: card.month) != nil else { return nil }
        guard CardExpiry.fullYear(from: card.year) != nil else { return nil }
        let brand = CardNumberRules.detectBrand(card.number)
        guard CardCVVRules.isValidDigits(card.cvv, brand: brand) else { return nil }

        switch OCRDigitRepair.repairingConfusedDigit(in: card.number) {
        case .notNeeded:
            return ScreenCardRead(card: card, tier: tier, didRepairDigit: false)

        case .corrected(let number, let original):
            let repaired = ParsedCardLine(
                number: number,
                month: card.month,
                year: card.year,
                cvv: card.cvv,
                didReorderExpiry: card.didReorderExpiry,
                billing: card.billing
            )
            return ScreenCardRead(
                card: repaired,
                tier: tier,
                didRepairDigit: true,
                preRepairNumber: original,
                // Nothing has looked at this yet. The second look, if it is on,
                // overwrites this before the read leaves the reader.
                confirmation: .notChecked
            )

        case .unresolved:
            return nil
        }
    }

    /// Ranks competing reads when a screen offers more than one card.
    private static func score(_ read: ScreenCardRead) -> Int {
        var total = 0
        if CardBrand.detect(read.card.number) != .unknown { total += 400 }
        switch read.card.number.count {
        case 15, 16: total += 200
        case 13, 14, 19: total += 120
        default: break
        }
        // An untouched reading is better evidence than a corrected one.
        if !read.didRepairDigit { total += 300 }
        return total
    }
}
