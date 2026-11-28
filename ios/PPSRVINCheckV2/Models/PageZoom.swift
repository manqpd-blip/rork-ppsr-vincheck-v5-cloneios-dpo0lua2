import Foundation
import WebKit
import Observation

/// How large the live page should render.
///
/// Honesty only: this changes `WKWebView.pageZoom`. It does not invent a
/// viewport, a device pixel ratio or a browser identity.
nonisolated enum PageZoomChoice: Equatable, Sendable, Hashable, Identifiable {
    case autoFit
    case percent(Int)

    static let percents: [Int] = [50, 75, 100, 125, 150, 175, 200]

    static var allCases: [PageZoomChoice] {
        [.autoFit] + percents.map { .percent($0) }
    }

    var id: String { storageValue }

    var label: String {
        switch self {
        case .autoFit: "Auto-fit"
        case .percent(let value): "\(value)%"
        }
    }

    var storageValue: String {
        switch self {
        case .autoFit: "auto"
        case .percent(let value): "\(value)"
        }
    }

    /// Fixed magnification, or `nil` when the page should be measured first.
    var fixedMagnification: CGFloat? {
        switch self {
        case .autoFit: nil
        case .percent(let value): CGFloat(value) / 100
        }
    }

    static func parse(_ raw: String?) -> PageZoomChoice {
        guard let raw, !raw.isEmpty, raw != "auto" else { return .autoFit }
        guard let value = Int(raw), percents.contains(value) else { return .autoFit }
        return .percent(value)
    }

    /// Scales the page so the whole form fits the visible area, clamped to 50–200%.
    static func autoFitMagnification(
        contentWidth: CGFloat,
        contentHeight: CGFloat,
        viewportWidth: CGFloat,
        viewportHeight: CGFloat
    ) -> CGFloat {
        guard contentWidth > 0, contentHeight > 0, viewportWidth > 0, viewportHeight > 0 else {
            return 1
        }
        let scale = min(viewportWidth / contentWidth, viewportHeight / contentHeight)
        return min(2, max(0.5, scale))
    }

    static func displayLabel(for magnification: CGFloat, isAutoFit: Bool) -> String {
        let percent = Int((magnification * 100).rounded())
        return isAutoFit ? "Auto-fit · \(percent)%" : "\(percent)%"
    }
}

/// Remembered page zoom. One place so Settings, the watchable browser and
/// automation all read the same choice.
@MainActor
@Observable
final class PageZoomSettings {
    static let shared = PageZoomSettings()

    private static let key = "page.zoom.choice.v1"

    var choice: PageZoomChoice {
        didSet {
            guard choice != oldValue else { return }
            UserDefaults.standard.set(choice.storageValue, forKey: Self.key)
        }
    }

    private init() {
        choice = PageZoomChoice.parse(UserDefaults.standard.string(forKey: Self.key))
    }
}

/// Applies the remembered zoom to a live WebView.
@MainActor
enum PageZoomApplier {
    /// Sets `pageZoom` and returns the label evidence should record.
    static func apply(to webView: WKWebView) async -> String {
        let choice = PageZoomSettings.shared.choice
        if let fixed = choice.fixedMagnification {
            webView.pageZoom = fixed
            return choice.label
        }

        webView.pageZoom = 1
        let metrics = await measure(webView)
        let magnification = PageZoomChoice.autoFitMagnification(
            contentWidth: metrics.width,
            contentHeight: metrics.height,
            viewportWidth: metrics.viewportWidth,
            viewportHeight: metrics.viewportHeight
        )
        webView.pageZoom = magnification
        return PageZoomChoice.displayLabel(for: magnification, isAutoFit: true)
    }

    private struct Metrics {
        var width: CGFloat
        var height: CGFloat
        var viewportWidth: CGFloat
        var viewportHeight: CGFloat
    }

    private static func measure(_ webView: WKWebView) async -> Metrics {
        let fallback = Metrics(
            width: max(webView.bounds.width, 1),
            height: max(webView.bounds.height, 1),
            viewportWidth: max(webView.bounds.width, 1),
            viewportHeight: max(webView.bounds.height, 1)
        )
        let script = """
        (function() {
          var doc = document.documentElement;
          var body = document.body;
          var width = Math.max(doc.scrollWidth || 0, body ? body.scrollWidth : 0, doc.clientWidth || 0, 1);
          var height = Math.max(doc.scrollHeight || 0, body ? body.scrollHeight : 0, doc.clientHeight || 0, 1);
          return { w: width, h: height, vw: window.innerWidth || 1, vh: window.innerHeight || 1 };
        })()
        """
        guard let result = try? await webView.evaluateJavaScript(script) as? [String: Any] else {
            return fallback
        }
        let width = cgFloat(result["w"]) ?? fallback.width
        let height = cgFloat(result["h"]) ?? fallback.height
        let viewportWidth = cgFloat(result["vw"]) ?? fallback.viewportWidth
        let viewportHeight = cgFloat(result["vh"]) ?? fallback.viewportHeight
        return Metrics(width: width, height: height, viewportWidth: viewportWidth, viewportHeight: viewportHeight)
    }

    private static func cgFloat(_ value: Any?) -> CGFloat? {
        if let number = value as? NSNumber { return CGFloat(truncating: number) }
        if let number = value as? Double { return CGFloat(number) }
        if let number = value as? Int { return CGFloat(number) }
        return nil
    }
}
