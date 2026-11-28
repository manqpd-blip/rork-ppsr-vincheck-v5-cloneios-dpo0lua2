import SwiftUI

/// The full resolver list for Encrypted DNS: Rotate at the top, Test All, and
/// every built-in preset grouped by where its provider says it lives.
///
/// Its own screen rather than a menu because 26 entries is too many to read in
/// a drop-down, and because each row carries more than a name: the city, what
/// the resolver filters, the last response time measured from this phone, and
/// whether it is switched on. Within each group the fastest come first and the
/// switched-off ones sit greyed at the bottom, each with Try Again.
struct DNSResolverListView: View {
    @State private var network = NetworkController.shared
    @State private var customDraft: String = ""
    @State private var customError: String?
    @State private var showCustomField: Bool = false

    private var isRotating: Bool { network.dnsRotates }
    private var enabledCount: Int { network.enabledBuiltIns.count }

    var body: some View {
        List {
            rotateSection
            testAllSection
            ForEach(DNSHosting.allCases, id: \.self) { hosting in
                hostingSection(hosting)
            }
            customSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Resolvers")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if !network.dnsResolver.isBuiltIn {
                customDraft = network.dnsResolver.url
                showCustomField = true
            }
        }
        .alert(
            "Custom Resolver",
            isPresented: Binding(
                get: { customError != nil },
                set: { if !$0 { customError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(customError ?? "")
        }
    }

    // MARK: - Rotate

    private var rotateSection: some View {
        Section {
            Button {
                guard !isRotating else { return }
                network.dnsRotates = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.title3)
                        .foregroundStyle(.teal)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Rotate")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(rotateCaption)
                            .font(.caption)
                            .foregroundStyle(enabledCount <= 1 ? .orange : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if isRotating {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.teal)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: isRotating)
        } footer: {
            Text("Every name lookup picks one resolver at random from the ones switched on. All browser lanes share the pool, so one check may touch several resolvers, and each check's log names the one that answered. A resolver that does not answer hands the lookup to another straight away.")
        }
    }

    private var rotateCaption: String {
        switch enabledCount {
        case 0: return "Every resolver is switched off — nothing to rotate through"
        case 1: return "Only 1 resolver is on — nothing to rotate until another is switched on"
        default: return "Random pick from \(enabledCount) resolvers on each lookup"
        }
    }

    // MARK: - Test All

    private var testAllSection: some View {
        Section {
            Button {
                Task { await network.testAllResolvers() }
            } label: {
                HStack(spacing: 12) {
                    if network.isTestingAllResolvers {
                        ProgressView()
                            .frame(width: 28)
                    } else {
                        Image(systemName: "gauge.with.needle")
                            .font(.title3)
                            .foregroundStyle(.teal)
                            .frame(width: 28)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(network.isTestingAllResolvers ? "Testing \(network.testingResolverURLs.count) left…" : "Test All")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .contentTransition(.numericText())
                        Text(testAllCaption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(network.isTestingAllResolvers)
        } footer: {
            HStack(spacing: 10) {
                legend(.green, "under 50ms")
                legend(.orange, "under 150ms")
                legend(.red, "slower")
            }
        }
    }

    private var testAllCaption: String {
        let tested = DNSResolverPresets.builtIns.filter { network.health(for: $0).lastTestedAt != nil }.count
        let off = DNSResolverPresets.builtIns.count - enabledCount
        var parts: [String] = ["Resolves \(PPSREndpoint.host) through all \(DNSResolverPresets.builtIns.count) from this phone"]
        if tested > 0 {
            parts.append("\(tested) tested\(off > 0 ? ", \(off) off" : "")")
        }
        return parts.joined(separator: " · ")
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
        }
    }

    // MARK: - Groups

    private func hostingSection(_ hosting: DNSHosting) -> some View {
        Section {
            ForEach(sorted(DNSResolverPresets.builtIns.filter { $0.hosting == hosting })) { resolver in
                resolverRow(resolver)
            }
        } header: {
            Text(hosting.title)
        } footer: {
            Text(hosting.footnote)
        }
    }

    /// Fastest first, then untested, then switched-off at the bottom.
    private func sorted(_ resolvers: [DNSResolver]) -> [DNSResolver] {
        resolvers.sorted { lhs, rhs in
            let left = network.health(for: lhs)
            let right = network.health(for: rhs)
            if left.isDisabled != right.isDisabled { return !left.isDisabled }
            switch (left.latencyMs, right.latencyMs) {
            case let (l?, r?): return l < r
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none): return lhs.name < rhs.name
            }
        }
    }

    // MARK: - Row

    private func resolverRow(_ resolver: DNSResolver) -> some View {
        let health = network.health(for: resolver)
        let isSelected = !isRotating && network.dnsResolver == resolver
        let isTesting = network.testingResolverURLs.contains(resolver.url)

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                guard !isSelected else { return }
                network.dnsResolver = resolver
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? .teal : Color(.tertiaryLabel))
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(resolver.name)
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(health.isDisabled ? .secondary : .primary)
                        Text("\(resolver.location) · \(resolver.filtering)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    if isTesting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        latencyBadge(health)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if health.isDisabled {
                HStack(spacing: 10) {
                    Image(systemName: "power.circle")
                        .foregroundStyle(.secondary)
                    Text(offCaption(health))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        Task { await network.retestResolver(resolver) }
                    } label: {
                        Text("Try Again")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.teal)
                    .disabled(isTesting)
                }
                .padding(.leading, 40)
            }
        }
        .padding(.vertical, 2)
        .opacity(health.isDisabled ? 0.72 : 1)
        .contextMenu {
            if health.isDisabled {
                Button {
                    network.switchOnResolver(resolver)
                } label: {
                    Label("Switch On Without Testing", systemImage: "power")
                }
            } else {
                Button(role: .destructive) {
                    network.switchOffResolver(resolver)
                } label: {
                    Label("Switch Off", systemImage: "power")
                }
            }
            Button {
                Task { await network.retestResolver(resolver) }
            } label: {
                Label("Test This One", systemImage: "gauge.with.needle")
            }
            Button {
                UIPasteboard.general.string = resolver.url
            } label: {
                Label("Copy Address", systemImage: "doc.on.doc")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLine(for: resolver, health: health, isSelected: isSelected))
    }

    private func offCaption(_ health: ResolverHealth) -> String {
        var text = "Off"
        if let reason = health.failureReason {
            text += " · \(reason)"
        }
        if let at = health.lastTestedAt {
            text += " · \(at.formatted(.relative(presentation: .named)))"
        }
        return text
    }

    @ViewBuilder
    private func latencyBadge(_ health: ResolverHealth) -> some View {
        if health.isDisabled {
            Text("OFF")
                .font(.system(.caption2, design: .rounded).weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(.tertiarySystemFill), in: Capsule())
        } else if let ms = health.latencyMs, let grade = health.grade {
            let color = gradeColor(grade)
            Text("\(ms) ms")
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(color)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(color.opacity(0.14), in: Capsule())
                .contentTransition(.numericText())
        } else {
            Text("untested")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func gradeColor(_ grade: ResolverHealth.Grade) -> Color {
        switch grade {
        case .fast: .green
        case .fair: .orange
        case .slow: .red
        }
    }

    private func accessibilityLine(for resolver: DNSResolver, health: ResolverHealth, isSelected: Bool) -> String {
        var parts: [String] = [resolver.name, resolver.location, resolver.filtering]
        if isSelected { parts.append("selected") }
        if health.isDisabled {
            parts.append("switched off")
        } else if let ms = health.latencyMs {
            parts.append("\(ms) milliseconds")
        } else {
            parts.append("untested")
        }
        return parts.joined(separator: ", ")
    }

    // MARK: - Custom

    private var customSection: some View {
        Section {
            if showCustomField {
                TextField("https://…/dns-query", text: $customDraft)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(applyCustom)
                Button("Use This Address", action: applyCustom)
                    .disabled(customDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                Button {
                    showCustomField = true
                } label: {
                    Label("Custom address…", systemImage: "pencil.line")
                }
            }
        } header: {
            Text("Custom")
        } footer: {
            Text(!network.dnsResolver.isBuiltIn && !isRotating
                 ? "Using \(network.dnsResolver.url). A custom address is a single pick — it is never rotated and never switched off automatically."
                 : "A custom address is a single pick — it is never rotated and never switched off automatically. HTTPS only.")
        }
    }

    private func applyCustom() {
        let resolver = DNSResolver(
            name: "Custom",
            url: customDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            isBuiltIn: false
        )
        guard resolver.isValid else {
            customError = "Encrypted DNS requires a valid HTTPS address with a host."
            return
        }
        network.dnsResolver = resolver
    }
}
