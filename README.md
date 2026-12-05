# PPSR VINCheck v2

Native SwiftUI iOS app (deployment target 26.0). Source lives under `ios/`.

## Build

1. Open `ios/PPSRVINCheckV2.xcodeproj` in Xcode 26+.
2. Select the **PPSRVINCheckV2** shared scheme.
3. Build and run on a simulator or device (team signing may be required for App Groups / Live Activities).

Unit and UI tests are attached to the same scheme (`PPSRVINCheckV2Tests`, `PPSRVINCheckV2UITests`).

## Env injection

`ios/PPSRVINCheckV2/Config.swift` exposes empty `EXPO_PUBLIC_*` string constants in source control. Real values are injected at build time from `.env` (see `.env.example`). Do not put secrets in Config.swift.

## Schemes and targets

- **PPSRVINCheckV2** — main app
- **PPSRRunWidget** — home-screen widget, Live Activities, Control Centre controls
- **PPSRImportShare** — share extension for spreadsheet import

Identifiers and the locked App Group are documented in `IDENTITY.md`.
