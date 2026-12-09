import Foundation
import WebKit

/// Extracts a Turnstile/reCAPTCHA/hCaptcha challenge from a live WKWebView,
/// solves Turnstile via CapSolver, and injects the token back into the page.
///
/// reCAPTCHA/hCaptcha kinds fall through to person handoff — CapSolver Turnstile
/// is what PayWay draws on every review. Injection fills response fields and
/// fires any data-callback / turnstile callback the page registered.
@MainActor
enum TurnstileAutoSolver {
    struct PageChallenge: Sendable {
        let websiteURL: String
        let websiteKey: String
        let kind: String
        let action: String?
        let cdata: String?
    }

    enum Outcome: Sendable {
        case solved
        case unavailable(String)
        case failed(String)
    }

    /// Reads sitekey + page URL from the live page, or nil when nothing is drawn.
    static func readChallenge(in webView: WKWebView) async -> PageChallenge? {
        let js = """
        (function() {
          function attr(el, name) { return el ? (el.getAttribute(name) || '') : ''; }
          var el = document.querySelector('.cf-turnstile, [data-sitekey], .g-recaptcha, .h-captcha, iframe[src*="challenges.cloudflare"], iframe[src*="turnstile"]');
          var sitekey = '';
          var kind = 'unknown';
          var action = '';
          var cdata = '';
          if (el) {
            sitekey = attr(el, 'data-sitekey');
            action = attr(el, 'data-action');
            cdata = attr(el, 'data-cdata');
            var hint = String((attr(el, 'src') || '') + ' ' + (attr(el, 'class') || '') + ' ' + (el.id || '')).toLowerCase();
            if (hint.indexOf('hcaptcha') >= 0 || hint.indexOf('h-captcha') >= 0) kind = 'hCaptcha';
            else if (hint.indexOf('cloudflare') >= 0 || hint.indexOf('turnstile') >= 0 || (el.className || '').toString().indexOf('cf-turnstile') >= 0) kind = 'Turnstile';
            else if (hint.indexOf('recaptcha') >= 0) kind = 'reCAPTCHA';
            if (!sitekey && el.tagName === 'IFRAME') {
              try {
                var u = new URL(el.getAttribute('src') || '', location.href);
                sitekey = u.searchParams.get('sitekey') || u.searchParams.get('k') || '';
                if (u.host.indexOf('cloudflare') >= 0 || u.pathname.indexOf('turnstile') >= 0) kind = 'Turnstile';
              } catch (e) {}
            }
          }
          if (!sitekey) {
            var inputs = document.querySelectorAll('[data-sitekey]');
            for (var i = 0; i < inputs.length; i++) {
              sitekey = attr(inputs[i], 'data-sitekey');
              if (sitekey) {
                action = attr(inputs[i], 'data-action') || action;
                cdata = attr(inputs[i], 'data-cdata') || cdata;
                var h = String(attr(inputs[i], 'class') || '').toLowerCase();
                if (h.indexOf('cf-turnstile') >= 0) kind = 'Turnstile';
                break;
              }
            }
          }
          if (!sitekey) return null;
          return JSON.stringify({
            sitekey: sitekey,
            pageurl: location.href || '',
            kind: kind,
            action: action,
            cdata: cdata
          });
        })()
        """
        guard let raw = try? await webView.evaluateJavaScript(js) as? String,
              let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sitekey = object["sitekey"] as? String,
              !sitekey.isEmpty,
              let pageurl = object["pageurl"] as? String,
              !pageurl.isEmpty else {
            return nil
        }
        return PageChallenge(
            websiteURL: pageurl,
            websiteKey: sitekey,
            kind: object["kind"] as? String ?? "unknown",
            action: {
                let value = object["action"] as? String ?? ""
                return value.isEmpty ? nil : value
            }(),
            cdata: {
                let value = object["cdata"] as? String ?? ""
                return value.isEmpty ? nil : value
            }()
        )
    }

    /// Solves Turnstile via CapSolver and injects the token. Non-Turnstile kinds
    /// return `.unavailable` so the caller can fall back to person handoff.
    static func solveAndInject(in webView: WKWebView) async -> Outcome {
        guard CapSolverKeyStore.hasKey else {
            return .unavailable("No CapSolver API key saved")
        }
        guard let challenge = await readChallenge(in: webView) else {
            return .unavailable("No captcha sitekey on the page")
        }
        let kind = challenge.kind.lowercased()
        guard kind.contains("turnstile") || kind == "unknown" else {
            return .unavailable("Page shows \(challenge.kind), not Turnstile — handing over")
        }

        do {
            let token = try await CapSolverTurnstileClient.solve(
                challenge: .init(
                    websiteURL: challenge.websiteURL,
                    websiteKey: challenge.websiteKey,
                    action: challenge.action,
                    cdata: challenge.cdata
                )
            )
            let injected = await inject(token: token, into: webView)
            return injected
                ? .solved
                : .failed("Token received but the page would not accept the injection")
        } catch is CancellationError {
            return .failed("Solve cancelled")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Writes the token into response fields and fires page callbacks.
    static func inject(token: String, into webView: WKWebView) async -> Bool {
        let escaped = token
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "")
        let js = """
        (function() {
          var token = '\(escaped)';
          var filled = false;
          ['cf-turnstile-response', 'g-recaptcha-response', 'h-captcha-response'].forEach(function(name) {
            document.querySelectorAll('[name=\"' + name + '\"]').forEach(function(el) {
              el.value = token;
              el.dispatchEvent(new Event('input', { bubbles: true }));
              el.dispatchEvent(new Event('change', { bubbles: true }));
              filled = true;
            });
          });
          document.querySelectorAll('textarea[id*=\"turnstile\" i], input[id*=\"turnstile\" i]').forEach(function(el) {
            el.value = token;
            filled = true;
          });
          document.querySelectorAll('[data-callback]').forEach(function(el) {
            var name = el.getAttribute('data-callback');
            try { if (name && typeof window[name] === 'function') { window[name](token); filled = true; } } catch (e) {}
          });
          try {
            if (window.turnstile && typeof window.turnstile.getResponse === 'function') {
              // Best-effort: some embeds expose widgets via turnstile.
            }
          } catch (e) {}
          // Mark answered for our own page reader.
          return filled || document.querySelector('[name=\"cf-turnstile-response\"]') !== null;
        })()
        """
        let result = try? await webView.evaluateJavaScript(js)
        if let flag = result as? Bool { return flag }
        // Some WebKit builds return NSNumber.
        if let number = result as? NSNumber { return number.boolValue }
        return result != nil
    }
}
