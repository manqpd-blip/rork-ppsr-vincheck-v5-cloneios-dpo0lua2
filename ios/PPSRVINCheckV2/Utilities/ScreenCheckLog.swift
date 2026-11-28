import Foundation
import os

/// Diagnostics for the one-press screen check.
///
/// This chain runs while the app is invisible, so when something goes wrong there
/// is no console on screen to look at — the log is the only account of what
/// happened. It is deliberately sparse: one line per decision that could not be
/// inferred from the pill.
///
/// Nothing that identifies a card is ever written here. A card number, security
/// code or expiry must not reach the system log, and neither must any text
/// recognised off the user's screen, because the whole point of this feature is
/// that it reads screens the app knows nothing about.
nonisolated enum ScreenCheckLog {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PPSRVINCheckV2",
        category: "screen-check"
    )

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
    }

    static func warning(_ message: String) {
        logger.warning("\(message, privacy: .public)")
    }

    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
    }
}
