import Foundation

/// Builds the document-start script that makes what a page *reads* agree with
/// what the header *claims*.
///
/// The header was never the hard part. A page that looks past it finds the
/// screen, the pixel ratio, the touch points, the core count, the memory, the
/// platform string and the brand hints — and until now every one of those said
/// "iPhone" no matter which identity had been picked. A desktop identity that
/// reports a 402-pixel touchscreen with six cores is not a disguise; it is a
/// combination nothing in the world has, which is worse than sending nothing.
///
/// Everything here is defined non-enumerably and non-writably on the instance,
/// the way the real properties are, and the whole thing is wrapped so a throw on
/// one property cannot abandon the rest.
///
/// **What is deliberately not touched.** Language and time zone stay as the
/// device reports them. Claiming a device in one country while the connection
/// comes out of another is the classic contradiction, and the connection is the
/// harder of the two to argue with. Nothing here forges a canvas, a font list or
/// a WebGL string either: those are read by measuring what the engine actually
/// does, and a lie there is detected by comparing it against the drawing itself.
nonisolated enum BrowserDeviceScript {
    /// The script for one device, or `nil` when there is nothing to say.
    ///
    /// Returns `nil` for this device's own identity: the real answers are
    /// already correct, and overriding them with themselves only adds a layer of
    /// redefined properties for a page to notice.
    static func source(for device: BrowserDevice?) -> String? {
        guard let device else { return nil }
        return """
        (function () {
          'use strict';
          var define = function (target, name, value) {
            try {
              Object.defineProperty(target, name, {
                get: function () { return value; },
                configurable: false,
                enumerable: true
              });
            } catch (e) {}
          };

        \(navigatorBlock(device))
        \(screenBlock(device))
        \(touchBlock(device))
        \(hintsBlock(device))
        })();
        """
    }

    // MARK: - Navigator

    private static func navigatorBlock(_ device: BrowserDevice) -> String {
        """
          try {
            define(navigator, 'platform', \(quoted(device.platform)));
            define(navigator, 'vendor', \(quoted(device.vendorString)));
            define(navigator, 'hardwareConcurrency', \(device.cores));
            define(navigator, 'deviceMemory', \(memoryLiteral(device)));
            define(navigator, 'maxTouchPoints', \(device.maxTouchPoints));
          } catch (e) {}
        """
    }

    /// `navigator.deviceMemory` is Chromium-only, and reported in a coarse set
    /// of steps rather than the machine's true size. Firefox and Safari do not
    /// define it at all, so on those it is left undefined rather than invented.
    private static func memoryLiteral(_ device: BrowserDevice) -> String {
        guard device.hints != nil else { return "undefined" }
        let value = device.memoryGB
        return value == value.rounded() ? String(Int(value)) : String(value)
    }

    // MARK: - Screen

    /// Screen, available screen and pixel ratio, all from the one device.
    ///
    /// `availHeight` is the screen minus the system's own furniture: a Windows
    /// taskbar, a Mac menu bar, an Android navigation bar. A device whose
    /// available height equals its screen height exactly is a headless browser
    /// tell, so each form subtracts what its platform really takes.
    private static func screenBlock(_ device: BrowserDevice) -> String {
        let width = device.screen.width
        let height = device.screen.height
        let chrome = systemChromeHeight(device)
        let available = max(height - chrome, 320)
        return """
          try {
            define(screen, 'width', \(width));
            define(screen, 'height', \(height));
            define(screen, 'availWidth', \(width));
            define(screen, 'availHeight', \(available));
            define(screen, 'availLeft', 0);
            define(screen, 'availTop', \(device.form.prefersDesktopSite ? topInset(device) : 0));
            define(screen, 'colorDepth', 24);
            define(screen, 'pixelDepth', 24);
            define(window, 'devicePixelRatio', \(device.screen.pixelRatio));
            if (screen.orientation) {
              define(screen.orientation, 'type', \(quoted(orientation(device))));
              define(screen.orientation, 'angle', 0);
            }
          } catch (e) {}
        """
    }

    /// How much of the screen the operating system keeps for itself.
    private static func systemChromeHeight(_ device: BrowserDevice) -> Int {
        switch device.form {
        case .phone, .tablet:
            return device.system.hasPrefix("Android") ? 48 : 0
        case .laptop, .desktop:
            if device.platform == "MacIntel" { return 25 }
            if device.platform == "Win32" { return 40 }
            return 27
        }
    }

    private static func topInset(_ device: BrowserDevice) -> Int {
        device.platform == "MacIntel" ? 25 : 0
    }

    private static func orientation(_ device: BrowserDevice) -> String {
        device.screen.width > device.screen.height ? "landscape-primary" : "portrait-primary"
    }

    // MARK: - Touch

    /// A desktop with `ontouchstart` on `window` is one of the oldest tells
    /// there is, and this app runs on a phone where it is always present. On a
    /// desktop identity the touch constructors are removed; on a handheld they
    /// are left exactly as WebKit provides them.
    private static func touchBlock(_ device: BrowserDevice) -> String {
        guard !device.form.isTouch else {
            return "  // Handheld: WebKit's own touch support is already correct."
        }
        return """
          try {
            if ('ontouchstart' in window) { delete window.ontouchstart; }
            if (window.TouchEvent) { delete window.TouchEvent; }
            if (window.Touch) { delete window.Touch; }
            if (window.TouchList) { delete window.TouchList; }
          } catch (e) {}
        """
    }

    // MARK: - Client hints

    /// `navigator.userAgentData`, for the browsers that have it.
    ///
    /// Chromium exposes brands, a mobile flag and a set of high-entropy values
    /// that have to be asked for. Safari and Firefox expose nothing at all, so
    /// for those the property is removed rather than filled in — a Firefox that
    /// answers a Chromium-only question is a louder signal than one that does
    /// not answer it.
    private static func hintsBlock(_ device: BrowserDevice) -> String {
        guard let hints = device.hints else {
            return """
              try {
                if ('userAgentData' in navigator) { delete navigator.userAgentData; }
              } catch (e) {}
            """
        }
        let brands = brandArrayLiteral(hints.brands)
        let fullVersions = brandArrayLiteral(hints.fullVersionList)
        return """
          try {
            var highEntropy = {
              architecture: \(quoted(unquote(hints.architecture))),
              bitness: \(quoted(unquote(hints.bitness))),
              brands: \(brands),
              fullVersionList: \(fullVersions),
              mobile: \(hints.isMobile),
              model: \(quoted(unquote(hints.model))),
              platform: \(quoted(unquote(hints.platform))),
              platformVersion: \(quoted(unquote(hints.platformVersion))),
              wow64: false
            };
            var data = {
              brands: \(brands),
              mobile: \(hints.isMobile),
              platform: \(quoted(unquote(hints.platform))),
              getHighEntropyValues: function (wanted) {
                var out = { brands: highEntropy.brands, mobile: highEntropy.mobile, platform: highEntropy.platform };
                (wanted || []).forEach(function (key) {
                  if (key in highEntropy) { out[key] = highEntropy[key]; }
                });
                return Promise.resolve(out);
              },
              toJSON: function () {
                return { brands: highEntropy.brands, mobile: highEntropy.mobile, platform: highEntropy.platform };
              }
            };
            define(navigator, 'userAgentData', data);
          } catch (e) {}
        """
    }

    /// Turns a `Sec-CH-UA` header value into the array of objects
    /// `navigator.userAgentData.brands` is, so the two cannot disagree.
    static func brandArrayLiteral(_ header: String) -> String {
        let entries = header
            .components(separatedBy: ", ")
            .compactMap { part -> String? in
                let pieces = part.components(separatedBy: ";v=")
                guard pieces.count == 2 else { return nil }
                let brand = unquote(pieces[0])
                let version = unquote(pieces[1])
                return "{ brand: \(quoted(brand)), version: \(quoted(version)) }"
            }
        return "[\(entries.joined(separator: ", "))]"
    }

    /// Strips the quotes a header value carries so it can be re-emitted as a
    /// JavaScript string literal.
    static func unquote(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\"") { value.removeFirst() }
        if value.hasSuffix("\"") { value.removeLast() }
        return value
    }

    /// A JavaScript string literal, with everything that could end it escaped.
    static func quoted(_ raw: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(raw.count + 2)
        for character in raw {
            switch character {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\u{2028}": escaped += "\\u2028"
            case "\u{2029}": escaped += "\\u2029"
            default: escaped.append(character)
            }
        }
        return "\"\(escaped)\""
    }

    // MARK: - Request headers

    /// The client-hint headers to attach to a session's first request.
    ///
    /// Only the first. WebKit gives no way to add headers to navigations it
    /// starts itself, so the only place these can ride is a request the app
    /// builds — and rewriting the form submissions a run depends on to attach
    /// them would break the run. Said plainly here rather than pretended
    /// otherwise: the headers cover the opening request, and the values a page
    /// reads in code are complete for every request after it.
    static func requestHeaders(for device: BrowserDevice?) -> [String: String] {
        guard let device, let hints = device.hints else { return [:] }
        var headers = [
            "Sec-CH-UA": hints.brands,
            "Sec-CH-UA-Mobile": hints.isMobile ? "?1" : "?0",
            "Sec-CH-UA-Platform": hints.platform,
        ]
        headers["Sec-CH-UA-Platform-Version"] = hints.platformVersion
        headers["Sec-CH-UA-Full-Version-List"] = hints.fullVersionList
        if unquote(hints.model).isEmpty == false {
            headers["Sec-CH-UA-Model"] = hints.model
        }
        if unquote(hints.architecture).isEmpty == false {
            headers["Sec-CH-UA-Arch"] = hints.architecture
            headers["Sec-CH-UA-Bitness"] = hints.bitness
        }
        return headers
    }
}
