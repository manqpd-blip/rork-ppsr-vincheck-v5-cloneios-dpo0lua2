import SwiftUI
import UIKit

/// Activity, screenshots, debug captures, crash reports.
struct SettingsDiagnosticsSection: View {
    @Bindable var vm: AutomationViewModel
    @Bindable var recovery: LaunchRecovery

    @State private var cropX: String = ""
    @State private var cropY: String = ""
    @State private var cropW: String = ""
    @State private var cropH: String = ""
    @State private var showCropEditor: Bool = false
    @State private var didCopyCrashReports: Bool = false

    var body: some View {
        activitySection
        screenshotSection
            .sheet(isPresented: $showCropEditor) {
                cropEditorSheet
            }
        debugSection
        crashReportSection
    }

    private var activitySection: some View {
        Section {
            NavigationLink {
                ConsoleView(vm: vm)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Activity")
                            .font(.body)
                        Text("Connection checks, retries, imports and run summaries")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if vm.logProblemCount > 0 {
                        Text("\(vm.logProblemCount)")
                            .font(.system(.caption2, design: .rounded, weight: .heavy))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.orange, in: Capsule())
                    }
                }
            }
        } header: {
            Text("Activity")
        }
    }
    private var screenshotSection: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "text.viewfinder")
                    .foregroundStyle(.indigo)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Focus On The Verdict")
                        .font(.body)
                    Text("Centres on the first \"debt\" at 1.00x")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(vm.screenshotCropRect == .zero ? "Auto" : "Manual")
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .foregroundStyle(vm.screenshotCropRect == .zero ? .green : .orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((vm.screenshotCropRect == .zero ? Color.green : Color.orange).opacity(0.12))
                    .clipShape(Capsule())
            }

            HStack(spacing: 10) {
                Image(systemName: "internaldrive")
                    .foregroundStyle(.indigo)
                Text("Stored")
                Spacer()
                Text(vm.screenshotStorageDescription)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Button {
                cropX = vm.screenshotCropRect == .zero ? "" : "\(Int(vm.screenshotCropRect.origin.x))"
                cropY = vm.screenshotCropRect == .zero ? "" : "\(Int(vm.screenshotCropRect.origin.y))"
                cropW = vm.screenshotCropRect == .zero ? "" : "\(Int(vm.screenshotCropRect.size.width))"
                cropH = vm.screenshotCropRect == .zero ? "" : "\(Int(vm.screenshotCropRect.size.height))"
                showCropEditor = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "crop")
                        .foregroundStyle(.indigo)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Manual Override")
                            .font(.body)
                        Text(vm.screenshotCropRect == .zero ? "Not set — the verdict region is found automatically" : "Fixed crop: \(Int(vm.screenshotCropRect.origin.x)),\(Int(vm.screenshotCropRect.origin.y)) \(Int(vm.screenshotCropRect.width))×\(Int(vm.screenshotCropRect.height))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            if vm.screenshotCropRect != .zero {
                Button(role: .destructive) {
                    vm.screenshotCropRect = .zero
                    vm.persistSettings()
                    vm.log("Cleared manual crop — back to finding the verdict automatically")
                } label: {
                    Label("Back To Automatic", systemImage: "wand.and.stars")
                }
            }
        } header: {
            Text("Screenshots")
        } footer: {
            Text(vm.screenshotCropRect == .zero
                 ? "A check keeps one picture: the response page, cropped to the first place it says \"debt\" and photographed at 1.00x so the wording is sharp. If the page never says it, the crop falls back to the other outcome wording, then to the visible page. Failures still write their diagnostics to Activity as text."
                 : "A fixed region is being used instead of finding the verdict automatically. Clear it to go back to automatic — a manual crop stops matching as soon as the page layout changes.")
        }
    }

    private var debugSection: some View {
        Section {
            Toggle(isOn: $vm.debugMode) {
                HStack(spacing: 10) {
                    Image(systemName: "ladybug.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Debug Mode")
                            .font(.body)
                        Text("Keeps one verdict picture per check for review")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .tint(.orange)

            if vm.debugMode {
                NavigationLink {
                    DebugScreenshotsView(vm: vm)
                } label: {
                    HStack {
                        Image(systemName: "photo.stack")
                            .foregroundStyle(.orange)
                        Text("Verdict Captures")
                        Spacer()
                        Text("\(vm.debugScreenshots.count)")
                            .font(.system(.caption, design: .monospaced, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                }

                if !vm.debugScreenshots.isEmpty {
                    Button(role: .destructive) {
                        vm.clearDebugScreenshots()
                    } label: {
                        Label("Clear All Captures", systemImage: "trash")
                    }
                }
            }
        } header: {
            Text("Debug")
        } footer: {
            Text(vm.debugMode
                 ? "Captures the verdict picture from each check. DEBUG builds start with this on; Release starts off so shipping builds do not photograph card flows unless you turn it on. The \(vm.screenshotCap) most recent captures are kept."
                 : "Enable to keep the verdict picture from each check. Without it, disputing a result means paying for another search. Release builds leave this off by default.")
        }
    }
    private var crashReportSection: some View {
        Section {
            if recovery.reports.isEmpty {
                LabeledContent("Crashes recorded", value: "None")
            } else {
                ForEach(recovery.reports) { report in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(report.kind)
                            .font(.subheadline.weight(.semibold))
                        Text(report.breadcrumb.isEmpty ? "Activity was not recorded" : "While \(report.breadcrumb)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if report.detail != report.kind {
                            Text(report.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(report.recordedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = recovery.shareText(for: report)
                        } label: {
                            Label("Copy report", systemImage: "doc.on.doc")
                        }
                    }
                }

                Button {
                    UIPasteboard.general.string = recovery.reports
                        .map { recovery.shareText(for: $0) }
                        .joined(separator: "\n\n")
                    didCopyCrashReports = true
                } label: {
                    Label(didCopyCrashReports ? "Copied" : "Copy All Reports", systemImage: "doc.on.doc")
                }

                Button(role: .destructive) {
                    recovery.clearReports()
                } label: {
                    Label("Clear Crash Reports", systemImage: "trash")
                }
            }
        } header: {
            Text("Crash Reports")
        } footer: {
            Text("Written the moment the app dies, so the next launch can say what happened and what it was doing. Card numbers and card details are never recorded.")
        }
        .sensoryFeedback(.success, trigger: didCopyCrashReports)
    }
    private var cropEditorSheet: some View {
        NavigationStack {
            VStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Focus Crop Area")
                        .font(.headline)
                    Text("Only needed if the automatic verdict detection is picking the wrong region. A fixed rectangle stops matching as soon as the page layout changes, so leave this unset unless you have a reason.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("X")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            TextField("0", text: $cropX)
                                .keyboardType(.numberPad)
                                .font(.system(.body, design: .monospaced))
                                .padding(10)
                                .background(Color(.tertiarySystemGroupedBackground))
                                .clipShape(.rect(cornerRadius: 8))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Y")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            TextField("0", text: $cropY)
                                .keyboardType(.numberPad)
                                .font(.system(.body, design: .monospaced))
                                .padding(10)
                                .background(Color(.tertiarySystemGroupedBackground))
                                .clipShape(.rect(cornerRadius: 8))
                        }
                    }
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Width")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            TextField("390", text: $cropW)
                                .keyboardType(.numberPad)
                                .font(.system(.body, design: .monospaced))
                                .padding(10)
                                .background(Color(.tertiarySystemGroupedBackground))
                                .clipShape(.rect(cornerRadius: 8))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Height")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            TextField("400", text: $cropH)
                                .keyboardType(.numberPad)
                                .font(.system(.body, design: .monospaced))
                                .padding(10)
                                .background(Color(.tertiarySystemGroupedBackground))
                                .clipShape(.rect(cornerRadius: 8))
                        }
                    }
                }

                Spacer()
            }
            .padding()
            .navigationTitle("Focus Crop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showCropEditor = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let x = Double(cropX) ?? 0
                        let y = Double(cropY) ?? 0
                        let w = Double(cropW) ?? 0
                        let h = Double(cropH) ?? 0
                        if w > 0 && h > 0 {
                            vm.screenshotCropRect = CGRect(x: x, y: y, width: w, height: h)
                            vm.log("Manual crop set: \(Int(x)),\(Int(y)) \(Int(w))×\(Int(h)) — automatic verdict detection is now off", level: .warning)
                        } else {
                            vm.screenshotCropRect = .zero
                            vm.log("Manual crop cleared (invalid dimensions) — back to automatic")
                        }
                        vm.persistSettings()
                        showCropEditor = false
                    }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

}
