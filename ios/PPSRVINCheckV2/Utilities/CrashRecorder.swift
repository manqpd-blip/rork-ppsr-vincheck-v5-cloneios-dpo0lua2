import Foundation
import Darwin

// MARK: - State the dying process can still reach
//
// A signal handler may only call async-signal-safe functions. Touching a Swift
// global that is lazily initialised, reference counted, or bridged from a
// String is none of those things — it can deadlock on the runtime's own locks
// while the process is already on its way out, which produces no report at all.
//
// So everything the handler reads is a plain C buffer allocated up front during
// `install()`, and the handler itself only ever calls `open`, `write`, `close`,
// `strlen`, `signal` and `raise`.

private let breadcrumbCapacity = 512
private let signalTableSize = 32

private nonisolated(unsafe) var reportPath: UnsafeMutablePointer<CChar>?
private nonisolated(unsafe) var breadcrumbBuffer: UnsafeMutablePointer<CChar>?
private nonisolated(unsafe) var signalNames: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
private nonisolated(unsafe) var literalKind: UnsafeMutablePointer<CChar>?
private nonisolated(unsafe) var literalDetail: UnsafeMutablePointer<CChar>?
private nonisolated(unsafe) var literalWhere: UnsafeMutablePointer<CChar>?
private nonisolated(unsafe) var literalNewline: UnsafeMutablePointer<CChar>?
private nonisolated(unsafe) var literalUnknownSignal: UnsafeMutablePointer<CChar>?

/// Set the instant a report starts being written.
///
/// An uncaught Objective-C exception ends in `abort()`, which raises `SIGABRT`,
/// so without this the signal handler would immediately overwrite the far more
/// useful exception report with a bare "SIGABRT".
private nonisolated(unsafe) var hasWrittenReport = false

private func duplicateCString(_ value: String) -> UnsafeMutablePointer<CChar> {
    value.withCString { source in
        let length = strlen(source)
        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: length + 1)
        strcpy(buffer, source)
        return buffer
    }
}

/// `write` is allowed to satisfy only part of a request, so it is looped.
private func writeAll(_ descriptor: Int32, _ text: UnsafePointer<CChar>?) {
    guard let text else { return }
    var remaining = strlen(text)
    var cursor = text
    while remaining > 0 {
        let written = write(descriptor, cursor, remaining)
        if written <= 0 { return }
        cursor += written
        remaining -= written
    }
}

private func writeReport(kind: UnsafePointer<CChar>?, detail: UnsafePointer<CChar>?) {
    guard !hasWrittenReport, let reportPath else { return }
    hasWrittenReport = true
    let descriptor = open(reportPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
    guard descriptor >= 0 else { return }
    writeAll(descriptor, literalKind)
    writeAll(descriptor, kind)
    writeAll(descriptor, literalNewline)
    writeAll(descriptor, literalDetail)
    writeAll(descriptor, detail)
    writeAll(descriptor, literalNewline)
    writeAll(descriptor, literalWhere)
    writeAll(descriptor, breadcrumbBuffer)
    writeAll(descriptor, literalNewline)
    close(descriptor)
}

/// Records the signal, then lets the default handler finish the job.
///
/// Re-raising rather than calling `_exit` keeps the operating system's own crash
/// report intact, so a report here never costs the one Apple would have written.
private let crashSignalHandler: @convention(c) (Int32) -> Void = { signalNumber in
    var name: UnsafeMutablePointer<CChar>?
    if signalNumber >= 0, signalNumber < Int32(signalTableSize) {
        name = signalNames?[Int(signalNumber)]
    }
    writeReport(kind: name ?? literalUnknownSignal, detail: name ?? literalUnknownSignal)
    signal(signalNumber, SIG_DFL)
    raise(signalNumber)
}

/// A crash recovered from a previous run of the app.
nonisolated struct CrashReport: Identifiable, Sendable, Equatable, Codable {
    let id: UUID
    let recordedAt: Date
    /// A short label such as `SIGSEGV` or `NSInvalidArgumentException`.
    let kind: String
    /// What the system said, word for word.
    let detail: String
    /// What the app was doing when it died.
    let breadcrumb: String

    init(id: UUID = UUID(), recordedAt: Date, kind: String, detail: String, breadcrumb: String) {
        self.id = id
        self.recordedAt = recordedAt
        self.kind = kind
        self.detail = detail
        self.breadcrumb = breadcrumb
    }

    /// The one-line summary the banner shows.
    var headline: String {
        breadcrumb.isEmpty ? kind : "\(kind) while \(breadcrumb)"
    }
}

/// Writes down why the process died, in a form that survives the death itself.
///
/// The launch diary records how far a launch got. This records *what happened*,
/// which is the part that was missing: a diary that stops at "route start began"
/// narrows the search to a few hundred lines, while a report that says
/// `SIGSEGV while applying route encryptedDNS` names it outright.
nonisolated enum CrashRecorder {
    private enum Keys {
        static let reports = "crash.recorder.reports.v1"
    }

    /// The most reports kept. Old ones are the least useful and the file is
    /// never pruned by anything else.
    static let maximumReports = 5

    private static let pendingFileName = "crash_pending_v1.txt"

    static func pendingURL(directory: URL) -> URL {
        directory.appendingPathComponent(pendingFileName)
    }

    private static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        }
        return base
    }

    // MARK: - Install

    /// Arms the recorder. Call once, as early in launch as possible.
    static func install(directory: URL? = nil) {
        guard reportPath == nil else { return }

        let target = pendingURL(directory: directory ?? defaultDirectory)
        reportPath = duplicateCString(target.path)

        let breadcrumb = UnsafeMutablePointer<CChar>.allocate(capacity: breadcrumbCapacity)
        breadcrumb[0] = 0
        breadcrumbBuffer = breadcrumb

        literalKind = duplicateCString("kind=")
        literalDetail = duplicateCString("detail=")
        literalWhere = duplicateCString("where=")
        literalNewline = duplicateCString("\n")
        literalUnknownSignal = duplicateCString("unknown signal")

        let names = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: signalTableSize)
        names.initialize(repeating: nil, count: signalTableSize)
        let handled: [(Int32, String)] = [
            (SIGABRT, "SIGABRT"),
            (SIGSEGV, "SIGSEGV"),
            (SIGBUS, "SIGBUS"),
            (SIGILL, "SIGILL"),
            (SIGFPE, "SIGFPE"),
            (SIGTRAP, "SIGTRAP"),
        ]
        for (number, name) in handled where number < Int32(signalTableSize) {
            names[Int(number)] = duplicateCString(name)
        }
        signalNames = names

        note("starting up")

        NSSetUncaughtExceptionHandler { exception in
            let name = exception.name.rawValue
            let reason = exception.reason ?? "no reason given"
            name.withCString { kind in
                reason.withCString { detail in
                    writeReport(kind: kind, detail: detail)
                }
            }
        }

        for (number, _) in handled {
            signal(number, crashSignalHandler)
        }
    }

    // MARK: - Breadcrumb

    /// Records what the app is doing, so a crash can say where it happened.
    ///
    /// Kept word for word. Long digit runs used to be replaced here, which cost
    /// nothing this app wanted and mangled ordinary references — a reference
    /// number is exactly the thing a crash report needs to stay readable.
    static func note(_ activity: String) {
        guard let breadcrumbBuffer else { return }
        activity.withCString { source in
            strncpy(breadcrumbBuffer, source, breadcrumbCapacity - 1)
            breadcrumbBuffer[breadcrumbCapacity - 1] = 0
        }
    }

    /// What the app last said it was doing. Exposed for tests and diagnostics.
    static var currentBreadcrumb: String {
        guard let breadcrumbBuffer else { return "" }
        return String(cString: breadcrumbBuffer)
    }

    // MARK: - Recovery

    /// Turns a report left behind by a dead process into a stored one.
    ///
    /// Returns the recovered report so the caller can decide whether to make
    /// noise about it. Safe to call when nothing crashed.
    @discardableResult
    static func recoverPendingReport(
        directory: URL? = nil,
        defaults: UserDefaults = .standard
    ) -> CrashReport? {
        let url = pendingURL(directory: directory ?? defaultDirectory)
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let recordedAt = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
            .flatMap { $0 } ?? Date()
        try? FileManager.default.removeItem(at: url)

        guard let report = parse(contents, recordedAt: recordedAt) else { return nil }
        var stored = reports(defaults: defaults)
        stored.insert(report, at: 0)
        save(Array(stored.prefix(maximumReports)), defaults: defaults)
        return report
    }

    /// Parses the `key=value` lines the handler writes.
    static func parse(_ contents: String, recordedAt: Date) -> CrashReport? {
        var fields: [String: String] = [:]
        for line in contents.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = String(line[line.startIndex..<separator])
            let value = String(line[line.index(after: separator)...])
            fields[key] = value
        }
        guard let kind = fields["kind"], !kind.isEmpty else { return nil }
        return CrashReport(
            recordedAt: recordedAt,
            kind: kind,
            detail: fields["detail"] ?? kind,
            breadcrumb: fields["where"] ?? ""
        )
    }

    // MARK: - Stored reports

    static func reports(defaults: UserDefaults = .standard) -> [CrashReport] {
        guard let data = defaults.data(forKey: Keys.reports),
              let decoded = try? JSONDecoder().decode([CrashReport].self, from: data) else { return [] }
        return decoded
    }

    static func save(_ reports: [CrashReport], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(reports) else { return }
        defaults.set(data, forKey: Keys.reports)
    }

    static func clearReports(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: Keys.reports)
    }

    /// The readable block appended to the diagnostics text.
    static func diagnosticText(defaults: UserDefaults = .standard) -> String {
        let stored = reports(defaults: defaults)
        guard !stored.isEmpty else { return "Crash reports: none" }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var lines = ["Crash reports (newest first):"]
        for report in stored {
            lines.append("  \(formatter.string(from: report.recordedAt))  \(report.kind)")
            lines.append("    where: \(report.breadcrumb.isEmpty ? "(not recorded)" : report.breadcrumb)")
            if report.detail != report.kind {
                lines.append("    detail: \(report.detail)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
