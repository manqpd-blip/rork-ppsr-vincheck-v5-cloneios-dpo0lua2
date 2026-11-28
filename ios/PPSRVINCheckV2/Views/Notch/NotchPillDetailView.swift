import SwiftUI

/// What each pill shows, and how long a finished one stays up.
///
/// Every switch on this screen was already stored in `NotchPreferences`, already
/// read on every draw of every pill, and already obeyed — and none of them could
/// be changed from anywhere in the app. They were settings in the sense that the
/// code consulted them, not in the sense that anybody owned them.
///
/// Kept off the main Settings list because these are decisions about *content*
/// rather than about whether a feature exists, and a Settings section with four
/// switches for a feature you may not use is a Settings section nobody reads.
struct NotchPillDetailView: View {
    @Binding var preferences: NotchPreferences

    var body: some View {
        List {
            lingerSection
            contentSection
            explainerSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("What The Pills Show")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - How long it stays

    private var lingerSection: some View {
        Section {
            ForEach(NotchLinger.allCases) { option in
                Button {
                    preferences.linger = option
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: icon(for: option))
                            .foregroundStyle(preferences.linger == option ? Color.teal : Color.secondary)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.label)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Text(option.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 0)

                        if preferences.linger == option {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.teal)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("How long a finished pill stays up")
        } footer: {
            Text("A finished run and a finished check get different times from the same choice, on purpose: a run ends while you are in the app watching it, and a check lands while you are on somebody else's page and may not look at the phone for a minute. On \(preferences.linger.label.lowercased()) a verdict holds for \(verdictDescription).")
        }
        .sensoryFeedback(.selection, trigger: preferences.linger)
    }

    private func icon(for option: NotchLinger) -> String {
        switch option {
        case .brief: "bolt"
        case .standard: "clock"
        case .long: "clock.badge.checkmark"
        case .untilDismissed: "hand.draw"
        }
    }

    /// The chosen linger said in words rather than in seconds.
    private var verdictDescription: String {
        guard let seconds = preferences.linger.verdictSeconds else {
            return "as long as iOS will keep it"
        }
        if seconds < 60 { return "\(Int(seconds)) seconds" }
        let minutes = Int(seconds / 60)
        return minutes == 1 ? "a minute" : "\(minutes) minutes"
    }

    // MARK: - What is on them

    private var contentSection: some View {
        Section {
            contentToggle(
                title: "Running Clock",
                detail: "The self-driving timer on the run and check pills",
                icon: "stopwatch",
                isOn: $preferences.showsElapsed
            )

            contentToggle(
                title: "Tallies",
                detail: "Passed, dead and requeued counts on the run pill",
                icon: "list.number",
                isOn: $preferences.showsTallies
            )

            contentToggle(
                title: "Newest Card Line",
                detail: "The most recent working card on the standby pill",
                icon: "creditcard",
                isOn: $preferences.showsNewestLine
            )
        } header: {
            Text("What goes on them")
        } footer: {
            Text(preferences.showsNewestLine
                 ? "The newest card line puts a full card number on your Lock Screen whenever the standby pill is up. Switch it off and the pill shows the count alone."
                 : "The standby pill shows the count alone. Nothing this app draws on your Lock Screen carries a card number while this is off, apart from the copied card, which has its own switch.")
        }
    }

    private func contentToggle(
        title: String,
        detail: String,
        icon: String,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(.teal)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .tint(.teal)
        .sensoryFeedback(.selection, trigger: isOn.wrappedValue)
    }

    // MARK: - The honest note

    private var explainerSection: some View {
        Section {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.indigo)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 4) {
                    Text("These take effect on the next pill")
                        .font(.subheadline.weight(.medium))
                    Text("A pill already on your Lock Screen is drawn once by a separate process and never asked again, so the app hands it something new to make it look. A pill that has already settled on its final result keeps whatever it settled with.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
