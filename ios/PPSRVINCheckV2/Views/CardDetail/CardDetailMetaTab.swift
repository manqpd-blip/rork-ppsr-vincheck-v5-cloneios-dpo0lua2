import SwiftUI

/// Lookup, history, notes, and provenance — about the card rather than from it.
struct CardDetailMetaTab: View {
    let card: TestCard
    let vm: AutomationViewModel
    @Bindable var toast: CopyToast
    @Binding var isRefreshingBIN: Bool
    @Binding var issuerURLToOpen: URL?

    var body: some View {
        lookupSection
        importNotesSection
        historySection
        CardNotesSection(card: card) { vm.persistCards() }
        provenanceSection
    }

    private var countryName: String {
        guard let details = card.binData else { return card.billing?.country ?? "" }
        let typed = card.billing?.country ?? ""
        if !typed.isEmpty { return typed }
        return details.country.isEmpty ? details.countryCode : details.country
    }

    private var bankName: String {
        let typed = card.billing?.bank ?? ""
        if !typed.isEmpty { return typed }
        return card.binData?.issuer ?? ""
    }

    @ViewBuilder
    private var lookupSection: some View {
        if let binData = card.binData, binData.isLoaded {
            Section {
                lookupRow("BIN", card.binPrefix, monospaced: true)
                if !binData.scheme.isEmpty {
                    votedRow(.scheme, in: binData, value: binData.scheme.capitalized)
                }
                if !binData.brandVariant.isEmpty, binData.brandVariant.lowercased() != binData.scheme.lowercased() {
                    votedRow(.brandVariant, in: binData, value: binData.brandVariant)
                }
                if !binData.type.isEmpty {
                    votedRow(.type, in: binData, value: typeDisplay(binData))
                }
                if !binData.category.isEmpty {
                    votedRow(.category, in: binData, value: binData.category.capitalized)
                }
                if binData.numberLength > 0 {
                    LabeledContent("Number length") {
                        Text("\(binData.numberLength) digits")
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundStyle(card.number.count == binData.numberLength ? Color.secondary : Color.orange)
                    }
                }
                if let luhn = binData.passesLuhn {
                    LabeledContent("Checksum") {
                        Label(
                            luhn ? "Valid" : "Fails",
                            systemImage: luhn ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.subheadline)
                        .foregroundStyle(luhn ? .green : .orange)
                    }
                }
            } header: {
                lookupHeader
            } footer: {
                if binData.respondents > 1 {
                    Text(sourcesFooter(binData))
                }
            }

            if binData.hasIssuerDetail {
                Section("Issuing Bank") {
                    if !binData.issuer.isEmpty {
                        votedRow(.issuer, in: binData, value: binData.issuer)
                    }
                    if !binData.issuerCity.isEmpty {
                        votedRow(.issuerCity, in: binData, value: binData.issuerCity)
                    }
                    if !binData.issuerPhone.isEmpty {
                        CardCopyRow(
                            label: "Phone",
                            value: binData.issuerPhone,
                            isMonospaced: true,
                            onCopy: { label, value in toast.copy(value, named: label) }
                        )
                    }
                    if !binData.issuerURL.isEmpty {
                        if let url = issuerLink(binData.issuerURL) {
                            Button {
                                issuerURLToOpen = url
                            } label: {
                                Label(binData.issuerURL, systemImage: "safari")
                                    .font(.subheadline)
                                    .lineLimit(1)
                            }
                        } else {
                            LabeledContent("Website", value: binData.issuerURL)
                        }
                    }
                }
            }

            if binData.hasCountryDetail {
                Section("Issuing Country") {
                    LabeledContent("Country") {
                        HStack(spacing: 6) {
                            if !binData.flag.isEmpty {
                                Text(binData.flag)
                            }
                            Text(binData.country.isEmpty ? binData.countryCode : binData.country)
                        }
                    }
                    if let clash = binData.disagreement(for: .country) {
                        disagreementNote(clash)
                    }
                    if !binData.countryCode.isEmpty {
                        lookupRow("Code", codeDisplay(binData), monospaced: true)
                    }
                    if !binData.currency.isEmpty {
                        lookupRow("Currency", binData.currency, monospaced: true)
                    }
                    if !binData.continent.isEmpty {
                        votedRow(.continent, in: binData, value: binData.continentName)
                    }
                    if !binData.dialCode.isEmpty {
                        lookupRow("Dialling code", binData.dialCode, monospaced: true)
                    }
                }
            }
        } else {
            Section {
                if isRefreshingBIN || card.binData == nil {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Looking up this card's range…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    // Honest about having nothing rather than spinning forever:
                    // every provider was asked and none knew this range.
                    VStack(alignment: .leading, spacing: 6) {
                        Label("No details found for BIN \(card.binPrefix)", systemImage: "questionmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("None of the lookup sources recognised this card range. Refresh to ask again — it costs nothing.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            } header: {
                lookupHeader
            }
        }
    }

    private func lookupRow(_ label: String, _ value: String, monospaced: Bool) -> some View {
        LabeledContent(label) {
            Text(value)
                .font(monospaced ? .system(.subheadline, design: .monospaced) : .subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var lookupHeader: some View {
        HStack {
            Text("What The Lookup Knows")
            Spacer()
            Button {
                refreshBINData()
            } label: {
                if isRefreshingBIN {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .labelStyle(.titleAndIcon)
                }
            }
            .disabled(isRefreshingBIN)
            .textCase(nil)
        }
    }

    /// "Agreed by 3 sources: handyapi, wellcart, antipublic" under the card facts.
    private func sourcesFooter(_ binData: BINDetails) -> String {
        let list = binData.sources.joined(separator: ", ")
        let verb = binData.hasDisagreements ? "Decided by a vote of" : "Agreed by"
        return "\(verb) \(binData.respondents) sources: \(list)"
    }

    /// A detail row that also says which lookup source supplied it.
    ///
    /// Where the sources contradicted each other, the losing answers are printed
    /// underneath: a bank name that looks wrong can then be traced to whoever said
    /// it, instead of being an anonymous mistake the app appears to have invented.
    @ViewBuilder
    private func votedRow(_ field: BINField, in binData: BINDetails, value: String) -> some View {
        LabeledContent(field.title) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(value)
                    .font(.subheadline)
                let source = binData.source(for: field)
                if !source.isEmpty {
                    Text(source)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        if let clash = binData.disagreement(for: field) {
            disagreementNote(clash)
        }
    }

    private func disagreementNote(_ clash: BINDisagreement) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "arrow.triangle.branch")
                .font(.caption2)
                .foregroundStyle(.orange)
            Text("Sources disagreed — also seen as \(clash.rejectedSummary)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// credit / debit / prepaid, with prepaid noted when the type does not say so.
    private func typeDisplay(_ binData: BINDetails) -> String {
        var text = binData.type.capitalized
        if binData.isPrepaid == true, !binData.type.lowercased().contains("prepaid") {
            text += " · Prepaid"
        }
        return text
    }

    private func codeDisplay(_ binData: BINDetails) -> String {
        binData.countryCodeAlpha3.isEmpty
            ? binData.countryCode
            : "\(binData.countryCode) · \(binData.countryCodeAlpha3)"
    }

    /// These APIs return bare hostnames, which `URL` alone will not open.
    private func issuerLink(_ raw: String) -> URL? {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return URL(string: raw)
        }
        return URL(string: "https://\(raw)")
    }

    private func refreshBINData() {
        isRefreshingBIN = true
        Task {
            await card.loadBINData(forceRefresh: true)
            vm.persistCards()
            isRefreshingBIN = false
        }
    }

    // MARK: - Import notes

    /// Anything the importer had to fix or flag on this card.
    @ViewBuilder
    private var importNotesSection: some View {
        if let info = card.importInfo, info.hasAnything {
            Section("How It Arrived") {
                if info.repairedCheckDigit, !info.originalNumber.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Last digit rebuilt", systemImage: "wrench.adjustable.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.blue)
                        HStack(spacing: 6) {
                            Text(CardDigits.grouped(info.originalNumber))
                                .strikethrough()
                                .foregroundStyle(.tertiary)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                            Text(card.displayNumber)
                                .foregroundStyle(.blue)
                        }
                        .font(.system(.caption, design: .monospaced))
                        Text("Excel had zeroed the checksum digit. It was recalculated from the other digits, not guessed.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if info.failsChecksum {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Fails the card checksum", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                        Text("The number does not satisfy its own check digit, so it is very likely mistyped somewhere. A check on it will probably cost a search and tell you nothing.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(Array(info.warnings.enumerated()), id: \.offset) { entry in
                    Text(entry.element)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !info.sourceName.isEmpty {
                    LabeledContent("Source file", value: info.sourceName)
                        .font(.caption)
                }
            }
        }
    }

    // MARK: - History

    @ViewBuilder
    private var historySection: some View {
        if !card.testResults.isEmpty {
            Section("Every Attempt") {
                ForEach(card.testResults) { result in
                    HStack(spacing: 10) {
                        Image(systemName: historyIcon(result))
                            .foregroundStyle(historyColor(result))
                            .font(.subheadline)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(historyLabel(result))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(historyColor(result))
                                Text(result.formattedDuration)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Text(result.formattedDate)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            if let route = result.route {
                                routeTag(route)
                            }
                            if let summary = result.technicalSummary, !summary.isEmpty {
                                Text(summary)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            if let err = result.errorMessage {
                                Text(err)
                                    .font(.caption2)
                                    .foregroundStyle(historyColor(result))
                                    .lineLimit(2)
                            }
                        }

                        Spacer()
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    /// The route this attempt actually went out on.
    ///
    /// Amber and spelled out when it took a fallback, quiet when it did not:
    /// allowing a fallback is only honest if the results that took one are
    /// obvious at a glance, without having to read anything.
    private func routeTag(_ route: RouteStamp) -> some View {
        HStack(spacing: 4) {
            Image(systemName: route.isPreferred ? "lock.shield.fill" : "arrow.triangle.branch")
                .font(.system(size: 9, weight: .bold))
            Text(route.isPreferred ? route.label : "\(route.mode.shortName) unavailable — sent \(route.label)")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(route.isPreferred ? Color(red: 0.16, green: 0.30, blue: 0.29) : Color(red: 0.78, green: 0.55, blue: 0.16))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            (route.isPreferred ? Color(red: 0.16, green: 0.30, blue: 0.29) : Color(red: 0.78, green: 0.55, blue: 0.16))
                .opacity(0.12),
            in: Capsule()
        )
        .accessibilityLabel(route.isPreferred
            ? "Sent over \(route.label)"
            : "\(route.mode.displayName) was unavailable, so this went over \(route.label)")
    }

    private func historyIcon(_ result: CardTestResult) -> String {
        if result.requeued { return "arrow.uturn.backward.circle.fill" }
        return result.success ? "checkmark.circle.fill" : "xmark.circle.fill"
    }

    private func historyColor(_ result: CardTestResult) -> Color {
        if result.requeued { return .orange }
        return result.success ? .green : .red
    }

    private func historyLabel(_ result: CardTestResult) -> String {
        if result.requeued { return "No verdict — requeued" }
        return result.success ? "Passed" : "Failed"
    }

    // MARK: - Provenance

    private var provenanceSection: some View {
        Section("Record") {
            LabeledContent("Added") {
                Text(card.addedAt, style: .date)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let lastTest = card.lastTestedAt {
                LabeledContent("Last checked") {
                    Text(CardAge.text(since: lastTest))
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent("Status") {
                HStack(spacing: 5) {
                    Circle()
                        .fill(card.status.color)
                        .frame(width: 7, height: 7)
                    Text(card.status.rawValue)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if card.isExpired {
                Label("This card's expiry date has passed", systemImage: "calendar.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}


}
