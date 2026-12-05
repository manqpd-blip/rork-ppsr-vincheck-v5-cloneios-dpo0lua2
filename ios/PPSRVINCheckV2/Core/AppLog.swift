import Foundation
import OSLog

/// Central OSLog categories. Prefer these over silent `try?` / empty `catch`.
nonisolated enum AppLog {
    static let subsystem = Bundle.main.bundleIdentifier ?? "app.rork.ppsrvincheck"

    static let general = Logger(subsystem: subsystem, category: "general")
    static let network = Logger(subsystem: subsystem, category: "network")
    static let persistence = Logger(subsystem: subsystem, category: "persistence")
    static let auth = Logger(subsystem: subsystem, category: "auth")
    static let security = Logger(subsystem: subsystem, category: "security")
    static let ui = Logger(subsystem: subsystem, category: "ui")
    static let importFlow = Logger(subsystem: subsystem, category: "import")

    static func failure(_ logger: Logger, _ message: String, error: Error? = nil) {
        if let error {
            logger.error("\(message, privacy: .public): \(String(describing: error), privacy: .public)")
        } else {
            logger.error("\(message, privacy: .public)")
        }
    }
}
