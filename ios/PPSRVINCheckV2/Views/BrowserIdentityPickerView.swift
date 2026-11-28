import SwiftUI

/// Picks the device the in-app browser presents itself as.
///
/// Not a list of header strings any more. Each row is a whole device — screen,
/// sharpness, touch, cores, memory and brand hints all travel together — so the
/// thing being chosen is the identity rather than one line of it.
struct BrowserIdentityPickerView: View {
    @Bindable var identity: BrowserIdentitySettings

    @State private var searchTerm: String = ""

    /// Families that still have a device matching the search.
    private var visibleFamilies: [(family: BrowserUserAgentFamily, devices: [BrowserDevice])] {
        BrowserUserAgentFamily.deviceFamilies.compactMap { family in
            let matches = family.devices.filter { $0.matches(searchTerm) }
            return matches.isEmpty ? nil : (family, matches)
        }
    }

    private var isSearching: Bool {
        !searchTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        List {
            if !isSearching {
                rotationSection
                thisDeviceSection
            }

            if visibleFamilies.isEmpty {
                ContentUnavailableView {
                    Label("No Devices Match", systemImage: "magnifyingglass")
                } description: {
                    Text("Nothing in the catalogue matches \"\(searchTerm)\".")
                }
            }

            ForEach(visibleFamilies, id: \.family) { group in
                Section {
                    ForEach(group.devices) { device in
                        Button {
                            identity.selection = .catalogue(device.id)
                        } label: {
                            deviceRow(device)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(group.family.title)
                } footer: {
                    if let first = group.devices.first, first.engineTruth == .approximated {
                        Text(engineNote(for: group.family))
                    }
                }
            }

            if !isSearching {
                customSection
            }
        }
        .listStyle(.insetGrouped)
        .searchable(
            text: $searchTerm,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Model, system or screen"
        )
        .navigationTitle("Browser Identity")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: identity.markedSelection)
    }

    // MARK: - Sections

    private var rotationSection: some View {
        Section {
            Toggle(isOn: $identity.autoRotate) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-Rotate Identity")
                    Text("A different device on every report")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(.teal)
        } footer: {
            Text(identity.autoRotate
                 ? "Rotation is on, and steps through all \(BrowserDeviceCatalogue.all.count) devices before repeating. Tapping one below sets where it starts next — it does not lock to it."
                 : "Rotation is off. The device you tap below is used for every report.")
        }
    }

    private var thisDeviceSection: some View {
        Section {
            Button {
                identity.selection = .thisDevice
            } label: {
                plainRow(
                    title: "This iPhone",
                    detail: "Its own header and its own real numbers",
                    isMarked: identity.markedSelection == .thisDevice
                )
            }
            .buttonStyle(.plain)
            .disabled(identity.autoRotate)
        } header: {
            Text("This Device")
        } footer: {
            Text("Nothing is altered: the header, the screen and everything else are this phone's own. Left out of rotation.")
        }
    }

    private var customSection: some View {
        Section {
            Button {
                identity.selection = .custom
            } label: {
                plainRow(
                    title: "Custom",
                    detail: "A header you paste, and nothing else changed to match",
                    isMarked: identity.markedSelection == .custom
                )
            }
            .buttonStyle(.plain)
            .disabled(identity.autoRotate)

            if identity.selection == .custom {
                TextField("Custom User-Agent", text: $identity.customString, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
        } header: {
            Text("Custom")
        } footer: {
            Text("The screen, touch, cores and hints stay as this phone reports them, because a pasted line says nothing about what they should be. A catalogue device above is the consistent choice.")
        }
    }

    // MARK: - Rows

    private func deviceRow(_ device: BrowserDevice) -> some View {
        let isMarked = identity.markedSelection == .catalogue(device.id)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(device.model)
                        .font(.body)
                        .foregroundStyle(.primary)
                    if device.engineTruth == .native {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption2)
                            .foregroundStyle(.teal)
                            .accessibilityHidden(true)
                    }
                }
                Text(device.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if isMarked, identity.autoRotate {
                    Text("Rotation starts here")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.teal)
                }
            }
            Spacer(minLength: 8)
            if isMarked {
                Image(systemName: identity.autoRotate ? "arrow.triangle.2.circlepath.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(.teal)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isMarked ? [.isSelected] : [])
        .accessibilityLabel("\(device.model), \(device.family.title), \(device.detail)")
        .accessibilityHint(device.engineTruth.note)
    }

    private func plainRow(title: String, detail: String, isMarked: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(identity.autoRotate ? .secondary : .primary)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if isMarked {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.teal)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isMarked ? [.isSelected] : [])
    }

    /// Said plainly rather than implied: these identities are aligned as far as
    /// they can go, and the engine underneath is still WebKit.
    private func engineNote(for family: BrowserUserAgentFamily) -> String {
        "Screen, touch, cores, memory and brand hints all match the device. "
            + "\(family.title) is not this phone's engine, though, so a determined check can still tell WebKit drew the page. "
            + "The Safari devices are the ones that are true all the way down."
    }
}
