import Foundation
import Observation

/// Holds what the previous run left behind, so the app can own up to it.
///
/// Separate from `LaunchDiaryStore`, which is deliberately storage-only and
/// `nonisolated` so it can run before anything is built. This is the observable
/// front for it: one place the UI can ask "did we die last time, and why".
@MainActor
@Observable
final class LaunchRecovery {
    static let shared = LaunchRecovery()

    /// The crash recovered at launch, until the user has seen it.
    private(set) var pendingReport: CrashReport?

    /// Every report still kept, newest first.
    private(set) var reports: [CrashReport] = []

    private init() {
        reports = CrashRecorder.reports()
    }

    /// Moves a report written by the dying process into storage.
    func recoverPendingCrashReport() {
        pendingReport = CrashRecorder.recoverPendingReport()
        reports = CrashRecorder.reports()
    }

    /// The user has read the banner.
    func acknowledgePendingReport() {
        pendingReport = nil
    }

    func clearReports() {
        CrashRecorder.clearReports()
        reports = []
        pendingReport = nil
    }

    /// The full text for the Copy button, exactly as the crash was recorded.
    ///
    /// The recorder keeps its breadcrumb word for word — it used to blank long
    /// digit runs, which mangled the reference numbers a crash report is read
    /// for — so nothing needs undoing here.
    func shareText(for report: CrashReport) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return """
        PPSR VINCheck crash report
        When: \(formatter.string(from: report.recordedAt))
        What: \(report.kind)
        Where: \(report.breadcrumb.isEmpty ? "(not recorded)" : report.breadcrumb)
        Detail: \(report.detail)
        """
    }
}
