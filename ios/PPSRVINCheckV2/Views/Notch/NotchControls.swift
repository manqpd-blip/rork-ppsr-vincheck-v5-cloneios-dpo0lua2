import AppIntents
import SwiftUI

/// The stop control. Ends the check without leaving whatever page you are on.
///
/// A `LiveActivityIntent` button rather than a deep link: it runs in the app's
/// process without bringing the app forward, which is the whole point of a control
/// on the Lock Screen.
struct StopButton: View {
    var body: some View {
        Button(intent: StopScreenCheckIntent()) {
            HStack(spacing: 4) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 9, weight: .bold))
                Text("Stop")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(0.16)))
        }
        .buttonStyle(.plain)
    }
}

/// Carry on to the next untested card, straight from the result pill.
///
/// A `LiveActivityIntent` like the stop button, and for the same reason: it runs in
/// the app's process — waking it in the background if need be — so a press on the
/// Lock Screen starts a real check without the app ever coming forward. Only ever
/// drawn when the state says there is a next card, so it cannot offer nothing.
struct ContinueButton: View {
    var body: some View {
        Button(intent: CheckNextCardIntent()) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.forward.circle.fill")
                    .font(.system(size: 9, weight: .bold))
                Text("Next card")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(0.18)))
        }
        .buttonStyle(.plain)
    }
}

/// The Continue action as a bracketed console command.
struct TerminalContinueButton: View {
    let ink: Color
    let paper: Color

    var body: some View {
        Button(intent: CheckNextCardIntent()) {
            TerminalText(value: "[ NEXT ]", size: 14, tint: paper, tracking: 1.2)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Rectangle().fill(ink))
        }
        .buttonStyle(.plain)
    }
}

/// The Continue action as a monitor bezel button.
struct VitalsContinueButton: View {
    let palette: NotchPalette

    var body: some View {
        Button(intent: CheckNextCardIntent()) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.forward")
                    .font(.system(size: 8, weight: .black))
                Text("NEXT")
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(0.8)
            }
            .foregroundStyle(palette.canvas)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(palette.accent, in: .rect(cornerRadius: 4))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - The copied card's own two buttons

/// Where you are in the book, for the row of buttons to sit beside.
///
/// Drawn only when the book has heard of the card. A pasted card, or one deleted
/// since the pill went up, gets no position rather than a made-up one.
struct CopiedCardPosition: View {
    let number: String
    let tint: Color

    var body: some View {
        if let place = CopiedCardRing.position(of: number) {
            Text("\(place.index) of \(place.total)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
    }
}

/// Next card and Retest, side by side under the copied card.
///
/// Two buttons and no more. The pill is read at arm's length with a thumb already
/// moving, and a row of small targets is a row nobody hits; these are sized to be
/// pressed without looking. Both are `LiveActivityIntent`s, so they run in the
/// app's process without bringing it forward — the user is on somebody else's
/// checkout and leaving it is the one thing that must not happen.
struct CopiedCardActions: View {
    let number: String

    var body: some View {
        HStack(spacing: 8) {
            Button(intent: NextCopiedCardIntent()) {
                actionLabel("Next card", icon: "arrow.forward.circle.fill")
            }
            .buttonStyle(.plain)

            // Widget extension cannot run ScreenCheckCoordinator — hide the
            // affordance rather than showing a no-op Retest button (ID-045).
            #if !WIDGET_EXTENSION
            Button(intent: RetestCopiedCardIntent()) {
                actionLabel("Retest", icon: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            #endif

            Spacer(minLength: 0)

            CopiedCardPosition(number: number, tint: .white.opacity(0.45))
        }
    }

    private func actionLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
            Text(title)
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(.white.opacity(0.95))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.white.opacity(0.18)))
    }
}

/// The same two actions as bracketed console commands.
struct TerminalCopiedCardActions: View {
    let number: String
    let ink: Color
    let paper: Color

    var body: some View {
        HStack(spacing: 6) {
            Button(intent: NextCopiedCardIntent()) {
                TerminalText(value: "[ NEXT ]", size: 13, tint: paper, tracking: 1.2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Rectangle().fill(ink))
            }
            .buttonStyle(.plain)

            #if !WIDGET_EXTENSION
            Button(intent: RetestCopiedCardIntent()) {
                TerminalText(value: "[ RETEST ]", size: 13, tint: ink, tracking: 1.2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(Rectangle().stroke(ink.opacity(0.55), lineWidth: 1))
            }
            .buttonStyle(.plain)
            #endif

            Spacer(minLength: 0)

            CopiedCardPosition(number: number, tint: ink.opacity(0.55))
        }
    }
}

/// The same two actions as monitor bezel buttons.
struct VitalsCopiedCardActions: View {
    let number: String
    let palette: NotchPalette
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            Button(intent: NextCopiedCardIntent()) {
                bezel("NEXT", icon: "arrow.forward", fill: palette.accent, ink: palette.canvas)
            }
            .buttonStyle(.plain)

            #if !WIDGET_EXTENSION
            Button(intent: RetestCopiedCardIntent()) {
                bezel("RETEST", icon: "arrow.clockwise", fill: tint.opacity(0.22), ink: tint)
            }
            .buttonStyle(.plain)
            #endif

            Spacer(minLength: 0)

            CopiedCardPosition(number: number, tint: palette.inkDim)
        }
    }

    private func bezel(_ title: String, icon: String, fill: Color, ink: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 8, weight: .black))
            Text(title)
                .font(.system(size: 10, weight: .heavy))
                .tracking(0.8)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(fill, in: .rect(cornerRadius: 4))
    }
}

/// Shown only when the read had to leave the device, so it is never silent.
struct PrivacyNotice: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.up.forward.app.fill")
                .font(.system(size: 8, weight: .bold))
            Text("Image sent for a closer look")
                .font(.system(size: 9, weight: .medium))
        }
        .foregroundStyle(.white.opacity(0.45))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The stop control as a bracketed console command.
struct TerminalStopButton: View {
    let ink: Color
    let paper: Color

    var body: some View {
        Button(intent: StopScreenCheckIntent()) {
            TerminalText(value: "[ STOP ]", size: 14, tint: paper, tracking: 1.2)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Rectangle().fill(ink))
        }
        .buttonStyle(.plain)
    }
}

/// The privacy line, set as console output.
struct TerminalPrivacyNotice: View {
    let tint: Color

    var body: some View {
        TerminalText(value: "! image left the device", size: 12, tint: tint)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Departures

/// A board key: a lit bay you can press.
///
/// The four styles each dress their controls differently, but all four keep the
/// same two-button vocabulary and the same 44-point target, so a thumb that has
/// learned one style has learned all of them.
struct DeparturesKey: View {
    let title: String
    let icon: String
    let fill: Color
    let ink: Color
    let palette: NotchPalette

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 8, weight: .black))
            Text(title.uppercased())
                .font(NotchTypeface.board(12))
                .tracking(1)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 3)
                .fill(fill)
                .overlay(DeparturesSeam().fill(palette.canvas.opacity(0.35)))
        )
    }
}

/// The stop control as a board key.
struct DeparturesStopButton: View {
    let palette: NotchPalette

    var body: some View {
        Button(intent: StopScreenCheckIntent()) {
            DeparturesKey(
                title: "stop",
                icon: "stop.fill",
                fill: palette.danger,
                ink: palette.canvas,
                palette: palette
            )
        }
        .buttonStyle(.plain)
    }
}

/// The Continue action as a board key.
struct DeparturesContinueButton: View {
    let palette: NotchPalette

    var body: some View {
        Button(intent: CheckNextCardIntent()) {
            DeparturesKey(
                title: "next",
                icon: "arrow.forward",
                fill: palette.accent,
                ink: palette.canvas,
                palette: palette
            )
        }
        .buttonStyle(.plain)
    }
}

/// The copied card's two actions, as board keys.
struct DeparturesCopiedCardActions: View {
    let number: String
    let palette: NotchPalette

    var body: some View {
        HStack(spacing: 6) {
            Button(intent: NextCopiedCardIntent()) {
                DeparturesKey(
                    title: "next card",
                    icon: "arrow.forward",
                    fill: palette.accent,
                    ink: palette.canvas,
                    palette: palette
                )
            }
            .buttonStyle(.plain)

            #if !WIDGET_EXTENSION
            Button(intent: RetestCopiedCardIntent()) {
                DeparturesKey(
                    title: "retest",
                    icon: "arrow.clockwise",
                    fill: palette.panel,
                    ink: palette.ink,
                    palette: palette
                )
            }
            .buttonStyle(.plain)
            #endif

            Spacer(minLength: 0)

            CopiedCardPosition(number: number, tint: palette.inkDim)
        }
    }
}

/// The privacy line, as a board annotation.
struct DeparturesPrivacyNotice: View {
    let palette: NotchPalette

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.up.forward")
                .font(.system(size: 7, weight: .black))
            Text("IMAGE LEFT THE DEVICE")
                .font(NotchTypeface.board(10))
                .tracking(0.8)
        }
        .foregroundStyle(palette.inkDim)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The stop control as a monitor bezel button.
struct VitalsStopButton: View {
    let palette: NotchPalette

    var body: some View {
        Button(intent: StopScreenCheckIntent()) {
            HStack(spacing: 4) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 8, weight: .black))
                Text("STOP")
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(0.8)
            }
            .foregroundStyle(palette.canvas)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(palette.danger, in: .rect(cornerRadius: 4))
        }
        .buttonStyle(.plain)
    }
}

/// The privacy line, set as a monitor annotation.
struct VitalsPrivacyNotice: View {
    let palette: NotchPalette

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.up.forward")
                .font(.system(size: 7, weight: .black))
            Text("IMAGE LEFT THE DEVICE")
                .font(.system(size: 8, weight: .semibold))
                .tracking(0.7)
        }
        .foregroundStyle(palette.inkDim)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
