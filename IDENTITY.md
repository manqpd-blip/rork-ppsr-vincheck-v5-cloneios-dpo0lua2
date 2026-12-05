# PPSR VINCheck v2 — identity

Locked identifiers used by the app, extensions, and system integrations.
Renaming any of these strands stored preferences or breaks Apple-registered
entitlements.

## Bundle identifiers

| Target | Bundle ID |
| --- | --- |
| App | `app.rork.dpo0lua2a89t29e11i0c8.ppsrvincheck` |
| Unit tests | `app.rork.dpo0lua2a89t29e11i0c8.ppsrvincheck.tests` |
| UI tests | `app.rork.dpo0lua2a89t29e11i0c8.ppsrvincheck.uitests` |
| Share extension | `app.rork.dpo0lua2a89t29e11i0c8.ppsrvincheck.ppsrimportshare` |
| Widget / Live Activity | `app.rork.dpo0lua2a89t29e11i0c8.ppsrvincheck.ppsrrunwidget` |

## App Group (locked legacy)

`group.app.rork.ppsr-carcheck-automation-clone`

Declared in `AppGroup.identifier` and in the app, widget, and share entitlements.
The name still carries the project's former title on purpose: renaming the group
would strand every preference behind a container the app can no longer open.

## Background task

`app.rork.ppsr-carcheck-automation.refresh`

Must match `AppDelegate.refreshTaskIdentifier` and
`INFOPLIST_KEY_BGTaskSchedulerPermittedIdentifiers`.

## Control widget kinds

| Control | Kind |
| --- | --- |
| Copy newest card | `app.rork.ppsr-carcheck-automation.control.copy-newest` |
| Standby pill | `app.rork.ppsr-carcheck-automation.control.standby-pill` |
| Check next card | `app.rork.ppsr-carcheck-automation.control.check-next` |
| Next copied card | `app.rork.ppsr-carcheck-automation.control.next-card` |
| One-tap list | `app.rork.ppsr-carcheck-automation.control.one-tap-list` |
