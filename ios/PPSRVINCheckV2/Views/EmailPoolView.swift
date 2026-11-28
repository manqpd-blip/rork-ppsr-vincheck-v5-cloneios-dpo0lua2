import SwiftUI

/// The loaded rotation pool.
///
/// A pasted list is only trustworthy once the addresses it produced can be read
/// back, which matters most for a list written with no separators: the count in
/// Settings says how many were found, this says which ones.
///
/// The list is shown in the order it was loaded, not the order it will be used —
/// that order is shuffled fresh for every pass and would be meaningless to print.
/// The NEXT mark is what says which address is actually coming up.
struct EmailPoolView: View {
    let addresses: [String]
    let nextIndex: Int
    let environmentCount: Int
    let matchesEnvironment: Bool

    @State private var query: String = ""

    private var matches: [(position: Int, address: String)] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = addresses.enumerated().map { (position: $0.offset, address: $0.element) }
        guard !trimmed.isEmpty else { return all }
        return all.filter { $0.address.localizedStandardContains(trimmed) }
    }

    var body: some View {
        List {
            Section {
                if matches.isEmpty {
                    Text("No address contains \u{201C}\(query.trimmingCharacters(in: .whitespacesAndNewlines))\u{201D}.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(matches, id: \.address) { entry in
                        row(position: entry.position, address: entry.address)
                    }
                }
            } header: {
                Text(header)
            } footer: {
                Text(footer)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Email Pool")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Find an address")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
    }

    private func row(position: Int, address: String) -> some View {
        HStack(spacing: 10) {
            Text("\(position + 1)")
                .font(.system(.caption2, design: .monospaced, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(minWidth: 30, alignment: .trailing)
                .monospacedDigit()
            Text(address)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            if position == nextIndex {
                Text("NEXT")
                    .font(.system(.caption2, design: .rounded, weight: .heavy))
                    .foregroundStyle(.teal)
                    .accessibilityLabel("Next address to be used")
            }
        }
    }

    private var header: String {
        let total = addresses.count
        let shown = matches.count
        let counted = "\(total) address\(total == 1 ? "" : "es")"
        return shown == total ? counted : "\(shown) of \(counted)"
    }

    private var footer: String {
        let order = "Drawn in a shuffled order, one per check. Every address is used once before any is used again, then the order is shuffled afresh — so no two runs go out in the same sequence. NEXT marks the one coming up."
        guard environmentCount > 0 else { return order }
        return matchesEnvironment
            ? order + " Loaded from \(EmailRotationService.environmentKey)."
            : order + " This list has been changed since it was loaded from \(EmailRotationService.environmentKey)."
    }
}
