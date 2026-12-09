import SwiftUI

/// Compact PayWay amount chips — always next to PayWay actions so the charge
/// is visible before money moves.
struct WayAmountPicker: View {
    @Binding var selection: WayAmount
    var isCompact: Bool = false
    /// When set, only these amounts are offered (e.g. Verify pins `$20`).
    var allowed: [WayAmount] = WayAmount.allCases

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: isCompact ? 6 : 8) {
                ForEach(allowed) { amount in
                    Button {
                        selection = amount
                    } label: {
                        Text(amount.label)
                            .font(isCompact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                            .padding(.horizontal, isCompact ? 10 : 12)
                            .padding(.vertical, isCompact ? 6 : 8)
                            .background(
                                selection == amount
                                    ? Color.green.opacity(0.22)
                                    : Color.primary.opacity(0.06),
                                in: .capsule
                            )
                            .foregroundStyle(selection == amount ? Color.green : Color.secondary)
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        selection == amount ? Color.green.opacity(0.55) : Color.clear,
                                        lineWidth: 1
                                    )
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("PayWay \(amount.label)")
                    .accessibilityAddTraits(selection == amount ? .isSelected : [])
                }
            }
        }
    }
}

/// One-line PayWay affordance: amount chips + the current charge callout.
struct WayAmountControlRow: View {
    @Bindable var vm: AutomationViewModel
    var isCompact: Bool = false
    var prompt: String = "PayWay charges"

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 6 : 8) {
            HStack(spacing: 6) {
                Image(systemName: "creditcard.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                Text("\(prompt) \(vm.wayAmount.label)")
                    .font(isCompact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                Spacer(minLength: 0)
            }
            WayAmountPicker(selection: $vm.wayAmount, isCompact: isCompact)
        }
        .accessibilityElement(children: .contain)
    }
}
