import SwiftUI
import Combine

/// The screen the app opens on until device-owner authentication succeeds.
///
/// Presents itself as an ordinary vehicle register lookup. The VIN validation is
/// real — a wrong length or a forbidden letter is rejected the way the genuine
/// article would reject it — because a cover that failed to behave like the thing
/// it imitates would invite exactly the curiosity it exists to avoid.
///
/// Real unlock is LocalAuthentication (biometrics / device passcode), prompted on
/// appear and again from the primary Search control. The VIN field stays as the
/// cover deception; a DEBUG phrase fallback exists only in DEBUG builds.
///
/// Everything here is built around one hard requirement: this field must always be
/// fillable. It focuses itself on appear, scrolls rather than hiding behind the
/// keyboard, and if no system keyboard turns up it draws its own.
struct PPSRGatekeeperView: View {
    @State private var vinInput: String = ""
    @State private var response: SearchResponse = .idle
    @State private var successTick: Int = 0
    @State private var errorTick: Int = 0
    @State private var keyTick: Int = 0
    @State private var showsPad: Bool = false
    @State private var sawSystemKeyboard: Bool = false
    @State private var isAuthenticating: Bool = false
    @FocusState private var isFieldFocused: Bool

    /// Bound to the shared flag rather than a local copy, so writing it here is
    /// what swaps the root view over. The bool is UX only — biometric success
    /// is what sets it.
    @AppStorage(AppLockState.storageKey, store: AppLockState.store)
    private var isUnlocked: Bool = false

    private static let unlockReason = "Authenticate to open register access."

    /// Darker and richer than the system navy; reads as institutional rather than
    /// as an app trying to be friendly.
    private static let navy = Color(red: 24 / 255, green: 38 / 255, blue: 61 / 255)

    /// Long enough for the scene to finish handing over before asking for the
    /// keyboard, short enough that it is up before a thumb arrives.
    private static let focusDelay: Duration = .milliseconds(400)

    /// How long to wait for a keyboard before concluding there is not going to be
    /// one. Comfortably longer than the animation, comfortably shorter than the
    /// point at which a user decides the screen is broken.
    private static let keyboardGrace: Duration = .milliseconds(900)

    private var isInvalid: Bool { response == .invalid }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 28) {
                        header
                        searchCard
                        footer
                    }
                    .padding(.top, 36)
                    .padding(.bottom, 28)
                    // A register lookup stretched across a 13-inch iPad reads as a
                    // web page someone forgot to style, which is the one impression
                    // this screen cannot afford to give. Centred and capped, it
                    // looks like the real article at any width.
                    .readableColumn(560)
                }
                // The field owns the keyboard here. A drag that dismissed it would
                // strand anyone who then could not get it back.
                .scrollDismissesKeyboard(.never)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: showsPad) { _, shown in
                    guard shown else { return }
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(Self.padAnchor, anchor: .bottom)
                    }
                }
            }
        }
        .toolbar {
            // A hardware keyboard has a return key, but a software one that has
            // been scrolled past does not always show its own. This is the
            // guaranteed way to submit.
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Search", action: processInput)
                    .fontWeight(.semibold)
            }
        }
        .task {
            await attemptBiometricUnlock()
            guard !isUnlocked else { return }
            await raiseKeyboardOrPad()
        }
        // The only reliable signal that a software keyboard exists on this device
        // in its current state. iOS suppresses it entirely whenever a hardware
        // keyboard is attached, and says nothing about having done so.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            sawSystemKeyboard = true
            if showsPad {
                withAnimation(.easeInOut(duration: 0.2)) { showsPad = false }
            }
        }
        .sensoryFeedback(.success, trigger: successTick)
        .sensoryFeedback(.error, trigger: errorTick)
        .sensoryFeedback(.impact(weight: .light), trigger: keyTick)
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass.circle.fill")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(Self.navy)

            Text("PPSR Register")
                .font(.title)
                .fontWeight(.bold)
                .tracking(0.5)
                .foregroundStyle(.primary)

            Text("Enter a Vehicle Identification Number (VIN)\nto check registration and encumbrance status.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
        }
        .padding(.horizontal, 24)
    }

    // MARK: - Search card

    private static let padAnchor = "vin-pad"

    private var searchCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("VEHICLE IDENTIFICATION NUMBER")
                    .font(.caption)
                    .fontWeight(.bold)
                    .foregroundStyle(isInvalid ? Color.red : Color.gray)
                    .tracking(1.0)

                Spacer(minLength: 8)

                padToggle
            }
            .padding(.leading, 4)

            vinField

            if let message = response.message {
                Text(message)
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(response.tint)
                    .padding(.leading, 4)
                    .transition(.opacity)
            }

            if showsPad {
                VINCharacterPad(
                    onKey: append,
                    onDelete: deleteLast,
                    onClear: clearAll
                )
                .padding(.top, 6)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            searchButton
                .id(Self.padAnchor)
        }
        .padding(24)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.05), radius: 20, x: 0, y: 8)
        .padding(.horizontal, 20)
    }

    /// Switches between the system keyboard and the register's own pad.
    ///
    /// Present at all times rather than only when something has gone wrong: a
    /// control that appears only in the failure case is a control nobody finds
    /// while the failure is happening.
    private var padToggle: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.25)) { showsPad.toggle() }
            // Asked for by hand, so there may well be a system keyboard in the
            // way — take it down. The automatic path leaves focus alone, because
            // there was nothing up there to begin with.
            isFieldFocused = !showsPad
        } label: {
            Label(
                showsPad ? "Keyboard" : "Keypad",
                systemImage: showsPad ? "keyboard" : "square.grid.3x3"
            )
            .font(.caption2)
            .fontWeight(.semibold)
            .labelStyle(.titleAndIcon)
            .foregroundStyle(Self.navy)
        }
        .buttonStyle(.plain)
    }

    private var vinField: some View {
        TextField("Enter 17-character VIN", text: $vinInput)
            // Fixed-width on purpose: on a plate or a logbook, 0 and O, 1 and I are
            // the mistakes people actually make, and a proportional face hides them.
            .font(.system(size: 18, weight: .medium, design: .monospaced))
            .padding()
            .background(Color(.tertiarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(
                        isInvalid ? Color.red : Color.gray.opacity(0.2),
                        lineWidth: isInvalid ? 1.5 : 1
                    )
            }
            // A bare text field only answers to taps on the text itself, which on an
            // empty field is a sliver next to the placeholder. The whole box should
            // work.
            .contentShape(.rect(cornerRadius: 10))
            .onTapGesture { isFieldFocused = true }
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            // Plain ASCII: a VIN has no use for emoji or a dictation button, and the
            // narrower keyboard leaves more of the screen showing.
            .keyboardType(.asciiCapable)
            .focused($isFieldFocused)
            .submitLabel(.search)
            .accessibilityLabel("Vehicle Identification Number")
            .accessibilityHint("Enter a 17-character VIN to search the register")
            .accessibilityIdentifier("gatekeeper.vin.field")
            .onSubmit(processInput)
            .onChange(of: vinInput) { _, newValue in
                let cleaned = normalized(newValue)
                if cleaned != newValue {
                    vinInput = cleaned
                }
                // Clearing the moment they start correcting is the difference
                // between a form that scolds and one that helps.
                if response != .idle {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        response = .idle
                    }
                }
            }
    }

    private var searchButton: some View {
        Button(action: processInput) {
            Text("Search Register")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Self.navy)
                .clipShape(.rect(cornerRadius: 10))
                .shadow(color: Self.navy.opacity(0.2), radius: 8, x: 0, y: 4)
        }
        // The project's own press style, shared with the real app's primary
        // buttons: a cover screen that responded to touch differently from
        // everything else would be the one detail that felt wrong.
        .buttonStyle(PressableButtonStyle())
        .disabled(isAuthenticating)
        .padding(.top, 16)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill")
            Text("National Register Access")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    // MARK: - Getting something to type with

    /// Focuses the field, then makes sure there is actually a way to fill it.
    ///
    /// Focus is requested a beat after appearing because a first responder claimed
    /// while the scene is still being handed over is quietly dropped, leaving a
    /// field that looks ready with nothing behind it.
    private func raiseKeyboardOrPad() async {
        try? await Task.sleep(for: Self.focusDelay)
        isFieldFocused = true

        try? await Task.sleep(for: Self.keyboardGrace)
        guard !sawSystemKeyboard, !showsPad else { return }
        // Nothing came up, and nothing is going to: there is a hardware keyboard
        // attached and iOS has suppressed the software one. Draw our own instead of
        // leaving the only door into the app impossible to open by touch.
        withAnimation(.easeInOut(duration: 0.25)) { showsPad = true }
    }

    private func append(_ character: Character) {
        guard vinInput.count < 17 else { return }
        vinInput.append(character)
        keyTick += 1
    }

    private func deleteLast() {
        guard !vinInput.isEmpty else { return }
        vinInput.removeLast()
        keyTick += 1
    }

    private func clearAll() {
        guard !vinInput.isEmpty else { return }
        vinInput = ""
        keyTick += 1
    }

    // MARK: - Behaviour

    /// Strips anything a VIN cannot contain and caps the length as they type.
    ///
    /// Done on every keystroke rather than on submit so a pasted registration
    /// document string tidies itself instead of being rejected.
    private func normalized(_ raw: String) -> String {
        let filtered = raw.filter { $0.isLetter || $0.isNumber }.uppercased()
        return String(filtered.prefix(17))
    }

    private func processInput() {
        #if DEBUG
        if AppLockState.matches(vinInput) {
            isFieldFocused = false
            showsPad = false
            withAnimation { isUnlocked = true }
            return
        }
        #endif

        // Primary control also re-prompts device auth — cover VIN flow runs
        // only when authentication does not open the app.
        Task { @MainActor in
            let unlocked = await attemptBiometricUnlock()
            guard !unlocked else { return }
            finishCoverSearch()
        }
    }

    private func finishCoverSearch() {
        if isValidVIN(vinInput) {
            isFieldFocused = false
            withAnimation(.easeInOut) { response = .valid }
            successTick += 1
        } else {
            withAnimation(.easeInOut) { response = .invalid }
            errorTick += 1
        }
    }

    /// Prompts LocalAuthentication; on success flips the App Group UX flag.
    @discardableResult
    private func attemptBiometricUnlock() async -> Bool {
        guard !isUnlocked, !isAuthenticating else { return isUnlocked }
        isAuthenticating = true
        defer { isAuthenticating = false }

        let ok = await BiometricUnlock.authenticate(reason: Self.unlockReason)
        guard ok else { return false }
        isFieldFocused = false
        showsPad = false
        withAnimation { isUnlocked = true }
        return true
    }

    /// Seventeen characters, and never I, O or Q — those three are excluded from
    /// the real standard precisely because they are mistaken for 1, 0 and 0.
    private func isValidVIN(_ vin: String) -> Bool {
        guard vin.count == 17 else { return false }
        let forbidden: Set<Character> = ["I", "O", "Q"]
        return !vin.contains(where: forbidden.contains)
    }
}

// MARK: - Response state

/// What the field is currently saying back.
///
/// One value rather than a separate string, colour and flag: those could disagree
/// with each other, and a form showing a green tick above red text is worse than
/// showing nothing.
private enum SearchResponse: Equatable {
    /// Named `idle` rather than `none` so it can never be mistaken — by a reader or
    /// by the compiler — for an optional's `none`.
    case idle
    case valid
    case invalid

    var message: String? {
        switch self {
        case .idle: nil
        case .valid: "✓ Valid VIN"
        case .invalid: "Invalid VIN Format. Must be 17 characters (excluding I, O, Q)."
        }
    }

    var tint: Color {
        switch self {
        case .idle: .clear
        case .valid: .green
        case .invalid: .red
        }
    }
}
