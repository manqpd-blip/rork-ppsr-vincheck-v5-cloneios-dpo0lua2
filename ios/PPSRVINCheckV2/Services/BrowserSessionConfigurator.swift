import Foundation
import WebKit

/// Shared WebKit privacy setup for automation lanes and the watchable browser.
enum BrowserSessionConfigurator {
    /// HTTPS upgrade, phishing warning, content blockers, referrer strip, and
    /// the device signals that have to agree with the claimed identity.
    @MainActor
    static func configure(
        _ config: WKWebViewConfiguration,
        protection: TrackingProtectionLevel,
        identity: BrowserIdentityAssignment? = nil
    ) async {
        applyBaseline(config, protection: protection, identity: identity)
        if let list = await TrackingProtectionRuleStore.shared.ruleList(for: protection) {
            config.userContentController.add(list)
        }
    }

    /// The same setup for callers that cannot await — `makeUIView`, in practice.
    ///
    /// Uses the compiled list when it is already cached, and attaches it as soon
    /// as compilation finishes otherwise. `WKUserContentController` accepts a
    /// rule list after the WebView exists, so the late attach still applies.
    @MainActor
    static func configureSync(
        _ config: WKWebViewConfiguration,
        protection: TrackingProtectionLevel,
        identity: BrowserIdentityAssignment? = nil
    ) {
        applyBaseline(config, protection: protection, identity: identity)
        if let list = TrackingProtectionRuleStore.shared.cachedList(for: protection) {
            config.userContentController.add(list)
            return
        }
        let controller = config.userContentController
        Task { @MainActor in
            if let list = await TrackingProtectionRuleStore.shared.ruleList(for: protection) {
                controller.add(list)
            }
        }
    }

    @MainActor
    private static func applyBaseline(
        _ config: WKWebViewConfiguration,
        protection: TrackingProtectionLevel,
        identity: BrowserIdentityAssignment?
    ) {
        config.upgradeKnownHostsToHTTPS = true
        config.preferences.isFraudulentWebsiteWarningEnabled = true
        config.defaultWebpagePreferences.preferredHTTPSNavigationPolicy = .automaticFallbackToHTTP

        if protection.stripsReferrers {
            let script = WKUserScript(
                source: referrerStripScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
            config.userContentController.addUserScript(script)
        }

        // Every signal a page can read, made to agree with the header the
        // identity sends. At document start and in every frame, because an
        // iframe that answers differently from its parent is itself the tell.
        if let source = identity?.deviceScript {
            config.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            )
        }
    }

    /// Applies content mode and HTTPS policy for one navigation.
    ///
    /// The content mode comes from the device's own shape now rather than from a
    /// list kept beside the headers: a laptop asks for the desktop site because
    /// it is a laptop, not because someone remembered to add it to a second list
    /// that could fall out of step with the first.
    @MainActor
    static func apply(
        preferences: WKWebpagePreferences,
        identity: BrowserIdentityAssignment,
        protection: TrackingProtectionLevel
    ) {
        if let device = identity.device {
            preferences.preferredContentMode = device.form.prefersDesktopSite ? .desktop : .mobile
        } else {
            // This device's own identity, or a pasted header there is nothing to
            // match against. Neither should be forced into a shape.
            preferences.preferredContentMode = .recommended
        }
        preferences.preferredHTTPSNavigationPolicy = .automaticFallbackToHTTP
        _ = protection
    }

    /// The frame a lane should render at for this identity.
    ///
    /// A desktop identity rendering a 402-point page is a desktop in name only:
    /// the site serves its narrow layout, the field positions are the mobile
    /// ones, and the screenshot shows a phone. The claimed screen width is used
    /// instead, with the window's height, so what a run sees matches what it
    /// says it is. Handheld identities keep the window's own size.
    nonisolated static func laneSize(
        for identity: BrowserIdentityAssignment,
        window: CGSize
    ) -> CGSize {
        guard let device = identity.device, device.form.prefersDesktopSite else {
            return window
        }
        let width = CGFloat(device.screen.width)
        // Proportional to the claimed screen, so a page that measures the
        // viewport's aspect ratio is not handed a phone's.
        let height = width * CGFloat(device.screen.height) / CGFloat(device.screen.width)
        return CGSize(width: width, height: max(height, window.height))
    }

    /// Referrer-Policy only. Does not invent a viewport, a canvas, or a device.
    private static let referrerStripScript = """
    (function () {
      try {
        var meta = document.createElement('meta');
        meta.name = 'referrer';
        meta.content = 'no-referrer';
        var parent = document.head || document.documentElement;
        if (parent) parent.insertBefore(meta, parent.firstChild);
      } catch (e) {}
    })();
    """
}
