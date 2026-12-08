# REDESIGN_PLAN — Swift 6.2+ Structural Replacement

Maps every `AUDIT_LEDGER.md` finding (`ID-001`…`ID-075`) into ordered milestones.
**Rule:** replace flawed subsystems; no timid band-aids. Prefer deletion of dead wrappers/singletons over adapters.

## Ground-truth gate

| Gate | Status |
|---|---|
| `xcodebuild -list` / build / test | **BLOCKED on Linux cloud VM** (no Xcode; 0 Mac workers) |
| Static scheme/pbxproj | OK — scheme `PPSRVINCheckV2`; targets app / unit / UI / share / widget |
| Proceed | Implement + static-verify; re-run Mac gates when a worker is available |

---

## M1 — Unified `.xcconfig` / SPM Swift 6.2+ baseline & dependency cleanup

**Closes:** ID-005, ID-006, ID-007*, ID-029, ID-030, ID-065, ID-066, ID-067, ID-068*

| Action | Detail |
|---|---|
| Add `ios/Config/*.xcconfig` | Shared Debug/Release + per-target overlays; **do not** rewrite PBX UUID graphs beyond `baseConfigurationReference` |
| Swift language | `SWIFT_VERSION = 6.2`; `SWIFT_STRICT_CONCURRENCY = complete`; keep Approachable Concurrency + `MainActor` default; enable upcoming features already present |
| Privacy | Add `PrivacyInfo.xcprivacy` + PBX file ref (required-reason APIs for UserDefaults, file timestamps, etc.) |
| Version sync | Drive `MARKETING_VERSION` / About from one xcconfig value (fix 7.0.0 vs 1.0.0) |
| SPM optional | Add root `Package.swift` (`swift-tools-version: 6.2`) for shared pure modules when extracted; keep Xcode app target as host |
| `.gitignore` | Replace Expo/RN cruft with native iOS ignores |
| DEVELOPMENT_TEAM | Leave empty in shared xcconfig (`$(DEVELOPMENT_TEAM)` / local override file gitignored) — *signing still local* |

---

## M2 — Core concurrency actors, DI, typed errors, networking & auth

**Closes:** ID-019, ID-020, ID-022 (start), ID-031–ID-041, ID-046–ID-048, ID-052, ID-053, ID-071–ID-074

| Action | Detail |
|---|---|
| `AppError` | Typed `enum AppError: Error, Sendable` + domain cases; migrate public service APIs toward `throws(AppError)` |
| `AppContainer` | Explicit DI root replacing ad-hoc `.shared` fan-in inside `AutomationViewModel` |
| Networking | Actor-isolated session factory; timeouts/backoff/idempotency on Pay Advantage token renew (no silent `try?`); surface Direct fallback in UI state |
| Concurrency | Prefer `async`/`await` + actors over new `DispatchQueue`; any remaining GCD/`@unchecked Sendable` requires `// SAFETY:` invariant |
| Heavy work | `@concurrent nonisolated` (or equivalent) for DNS/getaddrinfo/XLSX/import parse — stop MainActor stalls |
| Cancel | Structured `Task` trees; cancel generation tokens on SOCKS/DoH and `RoutedBrowserView` zoom tasks |

---

## M3 — Persistence, Keychain, caching & extension lifecycles

**Closes:** ID-001–ID-004, ID-008–ID-018, ID-031–ID-032, ID-038, ID-042–ID-044, ID-063–ID-064

| Action | Detail |
|---|---|
| Card vault | Encrypt CHD at rest (Keychain / CryptoKit sealed box); stop plaintext PAN/CVV in JSON, App Group, Live Activity payloads |
| Masking | Live Activities / widgets / notch get **masked** labels only; clear vault material on lock |
| Keychain policy | Unify `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` |
| Secrets | Remove compiled Pay Advantage `prefilled*`; require Keychain or explicit debug-only `#if DEBUG` fixtures never shipping |
| Stores | Actor-backed persistence with typed write failures + `Logger`; kill silent `try?` on save paths |
| Import share | Cancel loser TaskGroup work; encrypt or shorten SharedImports retention |
| Cloud vision | Default `allowsCloudTier = false` (opt-in) |

---

## M4 — `@Observable` stores, SwiftUI modernization & dead-code purge

**Closes:** ID-021–ID-023, ID-028, ID-045, ID-049–ID-055, ID-067

| Action | Detail |
|---|---|
| Split `AutomationViewModel` | Extract Run / Import / Tokenisation / BoatFacts / Way / Network / Settings coordinators (<300 LOC cohesion each) |
| Split god views | `SettingsView`, `DashboardView`, `CardDetailView`, Notch pill files → section modules |
| Observation | Replace `@State = *.shared` with `@Environment(AppContainer.self)` / `@Bindable` |
| Money UI | Move charge/hold/capture Tasks from view builders into coordinators |
| Dead code | Delete empty widget intent stubs or implement; purge unused wrappers |

---

## M5 — Swift Testing (`@Test`) for rewritten paths

**Closes:** ID-024–ID-027, ID-056–ID-062

| Action | Detail |
|---|---|
| Migrate XCTest holdouts | Money / PayAdvantage / PayAdvantageDocsFix / TokenisationPurge → `@Test` / `#expect` |
| Isolation | Per-test sandboxes for UserDefaults / stores; no `.shared` mutation without fixture |
| Timing | Replace fixed `Task.sleep` gates with expectations / clocks / deterministic fakes |
| New coverage | `AppError`, vault, DI container, token renew, cancel paths |

---

## Finding → Milestone index

| IDs | Milestone |
|---|---|
| 005–007, 029–030, 065–068 | M1 |
| 019–020, 022*, 031–041, 046–048, 052–053, 071–074 | M2 |
| 001–004, 008–018, 031–032, 038, 042–044, 063–064 | M3 |
| 021–023, 028, 045, 049–055, 067 | M4 |
| 024–027, 056–062 | M5 |

\*ID-022 spans M2 (DI/concurrency extraction) and M4 (full split).  
\*ID-007/068 partially mitigated in M1 (xcconfig / schemes); full signing still local.

---

## Execution order

1. Commit Phase 1–2 artifacts (`AUDIT_LEDGER.md`, `REDESIGN_PLAN.md`).
2. M1 → commit when static-consistent.
3. M2 → M5 sequentially with commits after each milestone’s static checks.
4. Phase 4 grade every touched file to honest 100/100; loop until clean.
5. When Mac available: `xcodebuild -list`, build all configs, `swift test` / scheme tests, IDE diagnostics → 0 errors / 0 warnings.
