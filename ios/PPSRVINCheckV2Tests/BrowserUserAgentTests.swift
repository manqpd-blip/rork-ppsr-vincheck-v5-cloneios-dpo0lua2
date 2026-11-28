import Foundation
import Testing
@testable import PPSRVINCheckV2

/// The catalogue's one promise: every signal a device sends agrees with every
/// other one it sends.
///
/// Worth testing hard rather than trusting, because a device that contradicts
/// itself is worse than no disguise at all — a 402-pixel touchscreen claiming to
/// be a Windows desktop is a combination nothing in the world has, which is a
/// fingerprint rather than a crowd.
struct BrowserDeviceCatalogueTests {
    @Test func everyDeviceIsInternallyConsistent() {
        for device in BrowserDeviceCatalogue.all {
            let problems = BrowserDeviceCatalogue.inconsistencies(in: device)
            #expect(problems.isEmpty, "\(device.id): \(problems.joined(separator: "; "))")
        }
    }

    @Test func theCatalogueCoversEveryPlatform() {
        let systems = BrowserDeviceCatalogue.all.map(\.system)
        #expect(systems.contains { $0.hasPrefix("iOS") })
        #expect(systems.contains { $0.hasPrefix("iPadOS") })
        #expect(systems.contains { $0.hasPrefix("macOS") })
        #expect(systems.contains { $0.hasPrefix("Android") })
        #expect(systems.contains { $0.hasPrefix("Windows") })
        #expect(systems.contains { $0.hasPrefix("Ubuntu") })
    }

    @Test func everyFormIsRepresented() {
        let forms = Set(BrowserDeviceCatalogue.all.map(\.form))
        #expect(forms == Set(BrowserDeviceForm.allCases))
    }

    @Test func idsAreUnique() {
        let ids = BrowserDeviceCatalogue.all.map(\.id)
        #expect(Set(ids).count == ids.count, "two devices share an id")
    }

    /// No two entries may be the same device wearing two names: an identical
    /// header *and* an identical screen is one device listed twice, which wastes
    /// a rotation slot on a repeat.
    @Test func noTwoDevicesAreTheSameMachine() {
        var seen: Set<String> = []
        for device in BrowserDeviceCatalogue.all {
            let signature = "\(device.userAgent)|\(device.screen.label)|\(device.cores)"
            #expect(seen.insert(signature).inserted, "\(device.id) duplicates another entry exactly")
        }
    }

    // MARK: - Where the model name belongs

    /// The inversion worth stating: real Chromium builds on Android send no
    /// model at all. Writing one in would be the giveaway.
    @Test func androidHeadersUseTheReducedFormAndNameNoModel() {
        let android = BrowserDeviceCatalogue.all.filter {
            $0.system.hasPrefix("Android") && $0.family != .firefox
        }
        #expect(!android.isEmpty)
        for device in android {
            #expect(device.userAgent.contains("Android 10; K"))
            #expect(!device.userAgent.contains(device.model), "\(device.id) leaked its model into the header")
        }
    }

    /// The model travels in the hints instead, which is where a real one puts it.
    @Test func theModelTravelsInTheClientHints() {
        let pixel = BrowserDeviceCatalogue.device(id: "chromeAndroid")
        #expect(pixel?.hints?.model == "\"Pixel 9 Pro\"")
        #expect(pixel?.hints?.isMobile == true)
    }

    @Test func appleHandheldsNameNoModelEither() {
        let iphone = BrowserDeviceCatalogue.device(id: "safariIPhone")
        #expect(iphone?.userAgent.contains("iPhone; CPU iPhone OS") == true)
        #expect(iphone?.userAgent.contains("17 Pro") == false)
    }

    // MARK: - The iPhone crowd

    private var iPhones: [BrowserDevice] {
        BrowserDeviceCatalogue.all.filter { $0.form == .phone && $0.platform == "iPhone" }
    }

    private var safariIPhones: [BrowserDevice] {
        iPhones.filter { $0.family == .safari }
    }

    /// The correction that mattered most. Since iOS 26 Safari stopped reporting
    /// the system it runs on: every iPhone alive now says `18_7` whatever it is
    /// really on. The old catalogue said `26_0`, a string no iPhone has sent
    /// since 2025, which named the sender as an imitation on the first header.
    @Test func everyIPhoneSendsTheFrozenSystemToken() {
        #expect(safariIPhones.count > 12, "a crowd, not a handful")
        for device in safariIPhones {
            #expect(
                device.userAgent.contains("CPU iPhone OS 18_7 like Mac OS X"),
                "\(device.id) names a system Safari no longer reports"
            )
        }
    }

    /// The freeze is what makes the crowd a crowd: an iPhone on last year's
    /// release and one on this morning's are one word apart in the header.
    @Test func theFrozenTokenIsTheSameOnEveryAppleHandheld() {
        let handhelds = BrowserDeviceCatalogue.all.filter {
            $0.family == .safari && ($0.system.hasPrefix("iOS") || $0.system.hasPrefix("iPadOS"))
        }
        let tokens = Set(handhelds.map { device -> String in
            guard let range = device.userAgent.range(of: "OS [0-9_]+ like Mac OS X", options: .regularExpression) else {
                return device.id
            }
            return String(device.userAgent[range])
        })
        #expect(tokens == ["OS 18_7 like Mac OS X"])
    }

    /// WebKit answers this with 4 or 8 and nothing else, to blunt exactly this
    /// kind of profiling. Every iPhone reports 4, so the old catalogue's 6 was a
    /// number no iPhone has ever returned.
    @Test func everyIPhoneReportsTheFourProcessorsWebKitAllows() {
        for device in iPhones {
            #expect(device.cores == 4, "\(device.id) claims \(device.cores) processors")
        }
        for device in BrowserDeviceCatalogue.all where device.platform == "iPad" {
            #expect(device.cores == 4 || device.cores == 8, "\(device.id)")
        }
    }

    /// On an Apple handheld these are one number, not two that happen to agree.
    @Test func safarisVersionIsTheSystemsVersionOnAHandheld() {
        for device in safariIPhones {
            let version = BrowserDeviceCatalogue.systemVersion(of: device.system)
            #expect(device.browserVersion == version, "\(device.id)")
            #expect(device.userAgent.contains("Version/\(version) Mobile/15E148 Safari/604.1"), "\(device.id)")
        }
    }

    /// Apple froze Safari's token, not the one Chrome writes for itself. Giving
    /// them a matching token would misdescribe both browsers.
    @Test func chromeOnIPhoneStillNamesTheRealSystem() throws {
        let chrome = try #require(BrowserDeviceCatalogue.device(id: "chromeIPhone"))
        #expect(chrome.userAgent.contains("CPU iPhone OS 26_6_0 like Mac OS X"))
        #expect(!chrome.userAgent.contains("18_7"))
        // Chrome replaces Safari's Version token rather than adding to it.
        #expect(!chrome.userAgent.contains("Version/"))
        #expect(chrome.userAgent.contains("CriOS/"))
        // Chrome on iOS was never part of Chromium's version reduction.
        #expect(!chrome.userAgent.contains("CriOS/151.0.0.0"))
    }

    /// A catalogue of flagships is a catalogue of rare devices. These are the
    /// screens most of the world is actually holding, and 414x896 is the single
    /// most common one on Earth: the old catalogue could not present it at all.
    @Test func theIPhonesCoverTheScreensTheWorldActuallyUses() {
        let screens = Set(safariIPhones.map(\.screen.label))
        for expected in [
            "414\u{00D7}896 @2x",
            "390\u{00D7}844 @3x",
            "393\u{00D7}852 @3x",
            "402\u{00D7}874 @3x",
            "430\u{00D7}932 @3x",
            "428\u{00D7}926 @3x",
        ] {
            #expect(screens.contains(expected), "no iPhone offers \(expected)")
        }
    }

    /// Rotation walks the catalogue from the top, so the order is a weighting.
    /// The commonest iPhone in service is the one a short session should claim.
    @Test func theCommonestIPhoneComesFirst() {
        #expect(BrowserDeviceCatalogue.all.first?.id == "iphone13")
        #expect(BrowserDeviceCatalogue.fallback.model == "iPhone 13")
    }

    /// A catalogue where every phone runs the newest release is its own tell:
    /// about one iPhone in eight has not updated.
    @Test func theIPhonesAreSpreadAcrossTheSystemsPeopleAreReallyOn() {
        let systems = Set(safariIPhones.map(\.system))
        #expect(systems.contains("iOS 26.6"))
        #expect(systems.contains("iOS 26.5"))
        #expect(systems.contains("iOS 18.7"), "nobody would still be on 18.7?")
        #expect(systems.count >= 4, "one release for every phone is a fingerprint")
    }

    /// The screen is where the model identifies itself, so two phones sharing
    /// one must differ somewhere a page can read, or they are one entry twice.
    @Test func iPhonesSharingAScreenDifferInTheirHeaders() {
        var seen: Set<String> = []
        for device in safariIPhones {
            #expect(
                seen.insert("\(device.screen.label)|\(device.userAgent)").inserted,
                "\(device.id) is indistinguishable from an earlier entry"
            )
        }
    }

    @Test func theScriptGivesAnIPhoneItsClampedProcessorsAndNoMemory() throws {
        let device = try #require(BrowserDeviceCatalogue.device(id: "iphone11"))
        let script = try #require(BrowserDeviceScript.source(for: device))
        #expect(script.contains("'hardwareConcurrency', 4"))
        // Safari does not implement deviceMemory. Inventing one answers a
        // question the real browser refuses, which is louder than silence.
        #expect(script.contains("'deviceMemory', undefined"))
        #expect(script.contains("'width', 414"))
        #expect(script.contains("'devicePixelRatio', 2.0"))
        #expect(script.contains("'platform', \"iPhone\""))
        #expect(script.contains("'maxTouchPoints', 5"))
    }

    // MARK: - Header shapes

    @Test func chromeOnWindowsLooksLikeDesktopChrome() {
        let device = BrowserDeviceCatalogue.device(id: "chromeWindows")
        #expect(device?.userAgent.contains("Windows NT") == true)
        #expect(device?.userAgent.contains("Chrome/") == true)
        #expect(device?.form.prefersDesktopSite == true)
    }

    @Test func safariOnMacNeverNamesChrome() {
        let device = BrowserDeviceCatalogue.device(id: "safariMac")
        #expect(device?.userAgent.contains("Macintosh") == true)
        #expect(device?.userAgent.contains("Version/") == true)
        #expect(device?.userAgent.contains("Chrome/") == false)
    }

    /// Token order is not cosmetic. Edge and Opera append theirs after Safari's;
    /// Samsung puts its own before Chrome's. Any other order is a string no real
    /// browser has ever sent.
    @Test func brandTokensSitWhereRealBuildsPutThem() throws {
        let edge = try #require(BrowserDeviceCatalogue.device(id: "edgeWindows"))
        let edgeSafari = try #require(edge.userAgent.range(of: "Safari/"))
        let edgeToken = try #require(edge.userAgent.range(of: "Edg/"))
        #expect(edgeSafari.lowerBound < edgeToken.lowerBound)

        let opera = try #require(BrowserDeviceCatalogue.device(id: "operaWindows"))
        let operaSafari = try #require(opera.userAgent.range(of: "Safari/"))
        let operaToken = try #require(opera.userAgent.range(of: "OPR/"))
        #expect(operaSafari.lowerBound < operaToken.lowerBound)

        let samsung = try #require(BrowserDeviceCatalogue.device(id: "samsungAndroid"))
        let samsungToken = try #require(samsung.userAgent.range(of: "SamsungBrowser/"))
        let samsungChrome = try #require(samsung.userAgent.range(of: "Chrome/"))
        #expect(samsungToken.lowerBound < samsungChrome.lowerBound)
    }

    @Test func everyHeaderIsAPlausibleBrowserHeader() {
        for device in BrowserDeviceCatalogue.all {
            #expect(device.userAgent.hasPrefix("Mozilla/5.0"), "\(device.id)")
            #expect(device.userAgent.count > 40, "\(device.id)")
        }
    }

    // MARK: - Client hints

    @Test func onlyChromiumFamiliesCarryClientHints() {
        for device in BrowserDeviceCatalogue.all {
            switch device.family {
            case .safari, .firefox:
                #expect(device.hints == nil, "\(device.id) invented hints its browser never sends")
            default:
                // Chrome on iOS is WebKit and sends none either.
                if device.system.hasPrefix("iOS") { continue }
                #expect(device.hints != nil, "\(device.id) is missing its hints")
            }
        }
    }

    @Test func requestHeadersAreOnlyBuiltForBrowsersThatSendThem() {
        let chrome = BrowserDeviceCatalogue.device(id: "chromeWindows")
        let headers = BrowserDeviceScript.requestHeaders(for: chrome)
        #expect(headers["Sec-CH-UA-Mobile"] == "?0")
        #expect(headers["Sec-CH-UA-Platform"] == "\"Windows\"")

        let safari = BrowserDeviceCatalogue.device(id: "safariMac")
        #expect(BrowserDeviceScript.requestHeaders(for: safari).isEmpty)
        #expect(BrowserDeviceScript.requestHeaders(for: nil).isEmpty)
    }

    @Test func theBrandArrayMatchesTheHeaderItIsBuiltFrom() {
        let literal = BrowserDeviceScript.brandArrayLiteral(
            "\"Not;A=Brand\";v=\"99\", \"Google Chrome\";v=\"151\", \"Chromium\";v=\"151\""
        )
        #expect(literal.contains("{ brand: \"Google Chrome\", version: \"151\" }"))
        #expect(literal.contains("{ brand: \"Chromium\", version: \"151\" }"))
    }

    // MARK: - The script

    @Test func thisDevicesOwnIdentityInjectsNothing() {
        #expect(BrowserDeviceScript.source(for: nil) == nil)
    }

    @Test func theScriptCarriesEverySignalTheDeviceClaims() throws {
        let device = try #require(BrowserDeviceCatalogue.device(id: "chromeWindows"))
        let script = try #require(BrowserDeviceScript.source(for: device))

        #expect(script.contains("'platform', \"Win32\""))
        #expect(script.contains("'hardwareConcurrency', 8"))
        #expect(script.contains("'width', 1920"))
        #expect(script.contains("'devicePixelRatio', 1.0"))
        #expect(script.contains("'maxTouchPoints', 0"))
        // A desktop with touch constructors is one of the oldest tells there is.
        #expect(script.contains("delete window.ontouchstart"))
    }

    @Test func aHandheldKeepsWebKitsOwnTouchSupport() throws {
        let device = try #require(BrowserDeviceCatalogue.device(id: "safariIPhone"))
        let script = try #require(BrowserDeviceScript.source(for: device))
        #expect(!script.contains("delete window.ontouchstart"))
        #expect(script.contains("'maxTouchPoints', 5"))
        // Safari exposes no client hints, so the property is removed rather than
        // filled in — answering a Chromium-only question is louder than silence.
        #expect(script.contains("delete navigator.userAgentData"))
    }

    /// A string that could close its own literal would break every override
    /// after it, leaving a half-applied device.
    @Test func stringsAreEscapedSoTheScriptCannotBeBroken() {
        #expect(BrowserDeviceScript.quoted("a\"b") == "\"a\\\"b\"")
        #expect(BrowserDeviceScript.quoted("a\\b") == "\"a\\\\b\"")
        #expect(BrowserDeviceScript.quoted("a\nb") == "\"a\\nb\"")
        #expect(BrowserDeviceScript.unquote("\"Windows\"") == "Windows")
        #expect(BrowserDeviceScript.unquote("") == "")
    }

    // MARK: - Layout

    /// A desktop identity that renders a phone-width page is a desktop in name
    /// only: the site serves its narrow layout and the screenshot shows a phone.
    @Test func aDesktopIdentityIsLaidOutAtTheWidthItClaims() throws {
        let device = try #require(BrowserDeviceCatalogue.device(id: "chromeWindows"))
        let size = BrowserSessionConfigurator.laneSize(
            for: BrowserIdentityAssignment(device: device),
            window: CGSize(width: 402, height: 874)
        )
        #expect(size.width == 1920)
    }

    @Test func aHandheldIdentityKeepsTheWindowsOwnSize() throws {
        let device = try #require(BrowserDeviceCatalogue.device(id: "chromeAndroid"))
        let window = CGSize(width: 402, height: 874)
        let size = BrowserSessionConfigurator.laneSize(
            for: BrowserIdentityAssignment(device: device),
            window: window
        )
        #expect(size == window)

        let own = BrowserSessionConfigurator.laneSize(
            for: BrowserIdentityAssignment(selection: .thisDevice),
            window: window
        )
        #expect(own == window)
    }
}

// MARK: - Selections

struct BrowserIdentitySelectionTests {
    /// The promise made to anyone who has already chosen: whatever you picked
    /// under the header-only design still resolves to a device.
    @Test func idsFromTheHeaderOnlyDesignStillResolve() {
        for stored in ["chromeAndroid", "chromeWindows", "firefoxWindows", "safariIPhone", "safariIPad", "safariMac", "edgeMac", "operaWindows", "samsungAndroid", "chromeIPhone", "chromeLinux", "firefoxMac", "firefoxLinux", "firefoxAndroid", "edgeWindows", "edgeAndroid", "operaAndroid", "chromeMac"] {
            let selection = BrowserIdentitySelection(stored: stored)
            #expect(selection == .catalogue(stored), "\(stored) no longer resolves")
            #expect(selection.device != nil)
        }
    }

    @Test func theTwoNonDeviceChoicesRoundTrip() {
        #expect(BrowserIdentitySelection(stored: "device") == .thisDevice)
        #expect(BrowserIdentitySelection(stored: "custom") == .custom)
        #expect(BrowserIdentitySelection(stored: nil) == .thisDevice)
        #expect(BrowserIdentitySelection(stored: "") == .thisDevice)
        #expect(BrowserIdentitySelection.thisDevice.storedValue == "device")
        #expect(BrowserIdentitySelection.custom.storedValue == "custom")
    }

    /// An id that no longer exists must land somewhere real rather than leaving
    /// the app claiming a device it cannot describe.
    @Test func anUnknownIdFallsBackToThisDevice() {
        #expect(BrowserIdentitySelection(stored: "somethingRetired") == .thisDevice)
    }

    @Test func onlyCatalogueDevicesRotate() {
        #expect(!BrowserIdentitySelection.thisDevice.isRotatable)
        #expect(!BrowserIdentitySelection.custom.isRotatable)
        #expect(BrowserIdentitySelection.catalogue("safariMac").isRotatable)
    }

    // MARK: Assignment

    @Test func anAssignmentCarriesItsDevicesHeaderAndShape() throws {
        let device = try #require(BrowserDeviceCatalogue.device(id: "edgeMac"))
        let assignment = BrowserIdentityAssignment(device: device)
        #expect(assignment.userAgent == device.userAgent)
        #expect(assignment.label == device.displayName)
        #expect(assignment.prefersDesktopSite)
        #expect(assignment.deviceScript != nil)
    }

    @Test func anEmptyCustomStringFallsBackToTheDeviceIdentity() {
        let assignment = BrowserIdentityAssignment(selection: .custom, customString: "   ")
        #expect(assignment.userAgent == nil)
        #expect(assignment.label == "This iPhone")
        // Nothing is invented to match a header that says nothing.
        #expect(assignment.deviceScript == nil)
        #expect(!assignment.prefersDesktopSite)
    }

    @Test func aFilledCustomStringIsSentAsGiven() {
        let assignment = BrowserIdentityAssignment(selection: .custom, customString: " MyAgent/1.0 ")
        #expect(assignment.userAgent == "MyAgent/1.0")
        #expect(assignment.label == "Custom")
    }

    @Test func thisDeviceOverridesNothingAtAll() {
        let assignment = BrowserIdentityAssignment(selection: .thisDevice)
        #expect(assignment.userAgent == nil)
        #expect(assignment.deviceScript == nil)
        #expect(assignment.layoutWidth == nil)
    }
}

// MARK: - Rotation

struct BrowserIdentityRotationTests {
    @Test func theRotationPoolIsTheWholeCatalogue() {
        #expect(BrowserIdentityRotation.pool.count == BrowserDeviceCatalogue.all.count)
        #expect(BrowserIdentityRotation.pool.count > 30, "the catalogue should be a crowd, not a handful")
    }

    @Test func rotationUsesEveryDeviceOnceBeforeRepeating() {
        let pool = BrowserIdentityRotation.pool
        var used: [String] = []
        var last: String?
        var start = pool[0]

        for _ in pool {
            let next = BrowserIdentityRotation.next(after: last, startingAt: start)
            used.append(next)
            last = next
            start = BrowserIdentityRotation.advance(after: next)
        }

        #expect(used.count == pool.count)
        #expect(Set(used) == Set(pool), "a full lap should use every device once")
    }

    @Test func rotationNeverSendsTheSameDeviceTwiceInARow() {
        for id in BrowserIdentityRotation.pool {
            #expect(BrowserIdentityRotation.next(after: id, startingAt: id) != id, "\(id) followed itself")
        }
    }

    @Test func rotationWrapsAtTheEndOfThePool() {
        let pool = BrowserIdentityRotation.pool
        #expect(BrowserIdentityRotation.advance(after: pool[pool.count - 1]) == pool[0])
    }

    @Test func aStartingPointOutsideThePoolFallsBackToTheFirstDevice() {
        let first = BrowserIdentityRotation.pool[0]
        #expect(BrowserIdentityRotation.next(after: nil, startingAt: nil) == first)
        #expect(BrowserIdentityRotation.next(after: nil, startingAt: "retired") == first)
        #expect(BrowserIdentityRotation.advance(after: "retired") == first)
    }

    @Test func aChosenStartingPointIsHonouredWhenItIsNotTheLastUsed() {
        #expect(BrowserIdentityRotation.next(after: "safariIPhone", startingAt: "operaWindows") == "operaWindows")
    }
}

// MARK: - The connection probe

struct ConnectionProbeIdentityTests {
    /// It used to announce a hardcoded iPhone on iOS 18, matching neither the
    /// device a report was about to claim nor this phone — three machines from
    /// one connection within a few seconds.
    @Test func theProbeClaimsToBeNoBrowserAtAll() {
        let probe = ConnectionDiagnosticService.probeUserAgent
        #expect(!probe.contains("Mozilla"))
        #expect(!probe.contains("iPhone"))
        #expect(!probe.contains("Safari"))
        #expect(probe.contains("Diagnostics"))
    }
}
