import Testing
import Foundation
@testable import PPSRVINCheckV2

/// The shared container, and the things that silently stop working without it.
///
/// This is the failure the app has already had once: the identifier in the
/// entitlements drifted from the one in code, every cross-process channel started
/// resolving to nothing, and nothing crashed. The widget showed an empty state, the
/// notch pills fell back to defaults, and the app looked fine. These tests exist so
/// that break is loud the next time.
struct AppGroupTests {
    /// The single most valuable assertion in the suite.
    ///
    /// `containerURL` is the only API that actually consults the entitlement — a
    /// `UserDefaults(suiteName:)` for a group the app has no right to still hands
    /// back an object, it just never persists anything. So this catches a missing or
    /// misspelled entitlement, which reading defaults would not.
    @Test func theSharedContainerIsReachable() {
        #expect(
            AppGroup.containerURL != nil,
            "The app group entitlement is missing or does not match AppGroup.identifier"
        )
    }

    @Test func sharedDefaultsCanBeOpened() {
        #expect(AppGroup.defaults != nil)
    }

    /// Everything that talks across processes must be pointed at the same container.
    @Test func everyCrossProcessStoreUsesTheOneIdentifier() {
        #expect(NotchPreferencesStore.suiteName == AppGroup.identifier)
        #expect(LastRunStore.appGroupID == AppGroup.identifier)
    }

    /// A value written through the shared defaults survives being read back.
    ///
    /// Weak on its own, but it is the round trip the widget depends on, and it fails
    /// outright if the suite is unusable rather than merely empty.
    @Test func sharedDefaultsRoundTripAValue() throws {
        let defaults = try #require(AppGroup.defaults)
        let key = "app_group_round_trip_test"
        defaults.set(4242, forKey: key)
        #expect(defaults.integer(forKey: key) == 4242)
        defaults.removeObject(forKey: key)
    }
}

/// The background wake-up identifier, which has to agree in two unrelated places.
struct BackgroundRefreshTests {
    /// Scheduling an identifier the plist does not declare fails silently: the
    /// request is rejected and the app simply never wakes again. Nothing in the
    /// build catches it, so it is caught here.
    @Test func theRefreshIdentifierIsDeclaredInTheBundle() throws {
        let declared = Bundle.main.object(
            forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers"
        ) as? [String]

        let identifiers = try #require(
            declared,
            "BGTaskSchedulerPermittedIdentifiers is missing from the app's Info.plist"
        )
        #expect(
            identifiers.contains(AppDelegate.refreshTaskIdentifier),
            "AppDelegate schedules \(AppDelegate.refreshTaskIdentifier), which the bundle does not permit"
        )
    }
}
