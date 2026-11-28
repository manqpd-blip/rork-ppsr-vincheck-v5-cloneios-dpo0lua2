import SwiftUI

/// Asks how much of an oversized file to read, before reading any of it.
///
/// Deliberately placed *before* the column screen rather than after it. A gate
/// that appears once the work is already done is not a gate, it is an apology —
/// and on a five-thousand-row export the expensive read is exactly what the user
/// is trying to avoid paying for twice.
struct ImportSizeStep: View {
    @Bindable var model: SpreadsheetImportViewModel
    let onContinue: () -> Void

    private var scan: ImportSizeScan { model.sizeScan ?? ImportSizeScan() }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                headline
                choicesCard
                if isNarrowingTheFile {
                    endCard
                    windowCard
                }
                exclusionCard
                if scan.repeatedInFile > 0 || scan.alreadySaved > 0 || scan.alreadyFailed > 0 || scan.excludedByRules > 0 {
                    breakdownCard
                }
                continueButton
            }
            .padding()
        }
        .scrollDismissesKeyboard(.immediately)
    }

    // MARK: - Headline

    private var headline: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.3.layers.3d.top.filled")
                .font(.system(size: 34))
                .foregroundStyle(.teal)

            Text("\(scan.cardRows.formatted()) cards in this file")
                .font(.title3.bold())
                .contentTransition(.numericText())

            Text("That is more than a screenful and more than a batch. Choose how much of it to bring in — nothing is read until you do.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Choices

    private var choicesCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                if index > 0 { Divider().padding(.leading, 52) }
                choiceRow(option)
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .animation(.snappy(duration: 0.25), value: model.excludesKnownCards)
    }

    private var options: [ImportSizeChoice] {
        scan.choices(excludingKnown: model.excludesKnownCards)
    }

    /// True when a window is actually being cut, which is the only time the end
    /// of the file matters. Taking everything takes it whichever way up it is.
    private var isNarrowingTheFile: Bool {
        if case .latest = model.sizeChoice { return true }
        return false
    }

    private var available: Int {
        model.excludesKnownCards ? scan.newCards : scan.cardRows
    }

    private func choiceRow(_ option: ImportSizeChoice) -> some View {
        Button {
            model.sizeChoice = option
        } label: {
            HStack(spacing: 12) {
                Image(systemName: option.icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(model.sizeChoice == option ? Color.teal : .secondary)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title(for: option))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(detail(for: option))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)

                Image(systemName: model.sizeChoice == option ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(model.sizeChoice == option ? Color.teal : Color.secondary.opacity(0.3))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func title(for option: ImportSizeChoice) -> String {
        switch option {
        case .all:
            let word = model.excludesKnownCards ? "new " : ""
            return "Import all \(available.formatted()) \(word)cards"
        case .latest(let count):
            return "Only the latest \(count.formatted())"
        }
    }

    private func detail(for option: ImportSizeChoice) -> String {
        switch option {
        case .all:
            return model.excludesKnownCards
                ? "Everything in the file that is not already in your list."
                : "The file exactly as it stands, duplicates and all."
        case .latest(let count):
            let skipped = max(0, available - count)
            let side = model.fileEnd == .top ? "first" : "last"
            let rest = model.fileEnd == .top ? "below" : "above"
            return "The \(side) \(count.formatted()) in the file. Skips the \(skipped.formatted()) \(rest) them."
        }
    }

    // MARK: - Which end

    /// Which end of the file counts as newest.
    ///
    /// The gate used to have no such control and no such question: it took the
    /// bottom of the file always, on the reasoning that exports append. Half of
    /// them do not, and on those every "latest 500" quietly delivered the oldest
    /// 500 — a wrong answer that looks exactly like a right one.
    private var endCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Where are the newest cards?")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                ForEach(ImportFileEnd.allCases) { end in
                    endButton(end)
                }
            }

            Text(endDetail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .sensoryFeedback(.selection, trigger: model.fileEnd)
    }

    private func endButton(_ end: ImportFileEnd) -> some View {
        let isOn = model.fileEnd == end
        return Button {
            Task { await model.setFileEnd(end) }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: end.icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(end.label)
                    .font(.caption.weight(.semibold))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(isOn ? Color.teal.opacity(0.18) : Color(.tertiarySystemFill))
            .foregroundStyle(isOn ? Color.teal : .secondary)
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isOn ? Color.teal : .clear, lineWidth: 1.5)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(model.isProcessing)
    }

    private var endDetail: String {
        var parts: [String] = [model.fileEnd.detail]
        if model.endCameFromDates {
            parts.append("Chosen from the dates in this file — change it if that is wrong.")
        } else {
            parts.append("Remembered from your last import.")
        }
        return parts.joined(separator: " ")
    }

    // MARK: - The window

    /// The exact slice the current settings would read, named so a wrong end is
    /// obvious before the expensive read rather than after it.
    @ViewBuilder
    private var windowCard: some View {
        if let window = model.chosenWindow {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "scope")
                        .font(.caption)
                        .foregroundStyle(.teal)
                    Text("What this takes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(window.rowRangeDescription)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }

                if let first = window.firstCard {
                    windowRow(marker: "First", preview: first)
                }
                if let last = window.lastCard, last != window.firstCard {
                    windowRow(marker: "Last", preview: last)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .animation(.snappy(duration: 0.25), value: window)
        }
    }

    private func windowRow(marker: String, preview: ImportRowPreview) -> some View {
        HStack(spacing: 10) {
            Text(marker)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 34, alignment: .leading)
            Text(preview.label)
                .font(.footnote.monospaced())
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Text("row \(preview.sourceRow.formatted())")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Exclusion

    private var exclusionCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                model.excludesKnownCards.toggle()
                if !options.contains(model.sizeChoice) { model.sizeChoice = .all }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: model.excludesKnownCards ? "checkmark.square.fill" : "square")
                        .font(.system(size: 20))
                        .foregroundStyle(model.excludesKnownCards ? Color.teal : Color.secondary.opacity(0.5))

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Exclude cards I already have")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        Text(exclusionDetail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 0)
                }
                .padding(14)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .sensoryFeedback(.selection, trigger: model.excludesKnownCards)
    }

    private var exclusionDetail: String {
        guard model.excludesKnownCards else {
            return "Off: the file comes in whole. Anything you already have will be imported a second time."
        }
        var parts: [String] = []
        if scan.excludedCards > 0 {
            parts.append("Leaves out \(scan.excludedCards.formatted()) of the \(scan.cardRows.formatted()), and every count above is what is left.")
        } else {
            parts.append("On. Nothing in this file is already in your list, so it changes nothing here.")
        }
        if scan.excludedByRules > 0 {
            parts.append("JCB, Discover and expired cards are always left out — see the breakdown below.")
        }
        if scan.alreadyFailed > 0 {
            parts.append("Cards that failed a check before are left out separately, whatever this switch says — the review screen can let them in.")
        }
        return parts.joined(separator: " ")
    }

    // MARK: - Breakdown

    private var breakdownCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What is being left out")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if scan.alreadySaved > 0 {
                breakdownRow(
                    icon: "tray.and.arrow.down",
                    tint: .blue,
                    count: scan.alreadySaved,
                    text: "already in your saved cards"
                )
            }
            if scan.alreadyFailed > 0 {
                breakdownRow(
                    icon: "clock.badge.xmark",
                    tint: .red,
                    count: scan.alreadyFailed,
                    text: "failed a check before — remembered for good, even after the card was deleted"
                )
            }
            if scan.repeatedInFile > 0 {
                breakdownRow(
                    icon: "doc.on.doc",
                    tint: .orange,
                    count: scan.repeatedInFile,
                    text: "repeated further up this same file"
                )
            }
            if scan.excludedJCB > 0 {
                breakdownRow(
                    icon: "j.circle.slash",
                    tint: .pink,
                    count: scan.excludedJCB,
                    text: "JCB — excluded in Settings"
                )
            }
            if scan.excludedDiscover > 0 {
                breakdownRow(
                    icon: "d.circle.slash",
                    tint: .indigo,
                    count: scan.excludedDiscover,
                    text: "Discover — excluded in Settings"
                )
            }
            if scan.expired > 0 {
                breakdownRow(
                    icon: "calendar.badge.exclamationmark",
                    tint: .red,
                    count: scan.expired,
                    text: "already expired — a search on them has a known answer"
                )
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
    }

    private func breakdownRow(icon: String, tint: Color, count: Int, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tint)
                .frame(width: 20)
            Text("**\(count.formatted())** \(text)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Continue

    private var continueButton: some View {
        VStack(spacing: 8) {
            Button(action: onContinue) {
                Text(model.gatedCardCount > 0
                     ? "Read \(model.gatedCardCount.formatted()) Cards"
                     : "Nothing To Read")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
            .disabled(model.gatedCardCount == 0)

            Text("You still get the column check and the full review before anything is saved.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
    }
}
