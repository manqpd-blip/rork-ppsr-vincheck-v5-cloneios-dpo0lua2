import SwiftUI
import UIKit

/// Final review. Nothing is written to storage until Confirm is tapped.
struct ImportReviewStep: View {
    let model: SpreadsheetImportViewModel
    /// Held only for the preference that decides whether Confirm also starts a run.
    let vm: AutomationViewModel
    let onConfirm: () -> Void

    @State private var expanded: Set<ImportBucket> = []
    @State private var animatedCounts: Bool = false
    @State private var showsUnreadable: Bool = false
    @State private var asksHowToProceed: Bool = false
    @State private var copiedNote: Bool = false

    private var preview: ImportPreview? { model.preview }

    private var unreadableRows: [UnreadableRow] { preview?.unreadableRows ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let preview {
                    summaryCard(preview)
                    ForEach(ImportBucket.allCases) { bucket in
                        let cards = preview.cards(in: bucket)
                        if !cards.isEmpty {
                            BucketSection(
                                bucket: bucket,
                                cards: cards,
                                isExpanded: expanded.contains(bucket),
                                onToggle: { toggle(bucket) }
                            )
                        }
                    }
                    if !preview.unreadableRows.isEmpty {
                        ImportUnreadableSection(
                            rows: preview.unreadableRows,
                            isExpanded: showsUnreadable,
                            onToggle: { withAnimation(.snappy) { showsUnreadable.toggle() } },
                            onCopy: copyUnreadable
                        )
                    }
                    options(preview)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding()
            .padding(.bottom, 90)
        }
        .safeAreaInset(edge: .bottom) { confirmBar }
        .onAppear {
            withAnimation(.snappy.delay(0.1)) { animatedCounts = true }
        }
        .confirmationDialog(
            unreadableTitle,
            isPresented: $asksHowToProceed,
            titleVisibility: .visible
        ) {
            Button(importAnywayTitle) { onConfirm() }
            Button(copyRowsTitle) {
                copyUnreadable()
            }
            Button("Keep reviewing", role: .cancel) {
                withAnimation(.snappy) { showsUnreadable = true }
            }
        } message: {
            Text("Nothing in those rows can become a card. Everything else is unaffected.")
        }
    }

    private var unreadableTitle: String {
        let count: Int = unreadableRows.count
        let plural: String = count == 1 ? "" : "s"
        return "\(count) row\(plural) could not be read"
    }

    private var importAnywayTitle: String {
        let count: Int = model.cardsToImport.count
        let skipped: Int = unreadableRows.count
        let base = "Import \(count) and skip \(skipped)"
        // The primary button says "and start testing", but this dialog replaces it
        // whenever a row failed — so the promise has to be repeated here or the run
        // starts from a button that never mentioned it.
        return vm.startsTestingAfterImport ? "\(base), then test" : base
    }

    private var copyRowsTitle: String {
        let count: Int = unreadableRows.count
        let plural: String = count == 1 ? "" : "s"
        return "Copy the \(count) row\(plural)"
    }

    /// Hands the failed rows back exactly as they were written.
    private func copyUnreadable() {
        guard let preview, !preview.unreadableText.isEmpty else { return }
        UIPasteboard.general.string = preview.unreadableText
        CopiedCardActivityController.shared.copiedSomethingElse()
        withAnimation(.snappy) { copiedNote = true }
    }

    private func startImport() {
        if unreadableRows.isEmpty {
            onConfirm()
        } else {
            asksHowToProceed = true
        }
    }

    private func toggle(_ bucket: ImportBucket) {
        withAnimation(.snappy) {
            if expanded.contains(bucket) {
                expanded.remove(bucket)
            } else {
                expanded.insert(bucket)
            }
        }
    }

    private func summaryCard(_ preview: ImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(preview.sourceName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(preview.sheetName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.teal)
                    Text("\(preview.parsedCardCount) \(preview.parsedCardCount == 1 ? "card" : "cards") parsed")
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.teal.opacity(0.12), in: Capsule())
            }

            HStack(spacing: 10) {
                ForEach(ImportBucket.allCases) { bucket in
                    CountTile(
                        bucket: bucket,
                        count: preview.count(of: bucket),
                        isAnimated: animatedCounts
                    )
                }
            }

            if preview.excludedNonCardCount > 0 {
                Label(
                    "\(preview.excludedNonCardCount) non-card or non-Luhn row\(preview.excludedNonCardCount == 1 ? "" : "s") excluded automatically.",
                    systemImage: "line.3.horizontal.decrease.circle"
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            if let narrowing = narrowingNote {
                Label(narrowing, systemImage: "line.3.horizontal.decrease")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if preview.excludedCount > 0 {
                Label(
                    "\(preview.excludedCount) left out by the import rules — JCB, Discover or already expired.",
                    systemImage: "line.3.horizontal.decrease.circle"
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            if model.previouslyFailedCount > 0 {
                Label(
                    "\(model.previouslyFailedCount) card(s) in this file failed a check before and were "
                        + "left out. Switch below to bring them in anyway.",
                    systemImage: "clock.badge.xmark"
                )
                .font(.caption2)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }

            if preview.unreadableRowCount > 0 {
                Label(
                    "\(preview.unreadableRowCount) row(s) could not be read. Each one is listed below with its reason.",
                    systemImage: "xmark.octagon.fill"
                )
                .font(.caption2)
                .foregroundStyle(.red)
            }
            if copiedNote {
                Label("Unreadable rows copied", systemImage: "checkmark.circle.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.teal)
                    .transition(.opacity)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 14))
    }

    /// Says the file was narrowed, when it was.
    ///
    /// Without this the review screen shows 500 cards from a file the user knows
    /// holds four thousand, with nothing anywhere saying why — which reads as the
    /// import having failed rather than having done what was asked.
    private var narrowingNote: String? {
        guard model.didAskAboutSize, let scan = model.sizeScan else { return nil }
        var parts: [String] = []
        switch model.sizeChoice {
        case .all:
            break
        case .latest(let count):
            parts.append("the latest \(count.formatted()) of \(scan.cardRows.formatted())")
        }
        if model.excludesKnownCards {
            let known = scan.alreadySaved + scan.alreadyFailed
            if known > 0 {
                parts.append("\(known.formatted()) already saved or already dead left out")
            }
        }
        if scan.excludedByRules > 0 {
            parts.append("\(scan.excludedByRules.formatted()) left out by the import rules")
        }
        guard !parts.isEmpty else { return nil }
        return "You chose " + parts.joined(separator: ", with ") + "."
    }

    /// The switches that change what Confirm actually does.
    ///
    /// One card rather than each floating on its own, because they answer the same
    /// question — what happens to these cards the moment the button is pressed —
    /// and reading them together is how their interaction becomes obvious.
    private func options(_ preview: ImportPreview) -> some View {
        VStack(spacing: 0) {
            if preview.count(of: .duplicate) > 0 {
                duplicateToggle(preview)
                Divider().padding(.leading, 16)
            }
            if model.previouslyFailedCount > 0 || model.includesPreviouslyFailed {
                previouslyFailedToggle
                Divider().padding(.leading, 16)
            }
            testAfterImportToggle
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 14))
    }

    /// Whether cards that already failed a check are allowed back in.
    ///
    /// Off, and it stays off unless it is ticked. Every card it lets in is a
    /// second paid search on a number the app has already watched fail, which is
    /// a decision worth making on purpose rather than one to inherit from a
    /// spreadsheet somebody re-exported.
    private var previouslyFailedToggle: some View {
        Toggle(isOn: Binding(
            get: { model.includesPreviouslyFailed },
            set: { include in
                Task { await model.setIncludesPreviouslyFailed(include) }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Import cards that failed before")
                    .font(.subheadline)
                Text(previouslyFailedDetail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(.orange)
        .padding(16)
        .sensoryFeedback(.selection, trigger: model.includesPreviouslyFailed)
    }

    private var previouslyFailedDetail: String {
        guard !model.includesPreviouslyFailed else {
            return "On. Cards this app has already watched fail are being imported again, "
                + "and each one costs another search to re-check."
        }
        let count = model.previouslyFailedCount
        return "Off. \(count) card\(count == 1 ? " was" : "s were") left out because a check on "
            + "\(count == 1 ? "it" : "them") already failed — even if the card itself was deleted since."
    }

    private func duplicateToggle(_ preview: ImportPreview) -> some View {
        let duplicates = preview.count(of: .duplicate)
        return Toggle(isOn: Binding(
            get: { model.skipDuplicates },
            set: { model.skipDuplicates = $0 }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Skip the \(duplicates) duplicate(s)")
                    .font(.subheadline)
                Text(duplicateToggleDetail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .tint(.teal)
        .padding(16)
    }

    /// Whether Confirm also kicks off a run on the cards it just brought in.
    ///
    /// Off by default and it stays off until it is ticked, because every card it
    /// starts is a paid search. The detail line under it is written from live
    /// state rather than being a fixed sentence: what actually happens depends on
    /// how many cards there are and whether a run is already going, and a switch
    /// that describes a different outcome from the one you get is worse than no
    /// description at all.
    private var testAfterImportToggle: some View {
        Toggle(isOn: Binding(
            get: { vm.startsTestingAfterImport },
            set: { vm.startsTestingAfterImport = $0 }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Start testing imports instantly")
                    .font(.subheadline)
                Text(testAfterImportDetail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(.teal)
        .padding(16)
    }

    private var testAfterImportDetail: String {
        guard vm.startsTestingAfterImport else {
            return "Off. Imported cards wait in the queue until you press Run. Applies to pasted cards too."
        }
        if vm.isRunning {
            return "A run is already going, so these cards will join the queue and wait for it to finish."
        }
        let count: Int = model.cardsToImport.count
        let cap: Int = vm.batchCap.rawValue
        if count > cap {
            return "A run starts the moment they land — the first \(cap), then the rest wave by wave. Only these cards, not the rest of your queue."
        }
        let subject: String = count == 1 ? "this card" : "these \(count) cards"
        return "A run starts on \(subject) the moment they land. Nothing else in your queue is touched."
    }

    private var duplicateToggleDetail: String {
        model.didAskAboutSize && !model.excludesKnownCards
            ? "You asked for the file as it stands, so these were kept. Turn this on to leave them out after all."
            : "Off by default, so nothing is left behind unless you say so."
    }

    private var confirmBar: some View {
        let count = model.cardsToImport.count
        return VStack(spacing: 0) {
            Divider()
            Button(action: startImport) {
                Text(confirmTitle(count))
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
            .disabled(count == 0)
            .padding(.horizontal)
            .padding(.vertical, 10)
        }
        .background(.bar)
    }

    /// Says what the button does, including the part that costs money.
    private func confirmTitle(_ count: Int) -> String {
        guard count > 0 else { return "Nothing to import" }
        let noun: String = "card\(count == 1 ? "" : "s")"
        return vm.startsTestingAfterImport
            ? "Import \(count) \(noun) and start testing"
            : "Import \(count) \(noun)"
    }
}

// MARK: - Count tile

private struct CountTile: View {
    let bucket: ImportBucket
    let count: Int
    let isAnimated: Bool

    private var tint: Color {
        switch bucket {
        case .ready: .teal
        case .repaired: .blue
        case .flagged: .orange
        case .duplicate: .secondary
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            Text("\(isAnimated ? count : 0)")
                .font(.system(.title2, design: .rounded).weight(.bold))
                .monospacedDigit()
                .foregroundStyle(count == 0 ? Color.secondary : tint)
                .contentTransition(.numericText())
            Text(bucket.title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(tint.opacity(count == 0 ? 0.05 : 0.12))
        .clipShape(.rect(cornerRadius: 10))
    }
}

// MARK: - Bucket section

private struct BucketSection: View {
    let bucket: ImportBucket
    let cards: [StagedCard]
    let isExpanded: Bool
    let onToggle: () -> Void

    /// Rows rendered when expanded, capped so a huge file stays responsive.
    private static let visibleLimit = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(bucket.title) \u{00B7} \(cards.count)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(bucket.explanation)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(16)
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider().padding(.leading, 16)
                LazyVStack(spacing: 0) {
                    ForEach(cards.prefix(Self.visibleLimit)) { card in
                        StagedCardRow(card: card)
                        Divider().padding(.leading, 16)
                    }
                    if cards.count > Self.visibleLimit {
                        Text("and \(cards.count - Self.visibleLimit) more")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                }
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 14))
    }
}

// MARK: - One staged row

private struct StagedCardRow: View {
    let card: StagedCard

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("Row \(card.sourceRow)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Text(card.brand.rawValue)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("\(card.expiryMonth)/\(card.expiryYear)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if card.didRepairCheckDigit {
                repairedNumber
            } else {
                Text(CardDigits.grouped(card.number))
                    .font(.system(.caption, design: .monospaced).weight(.medium))
            }

            if !card.billing.cardholderName.isEmpty || !card.billing.singleLine.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    if !card.billing.cardholderName.isEmpty {
                        Text(card.billing.cardholderName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if !card.billing.singleLine.isEmpty {
                        Text(card.billing.singleLine)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                    }
                }
            }

            if !card.stateOriginal.isEmpty, card.stateOriginal != card.billing.state {
                HStack(spacing: 5) {
                    Text(card.stateOriginal)
                        .strikethrough()
                        .foregroundStyle(.tertiary)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 8))
                        .foregroundStyle(.tertiary)
                    Text(card.billing.state.isEmpty ? "blank" : card.billing.state)
                        .foregroundStyle(.teal)
                    Text(card.stateReason)
                        .foregroundStyle(.quaternary)
                        .lineLimit(1)
                }
                .font(.caption2)
            }

            ForEach(card.flags) { flag in
                FlagLabel(flag: flag)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Shows the damaged and recovered numbers so the changed digit is obvious.
    private var repairedNumber: some View {
        FlowLayout(spacing: 6, lineSpacing: 3) {
            Text(CardDigits.grouped(card.originalNumber))
                .strikethrough()
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            Image(systemName: "arrow.right")
                .font(.system(size: 8))
                .foregroundStyle(.tertiary)
            Text(CardDigits.grouped(card.number))
                .foregroundStyle(.blue)
                .fontWeight(.semibold)
                .lineLimit(1)
        }
        .font(.system(.caption, design: .monospaced))
    }
}

private struct FlagLabel: View {
    let flag: ImportFlag

    private var tint: Color {
        switch flag.severity {
        case .repaired: .blue
        case .warning: .orange
        case .info: .secondary
        }
    }

    private var icon: String {
        switch flag.severity {
        case .repaired: "wrench.adjustable.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 9))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(flag.message)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
