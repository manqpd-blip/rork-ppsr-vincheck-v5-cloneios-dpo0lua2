import PhotosUI
import SwiftUI

/// What the free reader test is currently showing.
private enum ReaderTestState: Equatable {
    case idle
    case reading
    case found(label: String, tier: String, note: String?)
    /// A card was read, but only by correcting a digit nothing could confirm.
    case doubtful(label: String)
    case noCard
    case unreadable
}

/// The one-time walkthrough for wiring the Action Button to the screen check.
///
/// Apple does not let an app claim the Action Button for itself — it can only be
/// pointed at a shortcut the user assembles. That is unavoidable for every app on
/// the App Store, so rather than pretend otherwise this screen makes the thirty
/// seconds it takes as close to tapping through as possible, and explains why each
/// step exists instead of just barking instructions.
struct ActionButtonSetupView: View {
    @Environment(\.openURL) private var openURL

    /// Read once on appear rather than watched: the record only ever changes while
    /// this app is in the background, so re-reading on return is enough.
    @State private var lastRun: ScreenCheckLastRun?
    @State private var testItem: PhotosPickerItem?
    @State private var testState: ReaderTestState = .idle

    private static let shortcutsURL = URL(string: "shortcuts://create-shortcut")

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header

                if let lastRun {
                    LastRunPanel(run: lastRun)
                }

                readerTest

                SetupSection(
                    title: "Build the shortcut",
                    caption: "Two actions, in this order. The screenshot is handed straight to the app and never touches your camera roll."
                ) {
                    SetupStep(number: 1, icon: "plus.app.fill", tint: .indigo, title: "Open Shortcuts and make a new shortcut") {
                        Text("Tap the button below, or open the Shortcuts app and press ")
                        + Text("+").bold()
                        + Text(" in the corner.")
                    }

                    SetupStep(number: 2, icon: "camera.viewfinder", tint: .indigo, title: "Add \u{201C}Take Screenshot\u{201D}") {
                        Text("Search for ")
                        + Text("Take Screenshot").bold()
                        + Text(" and add it. This captures whatever is on screen without saving it to Photos.")
                    }

                    SetupStep(number: 3, icon: "creditcard.viewfinder", tint: .teal, title: "Add \u{201C}Check Card On Screen\u{201D}") {
                        Text("Search for ")
                        + Text("Check Card On Screen").bold()
                        + Text(" — it appears under this app. It should sit directly below the screenshot action and pick it up automatically.")
                    }

                    SetupStep(number: 4, icon: "textformat", tint: .teal, title: "Name it and save") {
                        Text("Call it something short, like ")
                        + Text("Check Screen").bold()
                        + Text(". The name is what you will pick in the next step.")
                    }
                }

                if let url = Self.shortcutsURL {
                    Button {
                        openURL(url)
                    } label: {
                        Label("Open Shortcuts", systemImage: "arrow.up.forward.app.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(
                                LinearGradient(
                                    colors: [.indigo, .purple],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ),
                                in: RoundedRectangle(cornerRadius: 13)
                            )
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }

                SetupSection(
                    title: "Point a trigger at it",
                    caption: "Any of these run the same shortcut. Set up as many as you like."
                ) {
                    SetupStep(number: 5, icon: "button.horizontal.top.press", tint: .orange, title: "Action Button") {
                        Text("Settings \u{203A} Action Button, swipe to ")
                        + Text("Shortcut").bold()
                        + Text(", then choose your shortcut. iPhone 15 Pro and later only.")
                    }

                    SetupStep(number: 6, icon: "hand.tap.fill", tint: .orange, title: "Back tap \u{2014} works on every iPhone") {
                        Text("Settings \u{203A} Accessibility \u{203A} Touch \u{203A} Back Tap \u{203A} ")
                        + Text("Double Tap").bold()
                        + Text(", then pick your shortcut from the bottom of the list.")
                    }

                    SetupStep(number: 7, icon: "square.and.arrow.up.fill", tint: .orange, title: "Share sheet \u{2014} for screenshots you already have") {
                        Text("In the shortcut's settings, turn on ")
                        + Text("Show in Share Sheet").bold()
                        + Text(" and set it to accept Images. Then share any screenshot straight into it.")
                    }
                }

                nextCardSection
                silenceNote
                privacyNote
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("One-press setup")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            lastRun = ScreenCheckLastRunStore.current
        }
        .onChange(of: testItem) { _, item in
            guard let item else { return }
            runReaderTest(on: item)
        }
    }

    // MARK: - Carrying on through the queue

    /// The two ways to run the *next* card, and the honest limit on one of them.
    ///
    /// Kept apart from the shortcut steps above because neither of these needs the
    /// shortcut at all — they skip the screenshot entirely. Said plainly rather than
    /// listed alongside the Action Button as though it were the same thing, because
    /// one of them genuinely cannot do what the Action Button does.
    private var nextCardSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Carrying on without a screenshot")
                    .font(.headline)
                Text("Both of these run the next untested card in your queue and report it on the island the same way a screen check does. Neither needs the shortcut.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SetupStep(
                number: 8,
                icon: "arrow.forward.circle.fill",
                tint: .teal,
                title: "Next card \u{2014} on the result pill"
            ) {
                Text("When a verdict lands, the pill offers ")
                + Text("Next card").bold()
                + Text(". Press it and the next untested card runs straight away, reported exactly the same way. Press it again to keep going \u{2014} one card at a time, always your decision. It only appears when there is something left in the queue.")
            }

            SetupStep(
                number: 9,
                icon: "lock.iphone",
                tint: .teal,
                title: "Lock Screen button \u{2014} and what it cannot do"
            ) {
                Text("Add ")
                + Text("Check Next Card").bold()
                + Text(" from Control Centre's control gallery, or to the two Lock Screen slots. It ")
                + Text("cannot").bold()
                + Text(" photograph the page you were looking at \u{2014} pressing it means you are looking at your own Lock Screen, so there is nothing on screen to read. It does the other half instead: takes the next untested card out of the queue and runs it. The button says how many are left.")
            }
        }
    }

    // MARK: - Free reader test

    /// Runs the reader on a photo and stops there, without spending a search.
    ///
    /// The reader and the PPSR check are separate steps, which is what makes this
    /// possible: everything up to "here is the card" costs nothing, and only the
    /// step after it is chargeable. So the part people actually want to test — can
    /// it read my screenshots — is exactly the free part.
    ///
    /// Worth having because the alternative way to find out is to press the Action
    /// Button on a real page and spend a real search discovering the answer.
    private var readerTest: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Test the reader")
                    .font(.headline)
                Text("Pick a screenshot and see whether the card comes off it. This only runs the reader — no check is submitted and nothing is charged.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Deliberately not `photoLibrary: .shared()`. That variant runs the
            // picker inside this process and needs full library authorisation; the
            // default one runs out of process, hands back only the picture chosen,
            // and asks for no permission at all. Nothing here needs more than the
            // one image.
            PhotosPicker(selection: $testItem, matching: .images) {
                Label(
                    testState == .reading ? "Reading…" : "Choose a screenshot",
                    systemImage: "photo.on.rectangle.angled"
                )
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13))
            }
            .buttonStyle(.plain)
            .disabled(testState == .reading)

            readerTestResult
        }
    }

    @ViewBuilder
    private var readerTestResult: some View {
        switch testState {
        case .idle:
            EmptyView()

        case .reading:
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                Text("Working through the readers…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

        case let .found(label, tier, note):
            SetupNote(
                icon: "checkmark.seal.fill",
                tint: .green,
                title: "Read \(label)",
                // Naming the tier is the useful part: "it worked" and "it worked, but
                // only after going to the cloud" mean different things for how the
                // real thing will feel.
                message: note.map { "Found by \(tier). \($0)" } ?? "Found by \(tier)."
            )

        case let .doubtful(label):
            SetupNote(
                icon: "exclamationmark.questionmark",
                tint: .orange,
                title: "Read \(label), but could not confirm it",
                message: "A digit did not check out and was corrected, and nothing else on the image agreed with the correction. A real press would stop here rather than spend a search on it. Turn off Check A Corrected Number in Settings to spend it anyway."
            )

        case .noCard:
            SetupNote(
                icon: "questionmark.circle.fill",
                tint: .orange,
                title: "No card found on that image",
                message: "Every reader ran and none of them found a valid card number. If the card is clearly visible, the number may be failing its checksum."
            )

        case .unreadable:
            SetupNote(
                icon: "exclamationmark.triangle.fill",
                tint: .orange,
                title: "Could not open that image",
                message: "The photo could not be loaded. Try a different one."
            )
        }
    }

    private func runReaderTest(on item: PhotosPickerItem) {
        testState = .reading
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                testState = .unreadable
                return
            }

            // The user's own switches, so the test answers the question actually
            // being asked — will this work for me — rather than the question of what
            // the reader could do under settings this phone is not using.
            let policy = PersistenceService.shared.loadSettings()?.screenReaderPolicy ?? .default

            // The escalation handler does nothing on purpose: a test must not raise
            // a pill on the Lock Screen reporting a check that is not really
            // happening. The tier still comes back on the result, which is the part
            // worth showing here.
            guard let read = await CardScreenReader.read(
                imageData: data,
                policy: policy,
                onEscalate: { _ in }
            ) else {
                testState = .noCard
                return
            }

            guard !read.confirmation.blocksSpending else {
                testState = .doubtful(label: read.cardLabel)
                return
            }

            testState = .found(
                label: read.cardLabel,
                tier: read.tier.label,
                note: read.confirmation.note
            )
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "bolt.badge.clock.fill")
                    .font(.title2)
                    .foregroundStyle(
                        LinearGradient(colors: [.indigo, .cyan], startPoint: .top, endPoint: .bottom)
                    )
                Text("Press once, stay where you are")
                    .font(.title3.weight(.bold))
            }

            Text("The screen is read, the card is pulled off it, and a report runs — all without opening this app or leaving the page you are on. Progress appears in the Dynamic Island.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var silenceNote: some View {
        SetupNote(
            icon: "speaker.slash.fill",
            tint: .secondary,
            title: "Keep it silent",
            message: "If the shortcut shows a banner each time, open its settings and turn off Show When Run. Nothing should interrupt the page you are on."
        )
    }

    private var privacyNote: some View {
        SetupNote(
            icon: "lock.shield.fill",
            tint: .green,
            title: "What happens to the screenshot",
            message: "It is read and then discarded. It is never saved to Photos. Reading happens on your phone; only a screen the on-device readers cannot handle is sent out for a closer look, and the pill says so when that happens."
        )
    }
}

// MARK: - Pieces

private struct SetupSection<Content: View>: View {
    let title: String
    let caption: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 0) {
                content
            }
        }
    }
}

private struct SetupStep<Content: View>: View {
    let number: Int
    let icon: String
    let tint: Color
    let title: String
    @ViewBuilder let detail: Content

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.16))
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 32, height: 32)

                // The connecting rail makes the list read as a sequence rather
                // than a pile of unrelated instructions.
                Rectangle()
                    .fill(tint.opacity(0.16))
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }
            .frame(minHeight: 56)

            VStack(alignment: .leading, spacing: 3) {
                Text("\(number). \(title)")
                    .font(.subheadline.weight(.semibold))
                detail
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 18)

            Spacer(minLength: 0)
        }
    }
}

/// What the last one-press check actually did, and when.
///
/// The whole point of this feature is that it runs with the app closed, which also
/// means the user never sees a receipt for it. If the shortcut is assembled wrong
/// — the screenshot action placed after the check instead of before it is the
/// common one — the press still appears to do something and nothing anywhere says
/// what went wrong. This is that receipt.
private struct LastRunPanel: View {
    let run: ScreenCheckLastRun

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(tint)
                Text("Last press — \(run.outcome.lowercased())")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Text(run.agoDescription())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(run.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !run.cardLabel.isEmpty || !run.tierLabel.isEmpty {
                HStack(spacing: 6) {
                    if !run.cardLabel.isEmpty {
                        chip(run.cardLabel, tint: tint)
                    }
                    if !run.tierLabel.isEmpty {
                        chip(run.tierLabel, tint: .secondary)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13))
        .overlay(alignment: .leading) {
            // A colour rail rather than a tinted card: the outcome is worth seeing
            // at a glance, but this panel sits above the instructions and should not
            // shout over them.
            RoundedRectangle(cornerRadius: 13)
                .fill(tint)
                .frame(width: 3)
                .padding(.vertical, 10)
        }
    }

    private func chip(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.12), in: Capsule())
    }

    /// Green only for a real verdict. "No card" and "stopped" are not failures, so
    /// they are neutral rather than red — nothing went wrong, nothing happened.
    private var tint: Color {
        switch run.outcome {
        case "Passed": .green
        case "Failed": .red
        case "Parked": .orange
        default: .secondary
        }
    }

    private var icon: String {
        switch run.outcome {
        case "Passed": "checkmark.circle.fill"
        case "Failed": "xmark.circle.fill"
        case "Parked": "clock.badge.exclamationmark.fill"
        case "No card": "questionmark.circle.fill"
        default: "minus.circle.fill"
        }
    }
}

private struct SetupNote: View {
    let icon: String
    let tint: Color
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon)
                .font(.footnote)
                .foregroundStyle(tint)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13))
    }
}
