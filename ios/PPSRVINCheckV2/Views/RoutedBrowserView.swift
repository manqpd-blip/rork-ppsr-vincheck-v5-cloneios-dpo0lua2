import SwiftUI
import WebKit

/// A small in-app browser that uses the same route as automation traffic.
/// External Safari links would bypass per-app SOCKS5 and DoH configuration.
struct RoutedBrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var network = NetworkController.shared
    @State private var zoom = PageZoomSettings.shared
    @State private var protection = TrackingProtectionSettings.shared
    @State private var isAuthorized: Bool = false
    @State private var errorMessage: String?

    let url: URL

    var body: some View {
        NavigationStack {
            Group {
                if isAuthorized {
                    RoutedWebView(
                        url: url,
                        routeEpoch: network.routeEpoch,
                        routeGeneration: network.routeGeneration,
                        zoom: zoom.choice,
                        protection: protection.level
                    )
                    .id("\(network.routeEpoch)-\(network.routeGeneration)-\(zoom.choice.id)-\(protection.level.rawValue)")
                } else if let errorMessage {
                    ContentUnavailableView(
                        "Route Blocked",
                        systemImage: "xmark.shield.fill",
                        description: Text(errorMessage)
                    )
                } else {
                    ProgressView("Checking route…")
                }
            }
            .navigationTitle(url.host ?? "Website")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        ForEach(PageZoomChoice.allCases) { choice in
                            Button {
                                zoom.choice = choice
                            } label: {
                                if zoom.choice == choice {
                                    Label(choice.label, systemImage: "checkmark")
                                } else {
                                    Text(choice.label)
                                }
                            }
                        }
                    } label: {
                        Text(zoom.choice.label)
                            .font(.caption.weight(.semibold))
                    }
                    .accessibilityLabel("Page zoom, \(zoom.choice.label)")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task(id: network.routeEpoch) {
            isAuthorized = false
            errorMessage = nil
            do {
                try await network.authorizeTraffic(expectedEpoch: network.routeEpoch)
                isAuthorized = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct RoutedWebView: UIViewRepresentable {
    let url: URL
    let routeEpoch: UInt64
    let routeGeneration: UInt64
    let zoom: PageZoomChoice
    let protection: TrackingProtectionLevel

    func makeCoordinator() -> Coordinator {
        Coordinator(identity: BrowserIdentitySettings.shared.peekIdentity(), protection: protection)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = NetworkController.shared.webKitProxyConfigurations
        configuration.websiteDataStore = store
        BrowserSessionConfigurator.configureSync(
            configuration,
            protection: protection,
            identity: context.coordinator.identity
        )
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = context.coordinator.identity.userAgent
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // The watchable browser keeps the identity it opened with, so what you
        // are looking at does not change underneath you mid-page.
        webView.customUserAgent = context.coordinator.identity.userAgent
        context.coordinator.scheduleZoom(on: webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.zoomTask?.cancel()
        coordinator.zoomTask = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let identity: BrowserIdentityAssignment
        let protection: TrackingProtectionLevel
        var zoomTask: Task<Void, Never>?

        init(identity: BrowserIdentityAssignment, protection: TrackingProtectionLevel) {
            self.identity = identity
            self.protection = protection
        }

        func scheduleZoom(on webView: WKWebView) {
            zoomTask?.cancel()
            zoomTask = Task { @MainActor in
                _ = await PageZoomApplier.apply(to: webView)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            scheduleZoom(on: webView)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            preferences: WKWebpagePreferences
        ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
            BrowserSessionConfigurator.apply(
                preferences: preferences,
                identity: identity,
                protection: protection
            )
            return (.allow, preferences)
        }
    }
}
