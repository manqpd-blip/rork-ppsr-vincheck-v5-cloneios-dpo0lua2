import SwiftUI
import UIKit

/// Collapses the launch-attention stack into one disclosure when more than two
/// notices would otherwise bury the run control.
struct LaunchAttentionStack: View {
    let crashReport: CrashReport?
    let showAutoPin: Bool
    let migration: CardResultMigrationReport?
    let onDismissMigration: () -> Void
    let showSafeStart: Bool
    let storageFault: CardStorageFault?

    @State private var isExpanded: Bool = false

    private var issueCount: Int {
        var count = 0
        if crashReport != nil { count += 1 }
        if showAutoPin { count += 1 }
        if let migration, !migration.isEmpty { count += 1 }
        if showSafeStart { count += 1 }
        if storageFault != nil { count += 1 }
        return count
    }

    var body: some View {
        if issueCount == 0 {
            EmptyView()
        } else if issueCount > 2 && !isExpanded {
            disclosureChip
        } else {
            VStack(spacing: 12) {
                banners
                if issueCount > 2 {
                    Button("Show less") {
                        withAnimation(.snappy) { isExpanded = false }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ConsoleTheme.process)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    private var disclosureChip: some View {
        Button {
            withAnimation(.snappy) { isExpanded = true }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(ConsoleTheme.warning)
                Text("\(issueCount) issues")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Text("Show")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ConsoleTheme.process)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(ConsoleTheme.warning.opacity(0.12), in: .rect(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(ConsoleTheme.warning.opacity(0.35), lineWidth: 1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(issueCount) launch issues")
        .accessibilityHint("Shows each notice")
    }

    @ViewBuilder
    private var banners: some View {
        // Priority order: crash → storage fault → auto-pin → safe-start → migration.
        if let crashReport {
            CrashReportBanner(report: crashReport)
        }
        if let storageFault {
            StorageFaultBanner(fault: storageFault)
        }
        if showAutoPin {
            AutoPinNoticeBanner()
        }
        if showSafeStart {
            SafeStartBanner()
        }
        if let migration, !migration.isEmpty {
            ResultMigrationBanner(report: migration, onDismiss: onDismissMigration)
        }
    }
}

/// Shown once, after a launch that follows a crash.
///
/// Deliberately specific. "Something went wrong" tells the user nothing they did
/// not already know; naming what died and what the app was doing at the time is
/// the whole reason the recorder exists.
struct CrashReportBanner: View {
    let report: CrashReport
    @State private var recovery = LaunchRecovery.shared
    @State private var hasCopied: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "bolt.trianglebadge.exclamationmark.fill")
                    .font(.title3)
                    .foregroundStyle(ConsoleTheme.warning)
                VStack(alignment: .leading, spacing: 3) {
                    Text("The app closed unexpectedly")
                        .font(.subheadline.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = recovery.shareText(for: report)
                    hasCopied = true
                } label: {
                    Text(hasCopied ? "Copied" : "Copy report")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(ConsoleTheme.routePreferred)

                Button {
                    recovery.acknowledgePendingReport()
                } label: {
                    Text("Dismiss")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ConsoleTheme.warning.opacity(0.12), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ConsoleTheme.warning.opacity(0.35), lineWidth: 1)
        }
        .sensoryFeedback(.success, trigger: hasCopied)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("The app closed unexpectedly. \(detail)")
    }

    private var detail: String {
        if report.breadcrumb.isEmpty {
            return "\(report.kind). The full report is in Settings."
        }
        return "\(report.kind) while \(report.breadcrumb). The full report is in Settings."
    }
}

/// Shown once, after the one-time move onto PPSR-only results.
///
/// A card quietly changing status between launches is the sort of thing that
/// makes an app impossible to trust, so the tidy-up says exactly what it moved
/// and why rather than doing it silently and hoping nobody notices.
struct ResultMigrationBanner: View {
    let report: CardResultMigrationReport
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.title3)
                    .foregroundStyle(ConsoleTheme.routePreferred)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Only PPSR decides a card now")
                        .font(.subheadline.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button {
                onDismiss()
            } label: {
                Text("Got it")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(ConsoleTheme.routePreferred)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ConsoleTheme.routePreferred.opacity(0.10), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ConsoleTheme.routePreferred.opacity(0.30), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Only PPSR decides a card now. \(detail)")
    }

    private var detail: String {
        var text = "\(report.summary). Payment and tokenise badges no longer keep a number out of an import on their own; paid PayWay / BoatFacts and Verify settle still write status when policy says so."
        if report.leftAlone > 0 {
            text += " \(report.leftAlone) card\(report.leftAlone == 1 ? "" : "s") judged by a real report \(report.leftAlone == 1 ? "was" : "were") left exactly as \(report.leftAlone == 1 ? "it was" : "they were")."
        }
        return text
    }
}

/// Blocking notice when card-library writes are frozen.
///
/// `PersistenceService` refuses every save while `storageFault` is set so an
/// unreadable file cannot be overwritten with an empty library. This banner
/// says so on the dashboard until the fault clears.
struct StorageFaultBanner: View {
    let fault: CardStorageFault

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.title3)
                    .foregroundStyle(ConsoleTheme.danger)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Card saving is paused")
                        .font(.subheadline.weight(.semibold))
                    Text(fault.message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ConsoleTheme.danger.opacity(0.12), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ConsoleTheme.danger.opacity(0.35), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Card saving is paused. \(fault.message)")
    }
}

/// Shown when the app moved itself off a mode that kept killing it.
struct AutoPinNoticeBanner: View {
    @State private var network = NetworkController.shared

    var body: some View {
        if let pinned = network.autoPinnedAwayFrom {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                        .font(.title3)
                        .foregroundStyle(ConsoleTheme.routePreferred)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Switched to Direct")
                            .font(.subheadline.weight(.semibold))
                        Text("\(pinned.displayName) brought the app down twice in a row, so this launch opened on Direct instead. Nothing else about your setup changed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        network.retryAutoPinnedMode()
                    } label: {
                        Text("Try \(pinned.shortName) again")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ConsoleTheme.routePreferred)

                    Button {
                        network.dismissAutoPinNotice()
                    } label: {
                        Text("Stay on Direct")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ConsoleTheme.routePreferred.opacity(0.10), in: .rect(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(ConsoleTheme.routePreferred.opacity(0.30), lineWidth: 1)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
