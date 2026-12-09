import SwiftUI

/// Which job a card action actually does.
///
/// The one question the working tab, the one-tap list and every run launcher
/// ask, so the three answers cannot quietly disagree with what a run does.
nonisolated enum CardRunMode: String, CaseIterable, Identifiable, Sendable {
    case ppsr
    case tokenise
    case way
    case boatFacts

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ppsr: "PPSR"
        case .tokenise: "Tokenise"
        case .way: "PayWay"
        case .boatFacts: "BoatFacts"
        }
    }

    /// The modes the bars offer. PayWay is deliberately absent: it is strictly
    /// single-item on demand — a card's own "Check Payway" button or the Card
    /// Details action — and never a mode a run or a whole list can be put in.
    static var barCases: [CardRunMode] { [.ppsr, .tokenise, .boatFacts] }

    /// Modes currently available on run bars: hides standalone `Tokenise` while
    /// automatic tokenise double-checking owns the payment service, matching Settings.
    @MainActor
    static func barCases(for vm: AutomationViewModel) -> [CardRunMode] {
        vm.doubleCheckFailedWithTokenise ? [.ppsr, .boatFacts] : [.ppsr, .tokenise, .boatFacts]
    }
}

extension AutomationViewModel {
    /// The mode the working tab and card lists present, derived from the active
    /// execution flags so the picker and actual run behavior can never diverge.
    var cardRunMode: CardRunMode {
        if tokeniseModeActive { return .tokenise }
        if boatFactsModeActive { return .boatFacts }
        return .ppsr
    }

    /// Chooses a mode on the bar. The modes are exclusive — switching to one
    /// switches the others off, because a card action can only ever mean one
    /// thing. PayWay is not among them: it never owns a mode.
    func setCardRunMode(_ mode: CardRunMode) {
        switch mode {
        case .ppsr:
            tokeniseModeEnabled = false
            boatFactsCheckEnabled = false
        case .tokenise:
            guard !doubleCheckFailedWithTokenise else { return }
            boatFactsCheckEnabled = false
            tokeniseModeEnabled = true
        case .boatFacts:
            tokeniseModeEnabled = false
            boatFactsCheckEnabled = true
        case .way:
            // Not offered on the bar; a PayWay payment is only ever started
            // from a card's own button.
            break
        }
    }
}

/// The mode toggle: PPSR and Tokenise.
///
/// One definition rather than copies per screen, for the reason the test
/// swipe is one definition: a control that says one thing while a run does
/// another is worse than no control at all. PayWay has no segment here by
/// design — it is triggered per card, never as a mode a run is put in.
struct RunModeBar: View {
    let vm: AutomationViewModel

    /// Half-height controls for the screens where the card list should
    /// dominate. Same three modes, same chips — just less chrome per row.
    var isCompact: Bool = false
    /// False when the caller already put the mode picker on the row above.
    var showsModePicker: Bool = true

    var body: some View {
        VStack(spacing: isCompact ? 6 : 10) {
            if showsModePicker {
                Picker("Card action", selection: modeBinding) {
                    ForEach(CardRunMode.barCases(for: vm)) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(isCompact ? .mini : .regular)
            }

            // PayWay amount for the row buttons — not the wave charge. Label
            // makes that explicit so PPSR/Tokenise/BoatFacts modes are not
            // mistaken for PayWay waves.
            WayAmountControlRow(
                vm: vm,
                isCompact: isCompact,
                prompt: "PayWay button charges"
            )

            // The live payment page pops up as its own sheet the moment the
            // page is fully loaded, on any tab. When the user has hidden it,
            // this is how it comes back — from any screen the bar is on.
            if vm.isWayRun && vm.isWayLivePageReady && vm.wayLiveWatchMinimised {
                Button {
                    vm.wayLiveWatchMinimised = false
                } label: {
                    Label("Show Live Page", systemImage: "eye")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(isCompact ? .small : .regular)
                .tint(ConsoleTheme.process)
                .padding(.top, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // The headless switch, shown whenever it can matter: a run you
            // cannot see is a choice made here, not a surprise.
            if vm.boatFactsModeActive || vm.isBoatFactsRun {
                Button {
                    vm.boatFactsHeadless.toggle()
                } label: {
                    Label(
                        vm.boatFactsHeadless
                            ? "BoatFacts Headless — tap to watch the page"
                            : "BoatFacts Headful — tap to hide the page",
                        systemImage: vm.boatFactsHeadless ? "eye.slash" : "eye"
                    )
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                .buttonStyle(.bordered)
                .controlSize(isCompact ? .small : .regular)
                .tint(vm.boatFactsHeadless ? ConsoleTheme.warning : ConsoleTheme.process)
                .padding(.top, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // The hull-report page, while a BoatFacts run is going — the same
            // look-only glance, one row lower. Headless runs drive the page
            // invisibly and say so instead of showing it.
            if vm.isBoatFactsRun && !vm.boatFactsHeadless {
                if vm.isBoatFactsLivePageReady && vm.boatFactsLiveWatchMinimised {
                    Button {
                        vm.boatFactsLiveWatchMinimised = false
                    } label: {
                        Label("Show Live Page", systemImage: "eye")
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(isCompact ? .small : .regular)
                    .tint(ConsoleTheme.process)
                    .padding(.top, 4)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
                BoatFactsWatchView(vm: vm)
                    .padding(.top, 4)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if vm.isBoatFactsRun && vm.boatFactsHeadless {
                Label("BoatFacts is running headless — the page is driven invisibly, so there is nothing to watch.", systemImage: "eye.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, isCompact ? 12 : 16)
        .padding(.top, isCompact ? 6 : 8)
        .padding(.bottom, isCompact ? 8 : 10)
        .background(Color(.secondarySystemGroupedBackground))
        .animation(.snappy, value: vm.isWayRun)
        .animation(.snappy, value: vm.isWayLivePageReady)
        .animation(.snappy, value: vm.wayLiveWatchMinimised)
        .animation(.snappy, value: vm.isBoatFactsRun)
        .animation(.snappy, value: vm.boatFactsHeadless)
        .animation(.snappy, value: vm.isBoatFactsLivePageReady)
        .animation(.snappy, value: vm.boatFactsLiveWatchMinimised)
        .sensoryFeedback(.selection, trigger: vm.cardRunMode)
        .sensoryFeedback(.impact(weight: .light), trigger: vm.boatFactsHeadless)
    }

    private var modeBinding: Binding<CardRunMode> {
        Binding(
            get: { vm.cardRunMode },
            set: { vm.setCardRunMode($0) }
        )
    }
}
