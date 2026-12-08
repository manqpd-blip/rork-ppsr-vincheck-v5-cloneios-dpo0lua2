import SwiftUI
import UIKit

/// One card, ordered the way it is actually used — now with progressive disclosure.
///
/// Tabs keep the copy job on top (default), and park run / money / meta behind a
/// picker so the first screen stays short.
struct CardDetailView: View {
    enum DetailTab: String, CaseIterable, Identifiable {
        case copy = "Copy"
        case run = "Run"
        case money = "Money"
        case meta = "Meta"
        var id: String { rawValue }
    }

    let card: TestCard
    let vm: AutomationViewModel

    @State private var toast = CopyToast()
    @State private var selectedTab: DetailTab = .copy
    @State private var isRefreshingBIN: Bool = false
    @State private var showingEvidence: Bool = false
    @State private var showingExport: Bool = false
    @State private var issuerURLToOpen: URL?
    @State private var showDeleteConfirm: Bool = false
    @State private var ledger = MoneyLedger.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .bottom) {
            List {
                Picker("Section", selection: $selectedTab) {
                    ForEach(DetailTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)

                switch selectedTab {
                case .copy:
                    CardDetailCopyTab(
                        card: card,
                        vm: vm,
                        toast: toast,
                        showingExport: $showingExport
                    )
                case .run:
                    CardDetailRunTab(
                        card: card,
                        vm: vm,
                        showingEvidence: $showingEvidence,
                        showDeleteConfirm: $showDeleteConfirm
                    )
                case .money:
                    CardDetailMoneyTab(
                        card: card,
                        vm: vm,
                        toast: toast,
                        ledger: ledger
                    )
                case .meta:
                    CardDetailMetaTab(
                        card: card,
                        vm: vm,
                        toast: toast,
                        isRefreshingBIN: $isRefreshingBIN,
                        issuerURLToOpen: $issuerURLToOpen
                    )
                }
            }
            .listStyle(.insetGrouped)

            if let message = toast.message {
                CopyConfirmation(message: message)
                    .padding(.bottom, 24)
            }
        }
        .navigationTitle(card.brand.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .topLeading) {
            #if DEBUG && targetEnvironment(simulator)
            ScreenshotMode.targetMarker("card-detail")
            #endif
        }
        .id(card.id)
        .task(id: card.id) {
            if card.binData == nil {
                await card.loadBINData()
            }
        }
        .sheet(isPresented: $showingEvidence) {
            if let shot = latestEvidence {
                CardEvidenceViewer(screenshot: shot, card: card)
            }
        }
        .sheet(isPresented: $showingExport) {
            SingleCardExportSheet(card: card, toast: toast)
        }
        .sheet(
            isPresented: Binding(
                get: { issuerURLToOpen != nil },
                set: { if !$0 { issuerURLToOpen = nil } }
            )
        ) {
            if let issuerURLToOpen {
                RoutedBrowserView(url: issuerURLToOpen)
            }
        }
        .confirmationDialog(
            "Delete this working card?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                vm.deleteCard(card)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It moves to Removed and can be restored. Test history stays with it. Export first if you want a portable copy of the line.")
        }
    }

    private var latestEvidence: DebugScreenshot? {
        vm.debugScreenshots.filter { $0.cardId == card.id }.first
    }
}

// MARK: - The card face

/// The card as a compact reference strip, every part of it tappable.
///
/// Deliberately about half the height of the slab it replaces. The old one was
/// 180 points of gradient that pushed the billing details — the thing people
/// actually came for — off the bottom of the screen on a small phone.
struct CardFaceStrip: View {
    let vm: AutomationViewModel
    let card: TestCard
    let flag: String
    let country: String
    let bank: String
    let onCopy: (String, String) -> Void

    private var primaryInk: Color {
        card.prestige == .none ? .white : CardPrestigePalette.lettering
    }

    private var secondaryInk: Color {
        card.prestige == .none ? .white.opacity(0.85) : CardPrestigePalette.lettering.opacity(0.78)
    }

    private var tertiaryInk: Color {
        card.prestige == .none ? .white.opacity(0.55) : CardPrestigePalette.lettering.opacity(0.6)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: card.brand.iconName)
                    .font(.title3)
                    .foregroundStyle(primaryInk)

                if !flag.isEmpty {
                    Text(flag)
                        .font(.subheadline)
                        .fixedSize()
                }

                Text(bank.isEmpty ? card.brand.rawValue : bank)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                statusPip
            }

            HStack(alignment: .center, spacing: 8) {
                FlowLayout(spacing: 6, lineSpacing: 4) {
                    BINIncompatibilityBadge(bin: card.binPrefix, onDarkPlate: true)

                    if !card.combinedTallyText.isEmpty {
                        Text(card.combinedTallyText)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(secondaryInk)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                CardActionButtons(
                    vm: vm,
                    card: card,
                    wayAmountOverride: card.needsPayWayVerify ? .twenty : nil
                )
            }

            // Under the result, never beside it. A badge that sits level with
            // the status pip gets read as a second verdict, which is precisely
            // what these are not.
            CardOutcomeBadgeRow(card: card, vm: vm)

            Button {
                onCopy("card number", card.number)
            } label: {
                Text(groupedNumber)
                    .font(.system(size: 21, weight: .semibold, design: .monospaced))
                    .foregroundStyle(primaryInk)
                    .tracking(1.2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)

            HStack(alignment: .bottom, spacing: 22) {
                faceField("EXPIRES", card.formattedExpiry, copyLabel: "expiry")
                faceField("CVV", card.cvv, copyLabel: "security code")

                Spacer(minLength: 0)

                if !country.isEmpty {
                    Text(country.uppercased())
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(0.8)
                        .foregroundStyle(tertiaryInk)
                        .lineLimit(1)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                LinearGradient(
                    colors: card.prestige == .none
                        ? [card.brand.color, card.brand.color.opacity(0.55)]
                        : [CardPrestigePalette.diamondLight, CardPrestigePalette.diamond, CardPrestigePalette.diamondDeep],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                // A soft highlight running off the top corner, so the strip reads
                // as a surface catching light rather than a flat coloured box.
                RadialGradient(
                    colors: [.white.opacity(0.22), .clear],
                    center: .topTrailing,
                    startRadius: 4,
                    endRadius: 220
                )
            }
        }
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
        .overlay {
            if card.prestige == .onFire {
                FlameBorder(burst: false)
                    .clipShape(.rect(cornerRadius: 14, style: .continuous))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(card.prestige == .none ? .white.opacity(0.16) : CardPrestigePalette.diamondDeep.opacity(0.7), lineWidth: card.prestige == .none ? 0.5 : 1.4)
        )
    }

    private var statusPip: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(card.status.color)
                .frame(width: 6, height: 6)
            Text(card.status.rawValue.uppercased())
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .tracking(0.5)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.black.opacity(0.22), in: Capsule())
    }

    private func faceField(_ label: String, _ value: String, copyLabel: String) -> some View {
        Button {
            onCopy(copyLabel, value)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .tracking(0.7)
                    .foregroundStyle(tertiaryInk)
                Text(value)
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .foregroundStyle(primaryInk)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// Grouped in fours, like every other place this app shows a number.
    ///
    /// This used to give Amex its printed 4-6-5. It no longer does, and that is the
    /// point: grouping is only useful if the shape is the same on the card page, in
    /// the list and on the notch, and a number that regroups itself between screens
    /// is harder to read back than one grouped slightly differently from the
    /// plastic. See `CardDigits.grouped`.
    private var groupedNumber: String {
        card.displayNumber
    }
}

struct StatItem: View {
    let value: String
    let label: String
    let color: Color

    var body: some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(.title3, design: .monospaced, weight: .bold))
                .foregroundStyle(color)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

