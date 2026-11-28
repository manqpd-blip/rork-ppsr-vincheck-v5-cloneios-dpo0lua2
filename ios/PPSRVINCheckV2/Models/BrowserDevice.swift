import Foundation

/// What kind of machine a device is.
///
/// Drives the things that follow from shape rather than from brand: whether
/// there is a touchscreen, whether the page is asked for in its mobile or
/// desktop form, and how the picker groups the catalogue.
nonisolated enum BrowserDeviceForm: String, Sendable, CaseIterable {
    case phone
    case tablet
    case laptop
    case desktop

    /// True for the two forms a finger reaches.
    var isTouch: Bool { self == .phone || self == .tablet }

    /// Desktop and laptop ask for the desktop site; a finger asks for mobile.
    ///
    /// Taken from the device's own shape rather than set per identity, which is
    /// how a "Chrome on Windows" identity used to be able to request the mobile
    /// page and contradict its own header.
    var prefersDesktopSite: Bool { self == .laptop || self == .desktop }

    var label: String {
        switch self {
        case .phone: "Phone"
        case .tablet: "Tablet"
        case .laptop: "Laptop"
        case .desktop: "Desktop"
        }
    }
}

/// How far down a claimed identity is actually true.
///
/// The honest limit, written into the type so it cannot be quietly forgotten:
/// this app draws pages with WebKit. An Apple identity is WebKit claiming to be
/// WebKit and holds up all the way down. Everything else is WebKit wearing
/// another browser's name, and while every signal around it can be made to
/// agree, a determined check can still tell which engine rendered the page.
nonisolated enum BrowserEngineTruth: String, Sendable {
    /// The engine really is the one the identity names.
    case native
    /// Every signal agrees, but the engine underneath is WebKit.
    case approximated

    var note: String {
        switch self {
        case .native: "Real WebKit \u{2014} true all the way down"
        case .approximated: "Signals aligned \u{2014} the engine underneath is still WebKit"
        }
    }
}

/// A device's screen, in the units a page reads it in.
nonisolated struct BrowserScreen: Equatable, Sendable {
    /// CSS pixels across, in the orientation the device is normally held.
    let width: Int
    /// CSS pixels down.
    let height: Int
    /// `window.devicePixelRatio`.
    let pixelRatio: Double

    /// How the picker prints it.
    var label: String {
        let ratio = pixelRatio == pixelRatio.rounded()
            ? String(Int(pixelRatio))
            : String(format: "%.4g", pixelRatio)
        return "\(width)\u{00D7}\(height) @\(ratio)x"
    }
}

/// The brand and platform hints a Chromium browser volunteers.
///
/// Nil for Safari and Firefox, which send none at all \u2014 inventing them there
/// would be a contradiction rather than a disguise.
nonisolated struct BrowserClientHints: Equatable, Sendable {
    /// `Sec-CH-UA`, already formatted.
    let brands: String
    /// `Sec-CH-UA-Full-Version-List`.
    let fullVersionList: String
    /// `Sec-CH-UA-Platform`, quoted.
    let platform: String
    /// `Sec-CH-UA-Platform-Version`, quoted.
    let platformVersion: String
    /// `Sec-CH-UA-Model`. Empty everywhere but Android, which is the one place
    /// a real browser genuinely names the model.
    let model: String
    let architecture: String
    let bitness: String
    let isMobile: Bool
}

/// One real device the browser can present itself as.
///
/// The whole identity, not a header. Every field here is something a page can
/// read, and they are kept together in one value so they cannot drift apart:
/// the old design carried a single User-Agent string and left the screen, the
/// touch points, the core count and the page mode saying whatever this iPhone
/// happened to say \u2014 so a desktop identity contradicted itself the moment
/// anything looked past the header.
nonisolated struct BrowserDevice: Identifiable, Equatable, Sendable {
    /// Stable, and stored in settings. The ids from the header-only design are
    /// kept as the ids of the devices that replaced them, so a choice made
    /// before this change still resolves.
    let id: String
    /// The model, as it is sold.
    let model: String
    let vendor: String
    let form: BrowserDeviceForm
    let family: BrowserUserAgentFamily
    /// Operating system and version, for the picker and the consistency check.
    let system: String
    /// The browser's own version, matching what the header claims.
    let browserVersion: String
    let userAgent: String
    let screen: BrowserScreen
    /// `navigator.maxTouchPoints`.
    let maxTouchPoints: Int
    /// `navigator.hardwareConcurrency`.
    let cores: Int
    /// `navigator.deviceMemory`, in gigabytes. Chromium reports this clamped to
    /// 0.25/0.5/1/2/4/8 and never above 8, however much the machine has.
    let memoryGB: Double
    /// `navigator.platform`.
    let platform: String
    /// `navigator.vendor`.
    let vendorString: String
    let hints: BrowserClientHints?
    let engineTruth: BrowserEngineTruth

    var displayName: String { "\(model) \u{00B7} \(family.title)" }

    /// The second line of a picker row: everything that has to agree.
    var detail: String { "\(system) \u{00B7} \(screen.label) \u{00B7} \(form.label)" }

    var prefersDesktopSite: Bool { form.prefersDesktopSite }

    /// What the picker's search box matches against.
    func matches(_ term: String) -> Bool {
        let needle = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        let haystack = [model, vendor, system, family.title, form.label, screen.label]
            .joined(separator: " ")
            .lowercased()
        return haystack.contains(needle)
    }
}

// MARK: - The catalogue

/// Every device the app can present itself as.
///
/// Each entry is a real, current combination: the browser version fits the
/// system version, which fits the model, which fits the screen and its
/// sharpness. Nothing here pairs a browser with a system it was never released
/// for, and nothing claims a screen its model does not have.
///
/// **On model names in headers.** Modern Chrome on Android deliberately reports
/// no model \u2014 every one of them says `Android 10; K` \u2014 and Safari on iPhone never
/// reported one either. Writing real model names into those headers would be the
/// giveaway, not the disguise, because no real device sends them. So each header
/// keeps exactly the shape that device genuinely sends, and the model identifies
/// itself through the screen, the cores, the memory and the client hints
/// instead, which is where a real device puts it.
///
/// **On the frozen Apple system token.** Since iOS 26, Safari no longer reports
/// the system it is running on. Every iPhone and iPad now sends `OS 18_7`,
/// whether it is sitting on iOS 18.7 or on the newest 26 release, and only the
/// `Version/` token moves. A header claiming `iPhone OS 26_0` is therefore a
/// string no iPhone has sent since 2025: it identifies the sender as something
/// imitating an iPhone, which is the opposite of the point.
nonisolated enum BrowserDeviceCatalogue {
    /// Chromium's version pair, identical across Chrome, Edge, Opera and
    /// Samsung Internet because they are all the same engine underneath.
    private static let chromeMajor = "151"
    private static let chromeFull = "151.0.0.0"
    /// Chrome on iOS was never part of Chromium's version reduction, so it still
    /// sends the whole build number where the desktop build sends `151.0.0.0`.
    private static let chromeIOSFull = "151.0.7922.112"
    private static let firefoxVersion = "153.0"
    private static let safariVersion = "26.6"
    private static let edgeFull = "151.0.0.0"
    private static let operaDesktop = "137.0.0.0"
    private static let operaMobile = "89.0.0.0"
    private static let samsungVersion = "28.0"

    /// The system version every WebKit browser on iOS and iPadOS reports, frozen
    /// by Apple so the real one cannot be read out of the header.
    static let frozenAppleSystemToken = "18_7"

    /// "iOS 26.6" becomes "26.6".
    ///
    /// On an Apple handheld, Safari's version *is* the system's version, so
    /// deriving one from the other removes the only way the two could disagree.
    static func systemVersion(of system: String) -> String {
        String(system.split(separator: " ").last ?? "")
    }

    /// "iOS 26.6" becomes "26_6_0", the shape a non-Safari browser on iOS writes
    /// into its header. Those browsers still report the real system; Safari's is
    /// the only one that was frozen.
    static func appleSystemToken(of system: String) -> String {
        var parts = systemVersion(of: system).split(separator: ".").map(String.init)
        while parts.count < 3 { parts.append("0") }
        return parts.joined(separator: "_")
    }

    /// What WebKit answers `navigator.hardwareConcurrency` with on a handheld.
    ///
    /// Two values and nothing in between, to blunt exactly this kind of
    /// profiling: 8 for eight cores or more, 4 for everything below. Every
    /// iPhone from the 11 to the 17 therefore reports 4, however many cores it
    /// really has, which makes a six-core iPhone a number no iPhone returns.
    static func webKitHandheldCores(realCores: Int) -> Int { realCores >= 8 ? 8 : 4 }

    // MARK: Header composition

    /// A Chromium header, with the tokens in the order real builds emit them.
    ///
    /// Order is not cosmetic. Edge and Opera append their token *after*
    /// `Safari/537.36`; Samsung Internet puts its own *before* `Chrome`. Getting
    /// that wrong produces a string no real browser has ever sent, which is a
    /// louder signal than sending nothing at all.
    private static func chromiumHeader(
        os: String,
        leading: String = "",
        trailing: String = "",
        isMobile: Bool
    ) -> String {
        var header = "Mozilla/5.0 (\(os)) AppleWebKit/537.36 (KHTML, like Gecko) "
        if !leading.isEmpty { header += "\(leading) " }
        header += "Chrome/\(chromeFull) "
        if isMobile { header += "Mobile " }
        header += "Safari/537.36"
        if !trailing.isEmpty { header += " \(trailing)" }
        return header
    }

    private static func brandList(_ extra: (name: String, version: String)?, full: Bool) -> String {
        let notABrand = full ? "\"Not;A=Brand\";v=\"99.0.0.0\"" : "\"Not;A=Brand\";v=\"99\""
        let chromium = full ? "\"Chromium\";v=\"\(chromeFull)\"" : "\"Chromium\";v=\"\(chromeMajor)\""
        guard let extra else {
            let chrome = full ? "\"Google Chrome\";v=\"\(chromeFull)\"" : "\"Google Chrome\";v=\"\(chromeMajor)\""
            return [notABrand, chrome, chromium].joined(separator: ", ")
        }
        let branded = full
            ? "\"\(extra.name)\";v=\"\(extra.version).0.0\""
            : "\"\(extra.name)\";v=\"\(extra.version)\""
        return [notABrand, chromium, branded].joined(separator: ", ")
    }

    // MARK: Apple builders

    /// One iPhone, described from its system outwards.
    ///
    /// Only the shape of the screen and the system it runs are given here.
    /// Everything a page can read follows from those by rule rather than by
    /// hand: the header carries the frozen system token, Safari's version is the
    /// system's version, the core count is WebKit's clamped answer, and the
    /// touch points are the five every iPhone reports. There is no parameter
    /// left that can be filled in wrongly.
    private static func iPhone(
        id: String,
        model: String,
        width: Int,
        height: Int,
        pixelRatio: Double = 3,
        memory: Double = 8,
        system: String
    ) -> BrowserDevice {
        let safari = systemVersion(of: system)
        return BrowserDevice(
            id: id,
            model: model,
            vendor: "Apple",
            form: .phone,
            family: .safari,
            system: system,
            browserVersion: safari,
            userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS \(frozenAppleSystemToken) like Mac OS X) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(safari) Mobile/15E148 Safari/604.1",
            screen: BrowserScreen(width: width, height: height, pixelRatio: pixelRatio),
            maxTouchPoints: 5,
            // No iPhone has ever had eight cores to report, so all of them say 4.
            cores: webKitHandheldCores(realCores: 6),
            memoryGB: memory,
            platform: "iPhone",
            vendorString: "Apple Computer, Inc.",
            hints: nil,
            engineTruth: .native
        )
    }

    private static func iPad(
        id: String,
        model: String,
        width: Int,
        height: Int,
        realCores: Int,
        memory: Double,
        system: String = "iPadOS \(safariVersion)"
    ) -> BrowserDevice {
        let safari = systemVersion(of: system)
        return BrowserDevice(
            id: id,
            model: model,
            vendor: "Apple",
            form: .tablet,
            family: .safari,
            system: system,
            browserVersion: safari,
            userAgent: "Mozilla/5.0 (iPad; CPU OS \(frozenAppleSystemToken) like Mac OS X) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(safari) Mobile/15E148 Safari/604.1",
            screen: BrowserScreen(width: width, height: height, pixelRatio: 2),
            maxTouchPoints: 5,
            cores: webKitHandheldCores(realCores: realCores),
            memoryGB: memory,
            platform: "iPad",
            vendorString: "Apple Computer, Inc.",
            hints: nil,
            engineTruth: .native
        )
    }

    private static func mac(
        id: String,
        model: String,
        form: BrowserDeviceForm,
        width: Int,
        height: Int,
        cores: Int
    ) -> BrowserDevice {
        BrowserDevice(
            id: id,
            model: model,
            vendor: "Apple",
            form: form,
            family: .safari,
            system: "macOS \(safariVersion)",
            browserVersion: safariVersion,
            // Safari on macOS has reported 10_15_7 since Big Sur; Apple freezes
            // it deliberately, so sending the real version would be the anomaly.
            // The handhelds caught up with this in iOS 26.
            userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(safariVersion) Safari/605.1.15",
            screen: BrowserScreen(width: width, height: height, pixelRatio: 2),
            maxTouchPoints: 0,
            cores: cores,
            memoryGB: 8,
            platform: "MacIntel",
            vendorString: "Apple Computer, Inc.",
            hints: nil,
            engineTruth: .native
        )
    }

    // MARK: Android builder

    /// A Chromium browser on an Android handset or tablet.
    ///
    /// The header carries `Android 10; K` whatever the device is, because that
    /// is what every modern Chromium build on Android sends. The model travels
    /// in the client hints, which is where a real one puts it.
    private static func android(
        id: String,
        model: String,
        vendor: String,
        form: BrowserDeviceForm,
        family: BrowserUserAgentFamily,
        androidVersion: String,
        width: Int,
        height: Int,
        pixelRatio: Double,
        cores: Int,
        hintModel: String,
        leading: String = "",
        trailing: String = "",
        brandExtra: (name: String, version: String)? = nil
    ) -> BrowserDevice {
        BrowserDevice(
            id: id,
            model: model,
            vendor: vendor,
            form: form,
            family: family,
            system: "Android \(androidVersion)",
            browserVersion: chromeFull,
            userAgent: chromiumHeader(
                os: "Linux; Android 10; K",
                leading: leading,
                trailing: trailing,
                isMobile: form == .phone
            ),
            screen: BrowserScreen(width: width, height: height, pixelRatio: pixelRatio),
            maxTouchPoints: 5,
            cores: cores,
            memoryGB: 8,
            platform: "Linux armv81",
            vendorString: "Google Inc.",
            hints: BrowserClientHints(
                brands: brandList(brandExtra, full: false),
                fullVersionList: brandList(brandExtra, full: true),
                platform: "\"Android\"",
                platformVersion: "\"\(androidVersion).0.0\"",
                model: "\"\(hintModel)\"",
                architecture: "\"\"",
                bitness: "\"\"",
                isMobile: form == .phone
            ),
            engineTruth: .approximated
        )
    }

    // MARK: Desktop builders

    private static func chromiumDesktop(
        id: String,
        model: String,
        vendor: String,
        form: BrowserDeviceForm,
        family: BrowserUserAgentFamily,
        system: String,
        platformHint: String,
        platformVersion: String,
        osToken: String,
        width: Int,
        height: Int,
        pixelRatio: Double,
        cores: Int,
        platform: String,
        leading: String = "",
        trailing: String = "",
        brandExtra: (name: String, version: String)? = nil
    ) -> BrowserDevice {
        BrowserDevice(
            id: id,
            model: model,
            vendor: vendor,
            form: form,
            family: family,
            system: system,
            browserVersion: chromeFull,
            userAgent: chromiumHeader(os: osToken, leading: leading, trailing: trailing, isMobile: false),
            screen: BrowserScreen(width: width, height: height, pixelRatio: pixelRatio),
            maxTouchPoints: 0,
            cores: cores,
            memoryGB: 8,
            platform: platform,
            vendorString: "Google Inc.",
            hints: BrowserClientHints(
                brands: brandList(brandExtra, full: false),
                fullVersionList: brandList(brandExtra, full: true),
                platform: "\"\(platformHint)\"",
                platformVersion: "\"\(platformVersion)\"",
                model: "\"\"",
                architecture: "\"x86\"",
                bitness: "\"64\"",
                isMobile: false
            ),
            engineTruth: .approximated
        )
    }

    private static func firefox(
        id: String,
        model: String,
        vendor: String,
        form: BrowserDeviceForm,
        system: String,
        osToken: String,
        width: Int,
        height: Int,
        pixelRatio: Double,
        cores: Int,
        platform: String
    ) -> BrowserDevice {
        BrowserDevice(
            id: id,
            model: model,
            vendor: vendor,
            form: form,
            family: .firefox,
            system: system,
            browserVersion: firefoxVersion,
            userAgent: form == .phone
                ? "Mozilla/5.0 (\(osToken)) Gecko/\(firefoxVersion) Firefox/\(firefoxVersion)"
                : "Mozilla/5.0 (\(osToken); rv:\(firefoxVersion)) Gecko/20100101 Firefox/\(firefoxVersion)",
            screen: BrowserScreen(width: width, height: height, pixelRatio: pixelRatio),
            maxTouchPoints: form.isTouch ? 5 : 0,
            cores: cores,
            // Firefox rounds this to a power of two and caps it at 8.
            memoryGB: 8,
            platform: platform,
            // Firefox reports an empty vendor. Filling it in would be the tell.
            vendorString: "",
            // Firefox sends no client hints at all.
            hints: nil,
            engineTruth: .approximated
        )
    }

    // MARK: - Entries

    /// Every device, in picker order.
    static let all: [BrowserDevice] = appleDevices + androidDevices + windowsDevices + otherDesktopDevices

    private static let appleDevices: [BrowserDevice] = iPhones + iPads + macs

    /// The iPhones, in the order the world actually holds them.
    ///
    /// Not the phones Apple is selling, which is a much shorter and much newer
    /// list than the one people are browsing on. The order matters, because
    /// rotation walks the catalogue from the top: the entries most likely to be
    /// indistinguishable from a stranger come up most often, and the unusual
    /// ones sit at the back.
    ///
    /// Three things decide what is here.
    ///
    /// - **Model.** iPhone 13 leads because it is the single most numerous
    ///   iPhone in service. iPhone 11 is here because 414x896 is the most common
    ///   mobile screen in the world by a wide margin, and the old catalogue,
    ///   nine phones none of them older than three years, could not present it.
    /// - **System.** The versions are spread to match what iPhones are really
    ///   running: roughly a third on each of the two current releases, one in
    ///   eight still back on iOS 18.7, and a short tail on older 26 releases.
    ///   All of them send the same frozen system token regardless, which is
    ///   precisely what makes the crowd a crowd.
    /// - **Screen.** Real CSS dimensions and real sharpness, each belonging to
    ///   the model that claims it. Where two models share a screen they are
    ///   given different systems, so no two entries are the same machine twice.
    private static let iPhones: [BrowserDevice] = [
        iPhone(id: "iphone13", model: "iPhone 13", width: 390, height: 844, memory: 4, system: "iOS 26.6"),
        iPhone(id: "iphone15", model: "iPhone 15", width: 393, height: 852, system: "iOS 26.5"),
        iPhone(id: "iphone16Pro", model: "iPhone 16 Pro", width: 402, height: 874, system: "iOS 26.3"),
        iPhone(id: "safariIPhone", model: "iPhone 17 Pro", width: 402, height: 874, system: "iOS 26.6"),
        iPhone(id: "iphone14", model: "iPhone 14", width: 390, height: 844, system: "iOS 26.5"),
        // The most common mobile screen on Earth, and the only 2x one among the
        // large iPhones. Pairing 414x896 with 3x, as a single shared "iPhone"
        // identity would, describes the 11 Pro Max instead: a different phone,
        // in a different price bracket, bought by different people.
        iPhone(id: "iphone11", model: "iPhone 11", width: 414, height: 896, pixelRatio: 2, memory: 4, system: "iOS 26.5"),
        iPhone(id: "iphone16", model: "iPhone 16", width: 393, height: 852, system: "iOS 26.6"),
        iPhone(id: "iphone12", model: "iPhone 12", width: 390, height: 844, memory: 4, system: "iOS 18.7"),
        iPhone(id: "iphone17", model: "iPhone 17", width: 402, height: 874, system: "iOS 26.5"),
        iPhone(id: "iphone15ProMax", model: "iPhone 15 Pro Max", width: 430, height: 932, system: "iOS 26.5"),
        iPhone(id: "iphone13ProMax", model: "iPhone 13 Pro Max", width: 428, height: 926, system: "iOS 26.5"),
        iPhone(id: "iphone17ProMax", model: "iPhone 17 Pro Max", width: 440, height: 956, system: "iOS 26.6"),
        iPhone(id: "iphone16Plus", model: "iPhone 16 Plus", width: 430, height: 932, system: "iOS 26.6"),
        iPhone(id: "iphone11ProMax", model: "iPhone 11 Pro Max", width: 414, height: 896, memory: 4, system: "iOS 18.7"),
        iPhone(id: "iphone16e", model: "iPhone 16e", width: 390, height: 844, system: "iOS 26.2"),
        // The one modern iPhone with a small 2x screen.
        iPhone(id: "iphoneSE3", model: "iPhone SE (3rd gen)", width: 375, height: 667, pixelRatio: 2, memory: 4, system: "iOS 26.6"),
        iPhone(id: "iphone13Mini", model: "iPhone 13 mini", width: 375, height: 812, memory: 4, system: "iOS 26.5"),
    ]

    private static let iPads: [BrowserDevice] = [
        iPad(id: "safariIPad", model: "iPad Pro 11-inch", width: 834, height: 1194, realCores: 8, memory: 8),
        iPad(id: "ipadPro13", model: "iPad Pro 13-inch", width: 1024, height: 1366, realCores: 8, memory: 8),
        iPad(
            id: "ipadAir11", model: "iPad Air 11-inch", width: 820, height: 1180,
            realCores: 8, memory: 8, system: "iPadOS 26.5"
        ),
        iPad(
            id: "ipad11", model: "iPad (A16)", width: 820, height: 1180,
            realCores: 5, memory: 6, system: "iPadOS 26.5"
        ),
        iPad(id: "ipadMini7", model: "iPad mini (A17 Pro)", width: 744, height: 1133, realCores: 6, memory: 8),
    ]

    private static let macs: [BrowserDevice] = [
        mac(id: "macbookAir13", model: "MacBook Air 13-inch", form: .laptop, width: 1440, height: 900, cores: 8),
        mac(id: "safariMac", model: "MacBook Pro 14-inch", form: .laptop, width: 1512, height: 982, cores: 12),
        mac(id: "macbookPro16", model: "MacBook Pro 16-inch", form: .laptop, width: 1728, height: 1117, cores: 14),
        mac(id: "imac24", model: "iMac 24-inch", form: .desktop, width: 1920, height: 1080, cores: 10),
        mac(id: "macStudio", model: "Mac Studio \u{00B7} Studio Display", form: .desktop, width: 2560, height: 1440, cores: 14),
    ]

    private static let androidDevices: [BrowserDevice] = [
        android(
            id: "chromeAndroid", model: "Pixel 9 Pro", vendor: "Google", form: .phone, family: .chrome,
            androidVersion: "16", width: 448, height: 998, pixelRatio: 2.625, cores: 8,
            hintModel: "Pixel 9 Pro"
        ),
        android(
            id: "pixel9", model: "Pixel 9", vendor: "Google", form: .phone, family: .chrome,
            androidVersion: "16", width: 412, height: 915, pixelRatio: 2.625, cores: 8,
            hintModel: "Pixel 9"
        ),
        android(
            id: "pixel8a", model: "Pixel 8a", vendor: "Google", form: .phone, family: .chrome,
            androidVersion: "15", width: 412, height: 915, pixelRatio: 2.625, cores: 8,
            hintModel: "Pixel 8a"
        ),
        android(
            id: "galaxyS25Ultra", model: "Galaxy S25 Ultra", vendor: "Samsung", form: .phone, family: .chrome,
            androidVersion: "15", width: 384, height: 832, pixelRatio: 3.75, cores: 8,
            hintModel: "SM-S938B"
        ),
        android(
            id: "galaxyS24", model: "Galaxy S24", vendor: "Samsung", form: .phone, family: .chrome,
            androidVersion: "15", width: 360, height: 780, pixelRatio: 3, cores: 8,
            hintModel: "SM-S921B"
        ),
        android(
            id: "xiaomi14", model: "Xiaomi 14", vendor: "Xiaomi", form: .phone, family: .chrome,
            androidVersion: "15", width: 393, height: 873, pixelRatio: 3, cores: 8,
            hintModel: "23127PN0CG"
        ),
        android(
            id: "redmiNote13Pro", model: "Redmi Note 13 Pro", vendor: "Xiaomi", form: .phone, family: .chrome,
            androidVersion: "14", width: 393, height: 873, pixelRatio: 2.75, cores: 8,
            hintModel: "2312DRA50G"
        ),
        android(
            id: "oppoReno12", model: "OPPO Reno12", vendor: "OPPO", form: .phone, family: .chrome,
            androidVersion: "14", width: 360, height: 804, pixelRatio: 3, cores: 8,
            hintModel: "CPH2625"
        ),
        android(
            id: "oneplus12", model: "OnePlus 12", vendor: "OnePlus", form: .phone, family: .chrome,
            androidVersion: "15", width: 412, height: 919, pixelRatio: 3.5, cores: 8,
            hintModel: "CPH2581"
        ),
        android(
            id: "motoEdge50", model: "Motorola Edge 50", vendor: "Motorola", form: .phone, family: .chrome,
            androidVersion: "14", width: 384, height: 854, pixelRatio: 2.8125, cores: 8,
            hintModel: "motorola edge 50"
        ),
        android(
            id: "galaxyTabS10", model: "Galaxy Tab S10+", vendor: "Samsung", form: .tablet, family: .chrome,
            androidVersion: "15", width: 800, height: 1280, pixelRatio: 2.25, cores: 8,
            hintModel: "SM-X828B"
        ),
        android(
            id: "pixelTablet", model: "Pixel Tablet", vendor: "Google", form: .tablet, family: .chrome,
            androidVersion: "15", width: 1600, height: 1000, pixelRatio: 2, cores: 8,
            hintModel: "Pixel Tablet"
        ),
        // Samsung Internet puts its own token *before* Chrome.
        android(
            id: "samsungAndroid", model: "Galaxy S25", vendor: "Samsung", form: .phone, family: .samsung,
            androidVersion: "15", width: 360, height: 780, pixelRatio: 3, cores: 8,
            hintModel: "SM-S931B",
            leading: "SamsungBrowser/\(samsungVersion)",
            brandExtra: (name: "Samsung Internet", version: samsungVersion)
        ),
        // Edge and Opera append theirs *after* Safari.
        android(
            id: "edgeAndroid", model: "Galaxy S24 FE", vendor: "Samsung", form: .phone, family: .edge,
            androidVersion: "15", width: 384, height: 832, pixelRatio: 2.8125, cores: 8,
            hintModel: "SM-S721B",
            trailing: "EdgA/\(edgeFull)",
            brandExtra: (name: "Microsoft Edge", version: chromeMajor)
        ),
        android(
            id: "operaAndroid", model: "Pixel 8", vendor: "Google", form: .phone, family: .opera,
            androidVersion: "15", width: 412, height: 915, pixelRatio: 2.625, cores: 8,
            hintModel: "Pixel 8",
            trailing: "OPR/\(operaMobile)",
            brandExtra: (name: "Opera", version: "89")
        ),
        firefox(
            id: "firefoxAndroid", model: "Pixel 9", vendor: "Google", form: .phone,
            system: "Android 16", osToken: "Android 16; Mobile; rv:\(firefoxVersion)",
            width: 412, height: 915, pixelRatio: 2.625, cores: 8, platform: "Linux aarch64"
        ),
    ]

    private static let windowsDevices: [BrowserDevice] = [
        chromiumDesktop(
            id: "chromeWindows", model: "Windows laptop \u{00B7} 1920\u{00D7}1080", vendor: "PC", form: .laptop,
            family: .chrome, system: "Windows 11", platformHint: "Windows", platformVersion: "15.0.0",
            osToken: "Windows NT 10.0; Win64; x64", width: 1920, height: 1080, pixelRatio: 1,
            cores: 8, platform: "Win32"
        ),
        chromiumDesktop(
            id: "chromeWindowsLaptop", model: "Windows laptop \u{00B7} 1536\u{00D7}864", vendor: "PC", form: .laptop,
            family: .chrome, system: "Windows 11", platformHint: "Windows", platformVersion: "15.0.0",
            osToken: "Windows NT 10.0; Win64; x64", width: 1536, height: 864, pixelRatio: 1.25,
            cores: 8, platform: "Win32"
        ),
        chromiumDesktop(
            id: "chromeWindowsSmall", model: "Windows laptop \u{00B7} 1366\u{00D7}768", vendor: "PC", form: .laptop,
            family: .chrome, system: "Windows 10", platformHint: "Windows", platformVersion: "10.0.0",
            osToken: "Windows NT 10.0; Win64; x64", width: 1366, height: 768, pixelRatio: 1,
            cores: 4, platform: "Win32"
        ),
        chromiumDesktop(
            id: "chromeWindowsQHD", model: "Windows desktop \u{00B7} 2560\u{00D7}1440", vendor: "PC", form: .desktop,
            family: .chrome, system: "Windows 11", platformHint: "Windows", platformVersion: "15.0.0",
            osToken: "Windows NT 10.0; Win64; x64", width: 2560, height: 1440, pixelRatio: 1,
            cores: 16, platform: "Win32"
        ),
        chromiumDesktop(
            id: "chromeWindows4K", model: "Windows desktop \u{00B7} 3840\u{00D7}2160", vendor: "PC", form: .desktop,
            family: .chrome, system: "Windows 11", platformHint: "Windows", platformVersion: "15.0.0",
            osToken: "Windows NT 10.0; Win64; x64", width: 3840, height: 2160, pixelRatio: 1.5,
            cores: 16, platform: "Win32"
        ),
        chromiumDesktop(
            id: "edgeWindows", model: "Windows laptop \u{00B7} 1920\u{00D7}1080", vendor: "PC", form: .laptop,
            family: .edge, system: "Windows 11", platformHint: "Windows", platformVersion: "15.0.0",
            osToken: "Windows NT 10.0; Win64; x64", width: 1920, height: 1080, pixelRatio: 1,
            cores: 8, platform: "Win32",
            trailing: "Edg/\(edgeFull)",
            brandExtra: (name: "Microsoft Edge", version: chromeMajor)
        ),
        chromiumDesktop(
            id: "edgeWindowsDesktop", model: "Windows desktop \u{00B7} 2560\u{00D7}1440", vendor: "PC", form: .desktop,
            family: .edge, system: "Windows 11", platformHint: "Windows", platformVersion: "15.0.0",
            osToken: "Windows NT 10.0; Win64; x64", width: 2560, height: 1440, pixelRatio: 1,
            cores: 12, platform: "Win32",
            trailing: "Edg/\(edgeFull)",
            brandExtra: (name: "Microsoft Edge", version: chromeMajor)
        ),
        chromiumDesktop(
            id: "operaWindows", model: "Windows laptop \u{00B7} 1920\u{00D7}1080", vendor: "PC", form: .laptop,
            family: .opera, system: "Windows 11", platformHint: "Windows", platformVersion: "15.0.0",
            osToken: "Windows NT 10.0; Win64; x64", width: 1920, height: 1080, pixelRatio: 1,
            cores: 8, platform: "Win32",
            trailing: "OPR/\(operaDesktop)",
            brandExtra: (name: "Opera", version: "137")
        ),
        firefox(
            id: "firefoxWindows", model: "Windows laptop \u{00B7} 1920\u{00D7}1080", vendor: "PC", form: .laptop,
            system: "Windows 11", osToken: "Windows NT 10.0; Win64; x64",
            width: 1920, height: 1080, pixelRatio: 1, cores: 8, platform: "Win32"
        ),
        firefox(
            id: "firefoxWindowsDesktop", model: "Windows desktop \u{00B7} 2560\u{00D7}1440", vendor: "PC", form: .desktop,
            system: "Windows 11", osToken: "Windows NT 10.0; Win64; x64",
            width: 2560, height: 1440, pixelRatio: 1, cores: 12, platform: "Win32"
        ),
    ]

    private static let otherDesktopDevices: [BrowserDevice] = [
        chromiumDesktop(
            id: "chromeLinux", model: "Linux desktop \u{00B7} 1920\u{00D7}1080", vendor: "PC", form: .desktop,
            family: .chrome, system: "Ubuntu 24.04", platformHint: "Linux", platformVersion: "6.8.0",
            osToken: "X11; Linux x86_64", width: 1920, height: 1080, pixelRatio: 1,
            cores: 8, platform: "Linux x86_64"
        ),
        firefox(
            id: "firefoxLinux", model: "Linux desktop \u{00B7} 1920\u{00D7}1080", vendor: "PC", form: .desktop,
            system: "Ubuntu 24.04", osToken: "X11; Linux x86_64",
            width: 1920, height: 1080, pixelRatio: 1, cores: 8, platform: "Linux x86_64"
        ),
        chromiumDesktop(
            id: "chromeMac", model: "MacBook Pro 14-inch", vendor: "Apple", form: .laptop,
            family: .chrome, system: "macOS \(safariVersion)", platformHint: "macOS", platformVersion: "26.6.0",
            osToken: "Macintosh; Intel Mac OS X 10_15_7", width: 1512, height: 982, pixelRatio: 2,
            cores: 12, platform: "MacIntel"
        ),
        chromiumDesktop(
            id: "edgeMac", model: "MacBook Air 13-inch", vendor: "Apple", form: .laptop,
            family: .edge, system: "macOS \(safariVersion)", platformHint: "macOS", platformVersion: "26.6.0",
            osToken: "Macintosh; Intel Mac OS X 10_15_7", width: 1440, height: 900, pixelRatio: 2,
            cores: 8, platform: "MacIntel",
            trailing: "Edg/\(edgeFull)",
            brandExtra: (name: "Microsoft Edge", version: chromeMajor)
        ),
        firefox(
            id: "firefoxMac", model: "MacBook Pro 16-inch", vendor: "Apple", form: .laptop,
            system: "macOS \(safariVersion)", osToken: "Macintosh; Intel Mac OS X 10.15",
            width: 1728, height: 1117, pixelRatio: 2, cores: 14, platform: "MacIntel"
        ),
        // Chrome on iOS is WebKit underneath, by Apple's rule. The one non-Safari
        // identity that is true all the way down, because the real thing has the
        // same engine this app draws with.
        //
        // It is also the one iPhone header here that still names the real
        // system. Apple froze Safari's token, not the one Chrome writes for
        // itself, so this entry says 26_6_0 where every Safari entry says 18_7,
        // and giving them a matching token would misdescribe both.
        BrowserDevice(
            id: "chromeIPhone",
            model: "iPhone 15",
            vendor: "Apple",
            form: .phone,
            family: .chrome,
            system: "iOS 26.6",
            browserVersion: chromeIOSFull,
            userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS \(appleSystemToken(of: "iOS 26.6")) like Mac OS X) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/\(chromeIOSFull) Mobile/15E148 Safari/604.1",
            screen: BrowserScreen(width: 393, height: 852, pixelRatio: 3),
            maxTouchPoints: 5,
            cores: webKitHandheldCores(realCores: 6),
            memoryGB: 8,
            platform: "iPhone",
            vendorString: "Apple Computer, Inc.",
            // Chrome on iOS sends no client hints \u2014 it is not Chromium there.
            hints: nil,
            engineTruth: .native
        ),
    ]

    // MARK: - Lookup

    /// Looked up by the id stored in settings.
    static func device(id: String) -> BrowserDevice? { lookup[id] }

    private static let lookup: [String: BrowserDevice] = Dictionary(
        all.map { ($0.id, $0) },
        uniquingKeysWith: { first, _ in first }
    )

    /// The devices in one family, for the picker's sections.
    static func devices(in family: BrowserUserAgentFamily) -> [BrowserDevice] {
        all.filter { $0.family == family }
    }

    /// The first device, used whenever a stored id no longer resolves.
    static var fallback: BrowserDevice { all[0] }

    // MARK: - Kept honest

    /// Every way a catalogue entry can contradict itself.
    ///
    /// Checked by a test rather than trusted, because the entire value of the
    /// catalogue is that its signals agree. A device whose screen does not match
    /// its sharpness, or whose browser does not match the system it claims, is
    /// worse than no disguise at all \u2014 it is a combination nothing else in the
    /// world has, which is a fingerprint rather than a crowd.
    static func inconsistencies(in device: BrowserDevice) -> [String] {
        var problems: [String] = []

        if !device.userAgent.hasPrefix("Mozilla/5.0") {
            problems.append("the header is not a browser header")
        }
        if device.model.isEmpty || device.system.isEmpty {
            problems.append("the device is not fully described")
        }
        if device.screen.width < 320 || device.screen.height < 320 {
            problems.append("the screen is smaller than any real device")
        }
        if device.screen.pixelRatio < 1 || device.screen.pixelRatio > 4 {
            problems.append("the pixel ratio is outside what hardware ships")
        }
        if device.form.isTouch != (device.maxTouchPoints > 0) {
            problems.append("touch points disagree with the device's shape")
        }
        if device.cores < 1 || device.cores > 32 {
            problems.append("the core count is not a real one")
        }
        // Chromium clamps reported memory at 8 GB whatever the machine has.
        if device.memoryGB < 0.25 || device.memoryGB > 8 {
            problems.append("reported memory is outside the range browsers report")
        }
        if device.form == .phone, device.screen.width > device.screen.height {
            problems.append("a phone screen is described in landscape")
        }
        if device.form.prefersDesktopSite, device.screen.width < 1024 {
            problems.append("a desktop claims a screen narrower than any desktop")
        }
        if device.hints != nil, device.family == .safari || device.family == .firefox {
            problems.append("client hints sent by a browser family that sends none")
        }
        if let hints = device.hints, hints.isMobile != (device.form == .phone) {
            problems.append("the mobile hint disagrees with the device's shape")
        }
        if device.system.hasPrefix("Android") {
            if !device.userAgent.contains("Android 10; K"), device.family != .firefox {
                problems.append("a Chromium Android header must use the reduced form every real one sends")
            }
            if device.family != .firefox, device.hints == nil {
                problems.append("a Chromium browser on Android is missing its client hints")
            }
        }
        if device.system.hasPrefix("iOS") || device.system.hasPrefix("iPadOS") {
            if device.hints != nil {
                problems.append("an Apple handheld cannot send client hints")
            }
            if device.engineTruth != .native {
                problems.append("an Apple handheld is always real WebKit")
            }
            if !device.userAgent.contains("AppleWebKit/605.1.15") {
                problems.append("an Apple handheld always renders with its own WebKit build")
            }
            // WebKit answers with 4 or 8 and nothing in between, so any other
            // number describes a machine that does not exist.
            if device.cores != 4, device.cores != 8 {
                problems.append("an Apple handheld reports 4 or 8 processors, never \(device.cores)")
            }
            let carriesFrozenToken = device.userAgent.contains("OS \(frozenAppleSystemToken) like Mac OS X")
            if device.family == .safari {
                if !carriesFrozenToken {
                    problems.append("Safari on an Apple handheld sends the frozen \(frozenAppleSystemToken) system token")
                }
                if !device.userAgent.contains("Version/\(device.browserVersion) ") {
                    problems.append("the header does not name the Safari version the device claims")
                }
                if device.browserVersion != systemVersion(of: device.system) {
                    problems.append("on an Apple handheld Safari's version is the system's version")
                }
                if !device.userAgent.hasSuffix("Safari/604.1") {
                    problems.append("an Apple handheld closes its header with Safari/604.1")
                }
            } else {
                // Only Safari's token was frozen. Everything else on iOS still
                // reports the system it is really running.
                if carriesFrozenToken {
                    problems.append("only Safari freezes the system token; other browsers send the real one")
                }
                if !device.userAgent.contains(appleSystemToken(of: device.system)) {
                    problems.append("the header's system version disagrees with the device's")
                }
                if device.userAgent.contains("Version/") {
                    problems.append("Chrome on iOS replaces the Version token rather than adding to it")
                }
            }
        }
        if device.family == .safari, device.engineTruth != .native {
            problems.append("Safari is this app's own engine and is always native")
        }
        if device.family == .firefox, !device.userAgent.contains("Firefox/") {
            problems.append("a Firefox identity does not name Firefox")
        }
        if device.family == .edge, !device.userAgent.contains("Edg") {
            problems.append("an Edge identity does not name Edge")
        }
        if device.family == .opera, !device.userAgent.contains("OPR/") {
            problems.append("an Opera identity does not name Opera")
        }
        if device.family == .samsung, !device.userAgent.contains("SamsungBrowser/") {
            problems.append("a Samsung Internet identity does not name it")
        }
        // Edge and Opera append their token after Safari's; Samsung puts its own
        // before Chrome's. A header with them in the wrong order is a string no
        // real browser has ever sent.
        if device.family == .edge || device.family == .opera,
           let safari = device.userAgent.range(of: "Safari/"),
           let brand = device.userAgent.range(of: device.family == .edge ? "Edg" : "OPR/"),
           brand.lowerBound < safari.lowerBound {
            problems.append("the browser token sits before Safari's, which no real build does")
        }
        return problems
    }
}
