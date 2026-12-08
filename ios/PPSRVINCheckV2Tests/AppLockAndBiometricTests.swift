import Testing
import LocalAuthentication
@testable import PPSRVINCheckV2

/// Cover-lock + biometric plumbing that must stay honest without a device.
struct AppLockAndBiometricTests {
    @Test func biometricUnlockReportsPolicyAvailabilityWithoutCrashing() {
        // Simulator / CI may or may not have a passcode; either answer is fine
        // as long as the call does not throw or hang.
        let available = BiometricUnlock.canAuthenticate
        #expect(available == true || available == false)
        // Touching biometryType must also be safe when biometrics are absent.
        _ = BiometricUnlock.biometryType
    }

    @Test func appContainerReplaceAutomationInstallsFreshInstance() {
        // Isolated container so parallel tests are not left on a wiped shared graph.
        let container = AppContainer()
        let first = container.automation
        container.replaceAutomation()
        #expect(first !== container.automation)
    }

    @Test func presentSetsFlagAndRouterTogether() {
        let vm = AutomationViewModel()
        vm.present(.batchResult)
        #expect(vm.showBatchResultSheet)
        #expect(vm.moneyCoordinator.showBatchResult)
        #expect(vm.presentationRouter.active == .batchResult)

        vm.openOneTapList()
        #expect(vm.showOneTapList)
        #expect(!vm.showBatchResultSheet)
        #expect(!vm.moneyCoordinator.showBatchResult)
        #expect(vm.presentationRouter.active == .oneTapList)
    }

    #if DEBUG
    @Test func debugPhraseStillMatchesForSimulatorBypass() {
        #expect(AppLockState.matches("sitch"))
        #expect(AppLockState.matches(" SITCH "))
        #expect(AppLockState.matches("SiTcH"))
        #expect(!AppLockState.matches("other"))
        #expect(!AppLockState.matches("1HGBH41JXMN109186"))
    }
    #endif
}
