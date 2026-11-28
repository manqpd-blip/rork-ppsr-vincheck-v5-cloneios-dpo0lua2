import Foundation
import UserNotifications
import os

@MainActor
final class NotificationService {
    static let shared = NotificationService()

    private let center = UNUserNotificationCenter.current()
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PPSRVINCheckV2",
        category: "notifications"
    )

    func requestPermission() {
        Task { _ = await resolveAuthorization() }
    }

    /// Reads the live authorization state rather than trusting a cached flag.
    ///
    /// The previous implementation cached `isAuthorized` from a fire-and-forget
    /// permission request at init. Anything posted before that request returned
    /// was silently dropped, and the flag never noticed permission being revoked
    /// in Settings afterwards.
    private func resolveAuthorization() async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound, .badge])
            } catch {
                logger.error("Notification authorization request failed: \(error.localizedDescription, privacy: .public)")
                return false
            }
        case .denied:
            return false
        @unknown default:
            return false
        }
    }

    func sendConnectionFailure(detail: String) {
        post(title: "Connection Failure", body: detail)
    }

    func sendBatchComplete(working: Int, dead: Int, requeued: Int) {
        let total = working + dead + requeued
        let pct = total > 0 ? Int(Double(working) / Double(total) * 100) : 0
        post(title: "Batch Complete", body: "\(working) alive (\(pct)%), \(dead) dead, \(requeued) requeued")
    }

    func sendTokenisationComplete(stored: Int, declined: Int, unsettled: Int) {
        post(
            title: "Tokenisation Complete",
            body: "\(stored) stored, \(declined) declined, \(unsettled) unsettled"
        )
    }

    func sendTestingPausedOrStopped(action: String) {
        post(title: "Testing \(action)", body: "Queue has been \(action.lowercased()) by user.")
    }

    private func post(title: String, body: String) {
        Task { [weak self] in
            guard let self else { return }
            guard await self.resolveAuthorization() else {
                self.logger.debug("Notification suppressed — not authorized")
                return
            }

            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default

            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            do {
                // The result of `add` used to be discarded entirely, so a rejected
                // notification looked identical to a delivered one.
                try await self.center.add(request)
            } catch {
                self.logger.error("Failed to schedule notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
