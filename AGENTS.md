# AGENTS.md

Internal notes for people and coding agents working on UpdateDock Unified. Public install and license copy lives in `README.md`.

## Architecture

One Windows 11 tray flyout covers **Apps**, **Windows**, and **Device**.

| Layer | Path | Role |
| --- | --- | --- |
| Flyout | `app/` | Tauri v2 + React. Native tray popover, plus a Vite browser preview of the same UI. |
| Rust shell | `app/src-tauri/` | Tray, flyout glass, state merge, WAU detection (`app/src-tauri/src/wau.rs`), Windows Update state (`app/src-tauri/src/windows.rs`). |
| Apps engine | `worker/` + `wau-mod/` | Prefer Winget-AutoUpdate when present (`updates.log`, Policies/local registry, `WAU_ListPath`). Leave `excluded_apps.txt` untouched. Silence native WAU toasts. Otherwise run the standalone Winget `SYSTEM` worker. Store apps use `winget upgrade --source msstore`, with a silent Store scan fallback. Microsoft 365 uses `OfficeC2RClient.exe /update user displaylevel=false forceappshutdown=false` and never closes Office. |
| Windows engine | `worker/WindowsUpdate.ps1` | Windows Update Agent COM, `RebootRequired` / `RebootPending`, `PauseUpdatesExpiryTime` (+24h for Defer 1 day), Active Hours. |
| Device engine | `worker/DeviceUpdate.ps1` | Detect `Win32_ComputerSystem.Manufacturer`. Dell → `dcu-cli.exe`. Lenovo → `LSUClient`. HP → `HPImageAssistant.exe`. Other vendors and VMs no-op. The Device section stays hidden unless a driver or firmware update is actively running. |
| Setup | `worker/Initialize-UpdateDock.ps1` | MSI deferred `SYSTEM` action. Creates `C:\ProgramData\UpdateDock` with ACLs, writes upgrade-safe `config.json`, registers the unified `SYSTEM` task, and cleans up on uninstall. |
| Installer | `app/src-tauri/wix/main.wxs` | WiX fragment used by Tauri (`bundle.windows.wix.template`). |

Runtime files: `C:\ProgramData\UpdateDock\state.json`, `windows-state.json`, `store-office-state.json`, `device-state.json`, `config.json`, `logs\`, `signals\`.

## UX and design (non-negotiable)

- Feel like built-in Windows 11. Everyday users, not IT consoles.
- English-only UI.
- Zero tech jargon in the flyout or tray: no KB numbers, app versions, `this week`, `Managed by IT`, WAU, C2R, UWP, BIOS codes, or package IDs.
- Hide failures completely from the flyout and tray icon. Log them on disk only. Never show red badges or error codes.
- Default Windows restart is quiet **Tonight** (outside active hours). No nagging at the end of updates.
- Open apps are deferred silently. Never kill processes. Never prompt the user to close them.
- **Defer 1 day** pauses Windows updates. **Resume** appears on hover (always visible on touch). Check now must not cancel a deferral. A pending restart stays **Restart tonight** even if deferral is turned on.
- **Restart now** appears in Settings only while a Windows restart is pending.

Visual DNA (`impeccable/distill` + native Windows 11):

- 268px wide, auto-height. Resting state is a **268×48** bar: Tela check, `Up to date`, Fluent refresh, Fluent gear. No `X today` count in the header.
- Active or expanded: split **Apps**, then **Windows**, then **Device** (only while a driver or firmware update is running) in the same card.
- Acrylic/Mica frosted glass, 8px corners, 1px inner highlight, no divider lines.
- Type: `"Segoe UI Variable Text", "Segoe UI", system-ui, sans-serif`. Sizes 13px / 11.5px. Weights 400 / 500. `tabular-nums`.
- Accent `#60CDFF` (dark) / `#0067C0` (light) on 4px progress bars with shimmer or indeterminate sweep.
- Follow OS Dark/Light. Browser preview has a Light/Dark pill.
- Tela marks: `emblem-default`, `emblem-downloads`, `emblem-synchronizing`, `emblem-warning`. Keep `LICENSES/Tela-GPL-3.0.txt`.
- Header actions use Microsoft Fluent UI System Icons (MIT): `ic_fluent_arrow_sync_20_regular`, `ic_fluent_settings_20_regular`, `ic_fluent_arrow_left_20_regular`. Keep `LICENSES/FluentUI-MIT.txt`.

Modern Web Guidance:

- `linear()` springs `--spring-flyout` and `--spring-check`, with `ease-out` declared first.
- Apply springs only to `scale` / `translate`, never `opacity`.
- `:root { interpolate-size: allow-keywords; }` and `block-size: 0 → auto` for drawers. Keep `aria-expanded` and `hidden` in sync.
- `@starting-style` plus `transition-behavior: allow-discrete` for flyout entry/exit.
- WCAG AA contrast, 2px `focus-visible` rings, `aria-live="polite"`, Escape closes the flyout, `prefers-reduced-motion` respected.

Settings (gear):

- Apps: Schedule — Automatic · Daily · Manual
- Apps: Include Store & Office — On · Off
- Windows: Check frequency — Daily · Weekly · Manual
- Quiet hours — 08:00–18:00 · 07:00–22:00 · Always ask
- Restarts — Tonight · Ask me · Automatic
- Defer updates — Off · 1 day
- Device: Drivers & firmware — Automatic · Off

## WiX MSI fragment

`app/src-tauri/wix/main.wxs` extends the Tauri v2 template.

Public properties (Secure):

- `APPENGINE` = `Auto` \| `WAU` \| `Standalone` (default `Auto`)
- `CHECKFREQUENCY` = `Daily` \| `Weekly` \| `Manual` (default `Daily`)
- `QUIETHOURS` = `08:00-18:00` \| `07:00-22:00` \| `AlwaysAsk` (default `08:00-18:00`)
- `RESTARTMODE` = `Tonight` \| `AskMe` \| `Automatic` (default `Tonight`)
- `AUTOSTART` = `1` \| `0` (default `1`)
- `UPDATESTORE` = `1` \| `0` (default `1`)
- `UPDATEOFFICE` = `1` \| `0` (default `1`)
- `UPDATEDRIVERS` = `1` \| `0` (default `1`)

Deferred custom actions, `Impersonate="no"`:

- Install/upgrade: `InitializeUpdateDock` runs `worker\Initialize-UpdateDock.ps1` with the public properties.
- Uninstall: `CleanupUpdateDock` when `REMOVE="ALL" AND NOT UPGRADINGPRODUCTCODE`.

Validate with `node scripts/validate-wix.mjs`. Bundle with `npm run tauri build -- --bundles msi` from `app/` on Windows.

## Build and test

```bash
node scripts/validate-schemas.mjs
node scripts/validate-wix.mjs

cd app
npm test
npm run build

cd src-tauri
cargo check
cargo test
```

Pester (PowerShell 5.1+ / pwsh):

```powershell
Invoke-Pester -Path worker/tests
Invoke-Pester -Path wau-mod/tests
```

Windows CI: `.github/workflows/windows-ci.yml` on `windows-latest` runs schema + WiX validation, `npm test`, `npm run build`, `cargo check`, `cargo test`, Pester, and the MSI bundle.

Browser preview:

```bash
cd app
npm install
npm run dev
```

Preview pills: Both updating, All updating, Apps + Restart tonight, Deferred 1 day, Silent failure, Up to date, Light/Dark.

Do not republish the web preview for docs-only changes.
