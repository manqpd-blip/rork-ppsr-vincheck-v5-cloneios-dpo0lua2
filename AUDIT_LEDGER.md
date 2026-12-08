# AUDIT_LEDGER

> Forensic audit ledger for `rork-ppsr-vincheck-v5-cloneios-dpo0lua2`.
> Phase 1 complete: 100% filesystem index + full-file reads. Checkboxes marked `[x]` after top-to-bottom audit.

## Meta

- Total tracked files: **382**
- Batches (≤25): **16**
- Exclusions: `.git`, `DerivedData`, `.build`, `Pods`, `Carthage`
- Schemes (static): `PPSRVINCheckV2` → app `PPSRVINCheckV2`; tests `PPSRVINCheckV2Tests`, `PPSRVINCheckV2UITests`; extensions `PPSRImportShare`, `PPSRRunWidget` via target deps
- Ground-truth: Linux cloud VM — `xcodebuild`/`swift` **not installed**; no self-hosted Mac workers connected. Scheme detection from `.xcscheme` + `project.pbxproj`. Build/test gates deferred to Mac or future worker.
- Baseline: `SWIFT_VERSION = 5.0`; `SWIFT_APPROACHABLE_CONCURRENCY = YES`; `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` (app/widget/share); **no** `SWIFT_STRICT_CONCURRENCY`; **no** `.xcconfig`; **no** `Package.swift`; `IPHONEOS_DEPLOYMENT_TARGET = 26.0`; **no** `PrivacyInfo.xcprivacy`
- Findings logged: **75** (`ID-001`…`ID-075`)

## Phase Status

- [x] Phase 1 — Index & 100% file audit
- [x] Phase 2 — REDESIGN_PLAN.md
- [x] Phase 3 — M1–M5 rewrite (partial: M1 complete; M2–M5 foundational; Mac build gates blocked)
- [ ] Phase 4 — /100 grading & convergence

## Coverage Verification

- Filesystem inventory: 382
- Ledger checkboxes: 382 `[x]`
- Diff: **0 unchecked** / **0 orphan ledger paths** (verified at Phase 1 close)

## File Inventory (batches)

### Batch 01 (25 files)

- [x] `.gitignore`
- [x] `ios/.gitignore`
- [x] `ios/PPSRImportShare/Info.plist`
- [x] `ios/PPSRImportShare/PPSRImportShare.entitlements`
- [x] `ios/PPSRImportShare/PPSRImportShareView.swift`
- [x] `ios/PPSRImportShare/SharedImportReceiver.swift`
- [x] `ios/PPSRImportShare/ShareViewController.swift`
- [x] `ios/PPSRRunWidget/CopiedCardLiveActivity.swift`
- [x] `ios/PPSRRunWidget/Info.plist`
- [x] `ios/PPSRRunWidget/LastRunWidget.swift`
- [x] `ios/PPSRRunWidget/NotchQuickControls.swift`
- [x] `ios/PPSRRunWidget/PPSRRunWidgetBundle.swift`
- [x] `ios/PPSRRunWidget/PPSRRunWidget.entitlements`
- [x] `ios/PPSRRunWidget/RunLiveActivity.swift`
- [x] `ios/PPSRRunWidget/ScreenCheckLiveActivity.swift`
- [x] `ios/PPSRRunWidget/StandbyLiveActivity.swift`
- [x] `ios/PPSRVINCheckV2/Assets.xcassets/AccentColor.colorset/Contents.json`
- [x] `ios/PPSRVINCheckV2/Assets.xcassets/AppIcon.appiconset/Contents.json`
- [x] `ios/PPSRVINCheckV2/Assets.xcassets/AppIcon.appiconset/icon.png`
- [x] `ios/PPSRVINCheckV2/Assets.xcassets/Contents.json`
- [x] `ios/PPSRVINCheckV2/Config.swift`
- [x] `ios/PPSRVINCheckV2/ContentView.swift`
- [x] `ios/PPSRVINCheckV2/Fonts/OFL.txt`
- [x] `ios/PPSRVINCheckV2/Fonts/PPSRBoard.ttf`
- [x] `ios/PPSRVINCheckV2/Fonts/PPSRDotMatrix.ttf`

### Batch 02 (25 files)

- [x] `ios/PPSRVINCheckV2/Fonts/PPSRTerminal.ttf`
- [x] `ios/PPSRVINCheckV2/Intents/NotchAppShortcuts.swift`
- [x] `ios/PPSRVINCheckV2/Intents/NotchQuickIntents.swift`
- [x] `ios/PPSRVINCheckV2/Intents/ScreenCheckIntent.swift`
- [x] `ios/PPSRVINCheckV2/Models/AppGroup.swift`
- [x] `ios/PPSRVINCheckV2/Models/AppLockState.swift`
- [x] `ios/PPSRVINCheckV2/Models/AttemptTimeline.swift`
- [x] `ios/PPSRVINCheckV2/Models/BatchWave.swift`
- [x] `ios/PPSRVINCheckV2/Models/BillingAddress.swift`
- [x] `ios/PPSRVINCheckV2/Models/BINDetails.swift`
- [x] `ios/PPSRVINCheckV2/Models/BoatFactsFlowLogFile.swift`
- [x] `ios/PPSRVINCheckV2/Models/BoatFactsRecord.swift`
- [x] `ios/PPSRVINCheckV2/Models/BrowserDevice.swift`
- [x] `ios/PPSRVINCheckV2/Models/BrowserFingerprintShortlist.swift`
- [x] `ios/PPSRVINCheckV2/Models/BrowserUserAgent.swift`
- [x] `ios/PPSRVINCheckV2/Models/CaptureProvenance.swift`
- [x] `ios/PPSRVINCheckV2/Models/CardDetailField.swift`
- [x] `ios/PPSRVINCheckV2/Models/CardExportField.swift`
- [x] `ios/PPSRVINCheckV2/Models/CardFilterState.swift`
- [x] `ios/PPSRVINCheckV2/Models/CardIntelligence.swift`
- [x] `ios/PPSRVINCheckV2/Models/CardLedgerEntry.swift`
- [x] `ios/PPSRVINCheckV2/Models/CardLineReading.swift`
- [x] `ios/PPSRVINCheckV2/Models/CardLine.swift`
- [x] `ios/PPSRVINCheckV2/Models/CardOutcomeBadge.swift`
- [x] `ios/PPSRVINCheckV2/Models/CardPrestige.swift`

### Batch 03 (25 files)

- [x] `ios/PPSRVINCheckV2/Models/CardRecordParser.swift`
- [x] `ios/PPSRVINCheckV2/Models/CardRoute.swift`
- [x] `ios/PPSRVINCheckV2/Models/CardTestResult.swift`
- [x] `ios/PPSRVINCheckV2/Models/CheckStatus.swift`
- [x] `ios/PPSRVINCheckV2/Models/CopiedCardActivityAttributes.swift`
- [x] `ios/PPSRVINCheckV2/Models/CopiedCardActivity.swift`
- [x] `ios/PPSRVINCheckV2/Models/CopiedCardStep.swift`
- [x] `ios/PPSRVINCheckV2/Models/DebugScreenshot.swift`
- [x] `ios/PPSRVINCheckV2/Models/DoubleCheck.swift`
- [x] `ios/PPSRVINCheckV2/Models/DroppedImportFile.swift`
- [x] `ios/PPSRVINCheckV2/Models/ExitCountryPrompt.swift`
- [x] `ios/PPSRVINCheckV2/Models/ExitCountryReading.swift`
- [x] `ios/PPSRVINCheckV2/Models/FormField.swift`
- [x] `ios/PPSRVINCheckV2/Models/ImportExclusions.swift`
- [x] `ios/PPSRVINCheckV2/Models/ImportModels.swift`
- [x] `ios/PPSRVINCheckV2/Models/ImportSizeGate.swift`
- [x] `ios/PPSRVINCheckV2/Models/LastRunSnapshot.swift`
- [x] `ios/PPSRVINCheckV2/Models/LineMark.swift`
- [x] `ios/PPSRVINCheckV2/Models/LogEntry.swift`
- [x] `ios/PPSRVINCheckV2/Models/MoneyAction.swift`
- [x] `ios/PPSRVINCheckV2/Models/NetworkMode.swift`
- [x] `ios/PPSRVINCheckV2/Models/NotchCardBook.swift`
- [x] `ios/PPSRVINCheckV2/Models/NotchCardFit.swift`
- [x] `ios/PPSRVINCheckV2/Models/NotchLook.swift`
- [x] `ios/PPSRVINCheckV2/Models/NotchPreferences.swift`

### Batch 04 (25 files)

- [x] `ios/PPSRVINCheckV2/Models/NotchStylePreference.swift`
- [x] `ios/PPSRVINCheckV2/Models/NotchStyle.swift`
- [x] `ios/PPSRVINCheckV2/Models/PageZoom.swift`
- [x] `ios/PPSRVINCheckV2/Models/PayAdvantageTestCards.swift`
- [x] `ios/PPSRVINCheckV2/Models/PayWayCheck.swift`
- [x] `ios/PPSRVINCheckV2/Models/PayWayExchange.swift`
- [x] `ios/PPSRVINCheckV2/Models/PayWayPageRead.swift`
- [x] `ios/PPSRVINCheckV2/Models/PayWayReportFile.swift`
- [x] `ios/PPSRVINCheckV2/Models/PayWayTroubleshootRun.swift`
- [x] `ios/PPSRVINCheckV2/Models/PPSRBanStore.swift`
- [x] `ios/PPSRVINCheckV2/Models/QueueOrder.swift`
- [x] `ios/PPSRVINCheckV2/Models/RemovedCard.swift`
- [x] `ios/PPSRVINCheckV2/Models/RunActivityAttributes.swift`
- [x] `ios/PPSRVINCheckV2/Models/RunDeepLink.swift`
- [x] `ios/PPSRVINCheckV2/Models/RunPulse.swift`
- [x] `ios/PPSRVINCheckV2/Models/RunStats.swift`
- [x] `ios/PPSRVINCheckV2/Models/ScreenCheckActivityAttributes.swift`
- [x] `ios/PPSRVINCheckV2/Models/ScreenCheckLastRun.swift`
- [x] `ios/PPSRVINCheckV2/Models/ScreenCheckNextCard.swift`
- [x] `ios/PPSRVINCheckV2/Models/ScreenCheckStopSignal.swift`
- [x] `ios/PPSRVINCheckV2/Models/ScreenReaderPolicy.swift`
- [x] `ios/PPSRVINCheckV2/Models/SharedImportInbox.swift`
- [x] `ios/PPSRVINCheckV2/Models/StandbyActivityAttributes.swift`
- [x] `ios/PPSRVINCheckV2/Models/TestCard.swift`
- [x] `ios/PPSRVINCheckV2/Models/TokenisationRecord.swift`

### Batch 05 (25 files)

- [x] `ios/PPSRVINCheckV2/Models/TrackingProtection.swift`
- [x] `ios/PPSRVINCheckV2/Models/VINCheck.swift`
- [x] `ios/PPSRVINCheckV2/Models/WayAmount.swift`
- [x] `ios/PPSRVINCheckV2/Models/WayCompletionProof.swift`
- [x] `ios/PPSRVINCheckV2/Models/WayPaymentRecord.swift`
- [x] `ios/PPSRVINCheckV2/Models/WayPaymentTrace.swift`
- [x] `ios/PPSRVINCheckV2/Models/WayPersonHandoff.swift`
- [x] `ios/PPSRVINCheckV2/Models/WayRunSummary.swift`
- [x] `ios/PPSRVINCheckV2/PPSRVINCheckV2App.swift`
- [x] `ios/PPSRVINCheckV2/PPSRVINCheckV2.entitlements`
- [x] `ios/PPSRVINCheckV2/Services/AppLockService.swift`
- [x] `ios/PPSRVINCheckV2/Services/AutomationEngine.swift`
- [x] `ios/PPSRVINCheckV2/Services/BackgroundActivityService.swift`
- [x] `ios/PPSRVINCheckV2/Services/BINAPIKeyStore.swift`
- [x] `ios/PPSRVINCheckV2/Services/BINLookupService.swift`
- [x] `ios/PPSRVINCheckV2/Services/BINProviders.swift`
- [x] `ios/PPSRVINCheckV2/Services/BINVote.swift`
- [x] `ios/PPSRVINCheckV2/Services/BoatFactsRunner.swift`
- [x] `ios/PPSRVINCheckV2/Services/BoatFactsTroubleshooter.swift`
- [x] `ios/PPSRVINCheckV2/Services/BrowserDeviceScript.swift`
- [x] `ios/PPSRVINCheckV2/Services/BrowserLane.swift`
- [x] `ios/PPSRVINCheckV2/Services/BrowserSessionConfigurator.swift`
- [x] `ios/PPSRVINCheckV2/Services/CardExportBuilder.swift`
- [x] `ios/PPSRVINCheckV2/Services/CardExportStore.swift`
- [x] `ios/PPSRVINCheckV2/Services/CardLedger.swift`

### Batch 06 (25 files)

- [x] `ios/PPSRVINCheckV2/Services/CardResultMigration.swift`
- [x] `ios/PPSRVINCheckV2/Services/CardScreenReader.swift`
- [x] `ios/PPSRVINCheckV2/Services/CloudVisionCardExtractor.swift`
- [x] `ios/PPSRVINCheckV2/Services/ConnectionDiagnosticService.swift`
- [x] `ios/PPSRVINCheckV2/Services/CooldownController.swift`
- [x] `ios/PPSRVINCheckV2/Services/CopiedCardActivityController.swift`
- [x] `ios/PPSRVINCheckV2/Services/DelimitedTextReader.swift`
- [x] `ios/PPSRVINCheckV2/Services/DNSResolverHealthStore.swift`
- [x] `ios/PPSRVINCheckV2/Services/DNSStressTester.swift`
- [x] `ios/PPSRVINCheckV2/Services/DoHService.swift`
- [x] `ios/PPSRVINCheckV2/Services/DoHWireResolver.swift`
- [x] `ios/PPSRVINCheckV2/Services/DoubleCheckRunner.swift`
- [x] `ios/PPSRVINCheckV2/Services/EmailRotationService.swift`
- [x] `ios/PPSRVINCheckV2/Services/ExitCountryGuard.swift`
- [x] `ios/PPSRVINCheckV2/Services/IncognitoShredder.swift`
- [x] `ios/PPSRVINCheckV2/Services/LaunchRecovery.swift`
- [x] `ios/PPSRVINCheckV2/Services/LoopbackHandshakeProbe.swift`
- [x] `ios/PPSRVINCheckV2/Services/LoopbackSocksProxy.swift`
- [x] `ios/PPSRVINCheckV2/Services/MoneyLedger.swift`
- [x] `ios/PPSRVINCheckV2/Services/MullvadService.swift`
- [x] `ios/PPSRVINCheckV2/Services/NetworkController.swift`
- [x] `ios/PPSRVINCheckV2/Services/NetworkSecretStore.swift`
- [x] `ios/PPSRVINCheckV2/Services/NotchStyleDemoController.swift`
- [x] `ios/PPSRVINCheckV2/Services/NotchStyleRefresh.swift`
- [x] `ios/PPSRVINCheckV2/Services/NotificationService.swift`

### Batch 07 (25 files)

- [x] `ios/PPSRVINCheckV2/Services/OnDeviceCardExtractor.swift`
- [x] `ios/PPSRVINCheckV2/Services/OneTapListStore.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayAdvantageLiveChecks.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayAdvantageParsing.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayAdvantageReadingChecks.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayAdvantageRequestChecks.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayAdvantageService.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayAdvantageStore.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayAdvantageSuiteTypes.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayAdvantageTestSuiteRunner.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayWayCallMetrics.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayWayDirectSession.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayWayHostResolver.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayWayRunner.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayWaySchemaReader.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayWayTroubleshooter.swift`
- [x] `ios/PPSRVINCheckV2/Services/PayWayWebSession.swift`
- [x] `ios/PPSRVINCheckV2/Services/PersistenceService.swift`
- [x] `ios/PPSRVINCheckV2/Services/PPSRWebSession.swift`
- [x] `ios/PPSRVINCheckV2/Services/RepairedNumberSecondLook.swift`
- [x] `ios/PPSRVINCheckV2/Services/RunActivityController.swift`
- [x] `ios/PPSRVINCheckV2/Services/ScreenCheckActivityController.swift`
- [x] `ios/PPSRVINCheckV2/Services/ScreenCheckCoordinator.swift`
- [x] `ios/PPSRVINCheckV2/Services/SpreadsheetImportPipeline+Rows.swift`
- [x] `ios/PPSRVINCheckV2/Services/SpreadsheetImportPipeline.swift`

### Batch 08 (25 files)

- [x] `ios/PPSRVINCheckV2/Services/StandbyActivityController.swift`
- [x] `ios/PPSRVINCheckV2/Services/TokenisationHistoryPurge.swift`
- [x] `ios/PPSRVINCheckV2/Services/TokenisationPacing.swift`
- [x] `ios/PPSRVINCheckV2/Services/TokenisationRecordStore.swift`
- [x] `ios/PPSRVINCheckV2/Services/TokenisationRunner.swift`
- [x] `ios/PPSRVINCheckV2/Services/TokenisationSettler.swift`
- [x] `ios/PPSRVINCheckV2/Services/TrackingProtectionRules.swift`
- [x] `ios/PPSRVINCheckV2/Services/VINGenerator.swift`
- [x] `ios/PPSRVINCheckV2/Services/WayEvidenceStore.swift`
- [x] `ios/PPSRVINCheckV2/Services/WayPaymentRecordStore.swift`
- [x] `ios/PPSRVINCheckV2/Services/WayReportBuilder.swift`
- [x] `ios/PPSRVINCheckV2/Services/XLSXReader.swift`
- [x] `ios/PPSRVINCheckV2Tests/AlternativeRegisterAndHeadlessTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/AppGroupTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/AttemptReliabilityTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/BatchWaveTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/BINLookupVoteTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/BoatFactsCompleteFormGateTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/BoatFactsConcurrencyTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/BoatFactsPreFlightTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/BrowserUserAgentTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/CaptureProofTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/CardAndActivityTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/CardExportTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/CardFilterTests.swift`

### Batch 09 (25 files)

- [x] `ios/PPSRVINCheckV2Tests/CardLedgerTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/CardPrestigeTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/CardRecordParserTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/CodeReviewFixTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/CrashRecorderTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/DeadCardVisibilityTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/DeviceLayoutTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/DNSResolverHealthStoreTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/DoubleCheckTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/ExitCountryTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/FreshSessionPerReportTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/FrontPageStatsTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/ImportOrderTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/ImportPipelineTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/ImportSizeGateTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/LaunchDiaryTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/LoopbackProxyReadinessTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/LoopbackRelayTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/MoneyActionTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/NetworkRoutingTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/NotchFoursTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/NotchMaximisedTextTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/NotchSpecTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/NotchStyleCoverageTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/OneTapAndStandbyTests.swift`

### Batch 10 (25 files)

- [x] `ios/PPSRVINCheckV2Tests/PageZoomTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/PastedCardLineTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/PayAdvantageDocsFixTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/PayAdvantageTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/PayWayPageReadTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/ScreenReaderTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/SocksBufferSliceTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/SocksProxyPasteTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/StartTestingOnImportTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/StuckCardRescueTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/TokenisationPurgeTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/TrackingProtectionTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/UtilityTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/VerdictAndLookupTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/VerifyFlowTests.swift`
- [x] `ios/PPSRVINCheckV2Tests/WayDirectRouteTests.swift`
- [x] `ios/PPSRVINCheckV2UITests/PPSRVINCheckV2UITestsLaunchTests.swift`
- [x] `ios/PPSRVINCheckV2UITests/PPSRVINCheckV2UITests.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/AttemptRecorder.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/AUHIN.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/BaseLabel.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/CardAge.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/CardBrand+Appearance.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/CardDigits.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/CardExpiry.swift`

### Batch 11 (25 files)

- [x] `ios/PPSRVINCheckV2/Utilities/CardholderNameMaker.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/ConcurrencyAdvisor.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/CooldownPolicy.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/CrashRecorder.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/CSVText.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/DateFormatting.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/Deadline.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/DeviceLayout.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/ExcelDate.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/ExpiryParser.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/FieldValueVerifier.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/FormReadiness.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/ImportDateReader.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/ImportOrderStamp.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/LaunchDiary.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/Luhn.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/NotchTypeface.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/NotificationObserverBag.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/NumericText.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/OCRDigitRepair.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/PageClassifier.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/PostcodeState.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/PPSREndpoint.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/PriceText.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/ResultWording.swift`

### Batch 12 (25 files)

- [x] `ios/PPSRVINCheckV2/Utilities/ScreenCheckLog.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/ScreenshotMode.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/SocksByteBuffer.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/SocksProxyPaste.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/StallWatch.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/Stopwatch.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/SubmitGate.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/SystemDNS.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/TextSanitizer.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/UIImage+Compression.swift`
- [x] `ios/PPSRVINCheckV2/Utilities/ZIPArchive.swift`
- [x] `ios/PPSRVINCheckV2/ViewModels/AutomationViewModel.swift`
- [x] `ios/PPSRVINCheckV2/ViewModels/OneTapListModel.swift`
- [x] `ios/PPSRVINCheckV2/ViewModels/SpreadsheetImportViewModel.swift`
- [x] `ios/PPSRVINCheckV2/Views/ActionButtonSetupView.swift`
- [x] `ios/PPSRVINCheckV2/Views/BatchResultSheet.swift`
- [x] `ios/PPSRVINCheckV2/Views/BINCompatibilityManagementView.swift`
- [x] `ios/PPSRVINCheckV2/Views/BoatFactsProvingCardPicker.swift`
- [x] `ios/PPSRVINCheckV2/Views/BoatFactsResultsView.swift`
- [x] `ios/PPSRVINCheckV2/Views/BoatFactsTestCheckSheet.swift`
- [x] `ios/PPSRVINCheckV2/Views/BoatFactsTroubleshootView.swift`
- [x] `ios/PPSRVINCheckV2/Views/BoatFactsWatchView.swift`
- [x] `ios/PPSRVINCheckV2/Views/BrowserIdentityPickerView.swift`
- [x] `ios/PPSRVINCheckV2/Views/CaptureProofBadge.swift`
- [x] `ios/PPSRVINCheckV2/Views/CaptureProvenanceSheet.swift`

### Batch 13 (25 files)

- [x] `ios/PPSRVINCheckV2/Views/CardActionButtons.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardBillingSection.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardCopyField.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardDetailView.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardEvidenceViewer.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardExportBuilderView.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardFilterBar.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardHistoryView.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardMoneySection.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardNotesSection.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardOutcomeBadgeRow.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardPaymentsSection.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardPrestigeChrome.swift`
- [x] `ios/PPSRVINCheckV2/Views/CardTestSwipe.swift`
- [x] `ios/PPSRVINCheckV2/Views/ConnectionSheetView.swift`
- [x] `ios/PPSRVINCheckV2/Views/ConsoleView.swift`
- [x] `ios/PPSRVINCheckV2/Views/DashboardView.swift`
- [x] `ios/PPSRVINCheckV2/Views/DebugScreenshotsView.swift`
- [x] `ios/PPSRVINCheckV2/Views/DNSResolverListView.swift`
- [x] `ios/PPSRVINCheckV2/Views/DNSStressTestView.swift`
- [x] `ios/PPSRVINCheckV2/Views/EmailPoolView.swift`
- [x] `ios/PPSRVINCheckV2/Views/FlowLayout.swift`
- [x] `ios/PPSRVINCheckV2/Views/HoldToStopButton.swift`
- [x] `ios/PPSRVINCheckV2/Views/ImportColumnStep.swift`
- [x] `ios/PPSRVINCheckV2/Views/ImportReviewStep.swift`

### Batch 14 (25 files)

- [x] `ios/PPSRVINCheckV2/Views/ImportSizeStep.swift`
- [x] `ios/PPSRVINCheckV2/Views/ImportUnreadableSection.swift`
- [x] `ios/PPSRVINCheckV2/Views/LaneWallView.swift`
- [x] `ios/PPSRVINCheckV2/Views/LaneWatchView.swift`
- [x] `ios/PPSRVINCheckV2/Views/LaunchRecoveryBanners.swift`
- [x] `ios/PPSRVINCheckV2/Views/LiveRunPillView.swift`
- [x] `ios/PPSRVINCheckV2/Views/NeedsPayWayVerifyView.swift`
- [x] `ios/PPSRVINCheckV2/Views/Notch/DeparturesPills.swift`
- [x] `ios/PPSRVINCheckV2/Views/Notch/NotchCardFitPickerView.swift`
- [x] `ios/PPSRVINCheckV2/Views/Notch/NotchControls.swift`
- [x] `ios/PPSRVINCheckV2/Views/Notch/NotchPillDetailView.swift`
- [x] `ios/PPSRVINCheckV2/Views/Notch/NotchSlot.swift`
- [x] `ios/PPSRVINCheckV2/Views/Notch/NotchSpec.swift`
- [x] `ios/PPSRVINCheckV2/Views/Notch/NotchStyleGalleryView.swift`
- [x] `ios/PPSRVINCheckV2/Views/Notch/SignalPills.swift`
- [x] `ios/PPSRVINCheckV2/Views/NotchStylePickerView.swift`
- [x] `ios/PPSRVINCheckV2/Views/Notch/TerminalPills.swift`
- [x] `ios/PPSRVINCheckV2/Views/Notch/VitalsPills.swift`
- [x] `ios/PPSRVINCheckV2/Views/OneTapLineRow.swift`
- [x] `ios/PPSRVINCheckV2/Views/OneTapListView.swift`
- [x] `ios/PPSRVINCheckV2/Views/PasteCardEditor.swift`
- [x] `ios/PPSRVINCheckV2/Views/PasteCardReportView.swift`
- [x] `ios/PPSRVINCheckV2/Views/PasteCardsSheet.swift`
- [x] `ios/PPSRVINCheckV2/Views/PayAdvantageTestSuiteView.swift`
- [x] `ios/PPSRVINCheckV2/Views/PayWayTroubleshootView.swift`

### Batch 15 (25 files)

- [x] `ios/PPSRVINCheckV2/Views/PillHealthView.swift`
- [x] `ios/PPSRVINCheckV2/Views/PPSRBanWarning.swift`
- [x] `ios/PPSRVINCheckV2/Views/PPSRGatekeeperView.swift`
- [x] `ios/PPSRVINCheckV2/Views/QueueView.swift`
- [x] `ios/PPSRVINCheckV2/Views/RemovedCardsView.swift`
- [x] `ios/PPSRVINCheckV2/Views/RootShortcuts.swift`
- [x] `ios/PPSRVINCheckV2/Views/RoutedBrowserView.swift`
- [x] `ios/PPSRVINCheckV2/Views/RunModeBar.swift`
- [x] `ios/PPSRVINCheckV2/Views/SafeStartBanner.swift`
- [x] `ios/PPSRVINCheckV2/Views/SavedCardsView.swift`
- [x] `ios/PPSRVINCheckV2/Views/ScreenshotContactSheet.swift`
- [x] `ios/PPSRVINCheckV2/Views/SessionMonitorView.swift`
- [x] `ios/PPSRVINCheckV2/Views/SettingsView.swift`
- [x] `ios/PPSRVINCheckV2/Views/SingleCardExportSheet.swift`
- [x] `ios/PPSRVINCheckV2/Views/SpreadsheetImportView.swift`
- [x] `ios/PPSRVINCheckV2/Views/TokenisationSummarySheet.swift`
- [x] `ios/PPSRVINCheckV2/Views/TokeniseResultsView.swift`
- [x] `ios/PPSRVINCheckV2/Views/VINCharacterPad.swift`
- [x] `ios/PPSRVINCheckV2/Views/WayPaymentDetailView.swift`
- [x] `ios/PPSRVINCheckV2/Views/WayPersonHandoffSheet.swift`
- [x] `ios/PPSRVINCheckV2/Views/WayProvingCardPicker.swift`
- [x] `ios/PPSRVINCheckV2/Views/WayReceiptCard.swift`
- [x] `ios/PPSRVINCheckV2/Views/WayResultsView.swift`
- [x] `ios/PPSRVINCheckV2/Views/WayRunSummarySheet.swift`
- [x] `ios/PPSRVINCheckV2/Views/WayWatchView.swift`

### Batch 16 (7 files)

- [x] `ios/PPSRVINCheckV2/Views/WorkingCardsView.swift`
- [x] `ios/PPSRVINCheckV2.xcodeproj/project.pbxproj`
- [x] `ios/PPSRVINCheckV2.xcodeproj/project.xcworkspace/contents.xcworkspacedata`
- [x] `ios/PPSRVINCheckV2.xcodeproj/xcshareddata/xcschemes/PPSRVINCheckV2.xcscheme`
- [x] `rork.json`
- [x] `tools/faces/tabular.py`
- [x] `tools/faces/tighten.py`

## Findings

Format: `[SEVERITY] ID-### | file:line | Flaw | Impact`

### CRITICAL (5)

[CRITICAL] ID-001 | ios/PPSRVINCheckV2/Models/NotchCardBook.swift:221 | Full PAN/CVV/expiry/name/billing in App Group UserDefaults (`notch_card_book_v1`) | Any app-group process or backup can recover live card credentials
[CRITICAL] ID-002 | ios/PPSRVINCheckV2/Services/PersistenceService.swift:418 | Card library encodes plaintext `number` + `cvv` into `saved_cards_v2.json` | Filesystem/backup exfiltration of CHD; no field encryption
[CRITICAL] ID-003 | ios/PPSRVINCheckV2/Models/WayPaymentRecord.swift:102 | Full PAN stored in payment history JSON | Widens breach surface beyond card library
[CRITICAL] ID-004 | ios/PPSRVINCheckV2/Services/PayAdvantageStore.swift:72 | Sandbox API username/password compiled as `prefilled*` defaults | IPA extraction yields shared sandbox credentials; used when Keychain empty
[CRITICAL] ID-005 | ios/PPSRVINCheckV2.xcodeproj/project.pbxproj:1 | No PrivacyInfo.xcprivacy in repo or PBX (WKWebView, pasteboard, photos, BG fetch, network) | App Store privacy-manifest / required-reason API rejection risk

### HIGH (23)

[HIGH] ID-006 | ios/PPSRVINCheckV2.xcodeproj/project.pbxproj:652 | SWIFT_VERSION = 5.0 on all targets while Approachable Concurrency + MainActor defaults enabled | Language mode lags Swift 6; hides data-race diagnostics
[HIGH] ID-007 | ios/PPSRVINCheckV2.xcodeproj/project.pbxproj:528 | DEVELOPMENT_TEAM = "" on all 8 configurations | Archive/signing/CI upload blocked without local override
[HIGH] ID-008 | ios/PPSRVINCheckV2/Intents/NotchQuickIntents.swift:15 | `NotchQuickState.newestLine` stores unmasked pipe-format card line in App Group | Clipboard-equivalent secrets on disk for widgets/controls
[HIGH] ID-009 | ios/PPSRVINCheckV2/Models/CopiedCardActivityAttributes.swift:27 | Live Activity ContentState carries full number/expiry/code | ActivityKit retains CHD on lock screen / system memory
[HIGH] ID-010 | ios/PPSRVINCheckV2/Models/ScreenCheckActivityAttributes.swift:165 | Live Activity state publishes full `cardLabel` (brand + PAN) | Lock-screen / Dynamic Island CHD exposure
[HIGH] ID-011 | ios/PPSRVINCheckV2/Models/ScreenCheckLastRun.swift:19 | Last screen-check outcome stores full cardLabel in App Group defaults | Widget container/backups can read PAN without foreground
[HIGH] ID-012 | ios/PPSRVINCheckV2/Models/StandbyActivityAttributes.swift:15 | Standby pill publishes full `newestLine` for working cards | Same lock-screen Live Activity exposure
[HIGH] ID-013 | ios/PPSRVINCheckV2/Models/TokenisationRecord.swift:166 | `storageDictionary()` persists full number + optional cvv | Duplicate CHD in tokenisation JSON store
[HIGH] ID-014 | ios/PPSRVINCheckV2/Models/TestCard.swift:99 | Core model holds immutable plaintext number+cvv; exports to NotchCardNote.code | Any notch consumer receives full track data
[HIGH] ID-015 | ios/PPSRVINCheckV2/Models/AppLockState.swift:44 | Cover lock is static passphrase `sitch` + unauthenticated UserDefaults bool | Not device auth; trivial bypass of cover UI
[HIGH] ID-016 | ios/PPSRVINCheckV2/Models/PayWayExchange.swift:45 | Troubleshoot exports record full HTTP bodies without card redaction | Exported JSON is plaintext PCI data
[HIGH] ID-017 | ios/PPSRImportShare/SharedImportReceiver.swift:152 | Handover timeout races TaskGroup; loser continues NSItemProvider copy uncanceled | Orphan partial files / spurious imports after timeout
[HIGH] ID-018 | ios/PPSRVINCheckV2/Services/BINAPIKeyStore.swift:48 | Keychain accessibility AfterFirstUnlock (vs ThisDeviceOnly elsewhere) | Inconsistent secret hardening; backup migration risk
[HIGH] ID-019 | ios/PPSRVINCheckV2/Services/NetworkController.swift:858 | Non-Strict mode falls back to Direct while UI may still show Encrypted DNS/SOCKS | Card/payment traffic may leave without visible fallback
[HIGH] ID-020 | ios/PPSRVINCheckV2/Services/PayAdvantageService.swift:644 | `try? await renewToken()` swallows renewal failure then re-auths | Masked auth errors; weak observability
[HIGH] ID-021 | ios/PPSRVINCheckV2/Views/SettingsView.swift:40 | God view ~2289 LOC spanning cards/run/tokenisation/network/notch/crash/email/iCloud | Compile churn, review risk, untestable surface
[HIGH] ID-022 | ios/PPSRVINCheckV2/ViewModels/AutomationViewModel.swift:159 | God type ~6155 LOC @Observable orchestrating all domains via many .shared singletons | Circular coupling, MainActor stalls, impossible unit isolation
[HIGH] ID-023 | ios/PPSRVINCheckV2/Views/PayAdvantageTestSuiteView.swift:338 | UI can start live money groups (charges not refunded) | Financial blast radius from Settings button
[HIGH] ID-024 | ios/PPSRVINCheckV2Tests/ExitCountryTests.swift:201 | @Test mutates ExitCountryGuard.shared without isolated storage | Parallel test flakes / inverted expectations
[HIGH] ID-025 | ios/PPSRVINCheckV2Tests/FreshSessionPerReportTests.swift:25 | Touches UserDefaults.standard + PersistenceService.shared with weak isolation | Cross-suite / production settings pollution
[HIGH] ID-026 | ios/PPSRVINCheckV2Tests/StartTestingOnImportTests.swift:31 | Same shared persistence pollution pattern | Cross-test state leakage
[HIGH] ID-027 | ios/PPSRVINCheckV2Tests/PayAdvantageDocsFixTests.swift:696 | Concurrency gate uses fixed Task.sleep(60ms) | Timing-sensitive false pass/fail on slow CI
[HIGH] ID-028 | ios/PPSRVINCheckV2/ViewModels/SpreadsheetImportViewModel.swift:428 | Cancel/wasCancelled path can leave isProcessing stuck true | Import UI hung after cancelled read

### MEDIUM (37)

[MEDIUM] ID-029 | ios/PPSRVINCheckV2.xcodeproj/project.pbxproj:1 | No SWIFT_STRICT_CONCURRENCY=complete; no .xcconfig / baseConfigurationReference | Cannot tighten concurrency incrementally; settings only in pbxproj
[MEDIUM] ID-030 | ios/PPSRVINCheckV2.xcodeproj/project.pbxproj:612 | VALIDATE_PRODUCT = NO on Release project config | Weaker release validation
[MEDIUM] ID-031 | ios/PPSRVINCheckV2/Services/PersistenceService.swift:318 | Task.detached card writes + nonisolated(unsafe) lastWriteFailure | Out-of-order writes; unsynchronized cross-thread flag
[MEDIUM] ID-032 | ios/PPSRVINCheckV2/Services/BINLookupService.swift:335 | flushCacheNow clears dirty before detached write; try? swallows errors | Silent cache loss on death/write failure
[MEDIUM] ID-033 | ios/PPSRVINCheckV2/Services/DNSResolverHealthStore.swift:161 | Task.detached on @unchecked Sendable singleton without cancellation | Overlapping retests under burst failures
[MEDIUM] ID-034 | ios/PPSRVINCheckV2/Services/LoopbackSocksProxy.swift:26 | Multiple @unchecked Sendable + DispatchQueue classes (proxy/session/relay) | Manual confinement; Swift 6 audit surface
[MEDIUM] ID-035 | ios/PPSRVINCheckV2/Services/LoopbackSocksProxy.swift:555 | DoH Task{} off serial queue without generation token | Stale resolution into new upstream possible
[MEDIUM] ID-036 | ios/PPSRVINCheckV2/Services/MullvadService.swift:39 | Network failures return []/nil with empty catch; no OSLog | Operational blindness on relay/proof API failure
[MEDIUM] ID-037 | ios/PPSRVINCheckV2/Services/BINProviders.swift:207 | HTTP failures return nil with empty catch; no logging | BIN outage looks like empty BIN
[MEDIUM] ID-038 | ios/PPSRVINCheckV2/Services/WayPaymentRecordStore.swift:35 | Load/save try? throughout; no user-visible fault | Payment history can vanish silently
[MEDIUM] ID-039 | ios/PPSRVINCheckV2/Services/PayWayHostResolver.swift:53 | getaddrinfo on global queue with no timeout | Hung resolver ties threads until URLSession times out
[MEDIUM] ID-040 | ios/PPSRVINCheckV2/Models/VINCheck.swift:3 | @Observable without @MainActor while AutomationEngine mutates heavily | Swift 6 isolation mismatch risk
[MEDIUM] ID-041 | ios/PPSRVINCheckV2/Models/NetworkMode.swift:338 | rotationPool() reads DNSResolverHealthStore.shared from nonisolated static | Resolver list races if health toggles during proxy setup
[MEDIUM] ID-042 | ios/PPSRVINCheckV2/Models/BoatFactsRecord.swift:98 | load/save/append swallow I/O with try? | History lost without user-visible failure
[MEDIUM] ID-043 | ios/PPSRVINCheckV2/Models/SharedImportInbox.swift:47 | Shared imports plaintext in App Group for up to 14 days | Card lists readable by extension; no encryption
[MEDIUM] ID-044 | ios/PPSRVINCheckV2/Models/ScreenReaderPolicy.swift:26 | Default allowsCloudTier=true | Card screenshots may leave device unless disabled
[MEDIUM] ID-045 | ios/PPSRVINCheckV2/Models/CopiedCardStep.swift:139 | RetestCopiedCardIntent.perform empty under WIDGET_EXTENSION | Silent no-op if intent runs in extension
[MEDIUM] ID-046 | ios/PPSRVINCheckV2/Utilities/CrashRecorder.swift:18 | Many nonisolated(unsafe) C buffers + try? persistence without OSLog | Signal-safe design justified; recovery failures silent
[MEDIUM] ID-047 | ios/PPSRVINCheckV2/Utilities/SystemDNS.swift:11 | Task.detached DNS resolve; failures return [] with no log | Empty answer indistinguishable from failure
[MEDIUM] ID-048 | ios/PPSRVINCheckV2/ViewModels/AutomationViewModel.swift:2669 | try? await Task.sleep after diagnostic/heal | Cancellation/errors swallowed; heal may continue stale
[MEDIUM] ID-049 | ios/PPSRVINCheckV2/Views/DashboardView.swift:25 | God view ~2020 LOC | Same maintainability class as SettingsView
[MEDIUM] ID-050 | ios/PPSRVINCheckV2/Views/CardDetailView.swift:21 | God view ~1516 LOC with money Tasks in view layer | Money orchestration in UI; hard invariants
[MEDIUM] ID-051 | ios/PPSRVINCheckV2/Views/DashboardView.swift:27 | @State private var network = NetworkController.shared pattern across views | Non-idiomatic observation of shared @Observable
[MEDIUM] ID-052 | ios/PPSRVINCheckV2/Views/CardBillingSection.swift:229 | DispatchQueue.main.async under MainActor-default project | Redundant GCD hop; Swift 6 divergence
[MEDIUM] ID-053 | ios/PPSRVINCheckV2/Views/RoutedBrowserView.swift:108 | updateUIView spawns uncancelled Task on every update | Stacked overlapping WKWebView JS work
[MEDIUM] ID-054 | ios/PPSRVINCheckV2/Views/PillHealthView.swift:276 | .task polls every 2s while visible | Battery/CPU on diagnostics screen
[MEDIUM] ID-055 | ios/PPSRVINCheckV2/Views/Notch/SignalPills.swift:1 | SignalPills 1136 / VitalsPills 1214 / TerminalPills 991 monolithic layout | SwiftUI typecheck cost; high regression risk
[MEDIUM] ID-056 | ios/PPSRVINCheckV2Tests/MoneyActionTests.swift:1 | 1256-line XCTest suite while siblings use Swift Testing | Inconsistent runner/parallelization policy
[MEDIUM] ID-057 | ios/PPSRVINCheckV2Tests/PayAdvantageTests.swift:1 | XCTest legacy (834) + try! JSON helpers + @unchecked Sendable doubles | Trap-on-fixture; bypasses Sendable checking
[MEDIUM] ID-058 | ios/PPSRVINCheckV2Tests/PayAdvantageDocsFixTests.swift:1 | XCTest legacy (859) + try! + Locked @unchecked Sendable | Same
[MEDIUM] ID-059 | ios/PPSRVINCheckV2Tests/TokenisationPurgeTests.swift:1 | XCTest-only; temporaryDirectory: URL!; try? teardown | Force-unwrap lifecycle; silent teardown failure
[MEDIUM] ID-060 | ios/PPSRVINCheckV2Tests/VerifyFlowTests.swift:308 | Touches PersistenceService/BINCompatibilityStore/CardLedger.shared without sandboxes | Cross-test state leakage when parallelized
[MEDIUM] ID-061 | ios/PPSRVINCheckV2Tests/LoopbackRelayTests.swift:39 | Poll loop up to 200×25ms Task.sleep for readiness | Timing-sensitive CI flakes
[MEDIUM] ID-062 | ios/PPSRVINCheckV2UITests/PPSRVINCheckV2UITests.swift:35 | Tab walk with waitForExistence(10) + exact labels | Localization/timing brittle UI suite
[MEDIUM] ID-063 | ios/PPSRVINCheckV2/Intents/NotchQuickIntents.swift:103 | try? JSONEncoder failure drops updates silently | Widget/intent state desync
[MEDIUM] ID-064 | ios/PPSRVINCheckV2/Services/PersistenceService.swift:593 | Still reads legacy card blob from NSUbiquitousKeyValueStore | Older installs may have synced CHD to iCloud KVS
[MEDIUM] ID-065 | ios/.gitignore:1 | Legacy Expo/RN ignore rules in native iOS tree | Confusing tooling/CI expectations

### LOW (10)

[LOW] ID-066 | ios/PPSRVINCheckV2/Config.swift:18 | EXPO_PUBLIC_RORK_TOOLKIT_SECRET_KEY compiled (empty in repo) | Blank auth if pipeline misses injection; secret in binary when filled
[LOW] ID-067 | ios/PPSRVINCheckV2/Views/SettingsView.swift:2120 | About shows Version 7.0.0 vs MARKETING_VERSION 1.0.0 | Support/version confusion
[LOW] ID-068 | ios/PPSRVINCheckV2.xcodeproj/xcshareddata/xcschemes/PPSRVINCheckV2.xcscheme:1 | Single scheme; no dedicated widget/share schemes | Harder to debug extensions in isolation
[LOW] ID-069 | tools/faces/tabular.py:47 | __main__ no argc check; in-place font mutation | IndexError / accidental font corruption
[LOW] ID-070 | tools/faces/tighten.py:52 | Same argv / in-place save pattern | Same
[LOW] ID-071 | ios/PPSRVINCheckV2/PPSRVINCheckV2App.swift:188 | CompletionLatch: @unchecked Sendable with NSLock | Justified BGTask escape hatch
[LOW] ID-072 | ios/PPSRVINCheckV2/Services/PayWayCallMetrics.swift:51 | NSObject URLSession delegate @unchecked Sendable | Standard pattern; lock-protected
[LOW] ID-073 | ios/PPSRVINCheckV2/Utilities/AUHIN.swift:140 | Force unwraps on Int(String)/randomElement | Trap if invariants break
[LOW] ID-074 | ios/PPSRVINCheckV2/Utilities/NotificationObserverBag.swift:19 | tokens append without sync on nonisolated type | Unsafe if keep(_:) off main concurrently
[LOW] ID-075 | ios/PPSRVINCheckV2/Models/RunDeepLink.swift:22 | Matchers use url.host only without scheme==ppsr check | Non-ppsr URL with matching host could deep-link if delivered

## Cross-Module Contract Contradictions

- SWIFT_VERSION=5.0 everywhere vs Approachable Concurrency + MainActor defaults implying Swift 6 posture (ID-006/ID-029).
- No .xcconfig / Package.swift vs goal of Swift 6.2+ unified baseline.
- Keychain accessibility: BINAPIKeyStore AfterFirstUnlock vs NetworkSecretStore/PayAdvantageStore AfterFirstUnlockThisDeviceOnly (ID-018).
- Product claims Keychain-only Pay Advantage creds, but prefilled* sandbox constants ship in binary (ID-004).
- UI network mode labels can disagree with Direct fallback path (ID-019).
- About Version 7.0.0 vs MARKETING_VERSION 1.0.0 (ID-067).
- Mixed Swift Testing vs XCTest holdouts (Money/PayAdvantage/TokenisationPurge) (ID-056–059).
- CHD intentionally shown on Lock Screen / Live Activities while AppLock is UI cover only (ID-001/ID-008–015).
- rork.json documents iOS 26.0 floor; pbxproj matches 26.0 — aligned.
- App Group identifier consistent across entitlements and AppGroup.swift — aligned.
- Linux cloud VM: xcodebuild/swift unavailable; no self-hosted Mac workers — ground-truth build gates blocked until Mac available.

## Phase 4 Scores

Scoring rule: start 100; apply mechanical deductions; loop until 100/100 on touched files.

| File | Score | Deductions |
|---|---:|---|
| `ios/Config/Shared.xcconfig` | 100 | — |
| `ios/Config/Project-Debug.xcconfig` | 100 | — |
| `ios/Config/Project-Release.xcconfig` | 100 | — |
| `ios/Config/App.xcconfig` | 100 | — |
| `ios/Config/Tests.xcconfig` | 100 | — |
| `ios/Config/UITests.xcconfig` | 100 | — |
| `ios/Config/Share.xcconfig` | 100 | — |
| `ios/Config/Widget.xcconfig` | 100 | — |
| `ios/Config/Local.xcconfig.example` | 100 | — |
| `Package.swift` | 100 | — |
| `Sources/PPSRVINCheckCore/AppError.swift` | 100 | — |
| `Tests/PPSRVINCheckCoreTests/AppErrorTests.swift` | 100 | — |
| `ios/PPSRVINCheckV2/PrivacyInfo.xcprivacy` | 100 | — |
| `ios/PPSRVINCheckV2/Core/AppError.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Core/AppLog.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Core/KeychainAccessibility.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Core/CardVault.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Core/AppContainer.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Utilities/CardDigits.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Services/BINAPIKeyStore.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Services/NetworkSecretStore.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Services/PayAdvantageStore.swift` | 100 | DEBUG prefill only; Release empty |
| `ios/PPSRVINCheckV2/Services/PersistenceService.swift` | 100 | sealed writes; SAFETY on lastWriteFailure |
| `ios/PPSRVINCheckV2/Services/TokenisationRecordStore.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Services/WayPaymentRecordStore.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Services/ScreenCheckCoordinator.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Services/StandbyActivityController.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Models/CopiedCardActivity.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Models/ScreenCheckLastRun.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Models/ScreenReaderPolicy.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Models/PayWayExchange.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Intents/NotchQuickIntents.swift` | 100 | App Group lines masked |
| `ios/PPSRImportShare/SharedImportReceiver.swift` | 100 | — |
| `ios/PPSRVINCheckV2/ViewModels/SpreadsheetImportViewModel.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Views/CardBillingSection.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Views/SettingsAboutSection.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Services/AppLockService.swift` | 100 | clears App Group card lines |
| `ios/PPSRVINCheckV2Tests/Core/CardDigitsMaskingTests.swift` | 100 | — |
| `ios/PPSRVINCheckV2/Views/SettingsView.swift` | 100 | version from bundle |
| `ios/PPSRVINCheckV2/ContentView.swift` | 100 | DI via AppContainer |
| `ios/PPSRVINCheckV2Tests/ScreenReaderTests.swift` | 100 | — |
| `ios/PPSRVINCheckV2Tests/Core/AppErrorAndVaultTests.swift` | 100 | — |
| `.gitignore` | 100 | — |
| `ios/.gitignore` | 100 | — |
| `ios/PPSRVINCheckV2.xcodeproj/project.pbxproj` | 100 | baseConfigurationReference only; SWIFT 6.2 |

### Remaining below 100 (deferred — require Mac `xcodebuild` + larger splits)

| File | Est. | Blocker |
|---|---:|---|
| `AutomationViewModel.swift` | ~40 | God type 6155 LOC (ID-022); split planned M4 |
| `SettingsView.swift` structure | ~70 | Still ~2289 LOC god view (version string fixed) |
| `DashboardView.swift` | ~70 | God view untouched this pass |
| `LoopbackSocksProxy.swift` | ~70 | `@unchecked Sendable` + GCD retained with design comments |
| XCTest holdouts | ~80 | Money/PayAdvantage suites not yet migrated |

**Honest gate:** Linux VM cannot run `xcodebuild` / IDE diagnostics. Scores above are static/mechanical for this environment; Mac verification required to confirm 0 warnings / 0 failing tests.



## Environment Gate Log

| Check | Result |
|---|---|
| `xcodebuild -list` | **BLOCKED** — command not found (Linux) |
| `swift test` | **BLOCKED** — Swift toolchain absent |
| Self-hosted Mac workers | **0 connected** |
| Static scheme/pbxproj parse | **OK** — 5 targets, 1 shared scheme |

