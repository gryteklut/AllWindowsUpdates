# AGENTS.md

Internal notes for people and coding agents working on UpdateDock Unified. Public install and license copy lives in `README.md`.

## Architecture

One Windows 11 tray flyout covers **Apps**, **Windows**, and **Device**.

| Layer | Path | Role |
| --- | --- | --- |
| Flyout | `app/` | Tauri v2 + React. Native tray popover, plus a Vite browser preview of the same UI. |
| Rust shell | `app/src-tauri/` | Tray, flyout glass, state merge, WAU detection (`app/src-tauri/src/wau.rs`), Windows Update state (`app/src-tauri/src/windows.rs`). |
| Apps engine | `worker/` + `wau-mod/` | Prefer Winget-AutoUpdate when present (`updates.log`, Policies/local registry, `WAU_ListPath`). Leave `excluded_apps.txt` untouched. Silence native WAU toasts. Otherwise run the standalone Winget `SYSTEM` worker plus the unprivileged user-scope worker. Store apps use `winget upgrade --source msstore`, with a silent Store scan fallback. Microsoft 365 uses `OfficeC2RClient.exe /update user displaylevel=false forceappshutdown=false` and never closes Office. |
| Windows engine | `worker/WindowsUpdate.ps1` | Windows Update Agent COM, `RebootRequired` / `RebootPending`, `PauseUpdatesExpiryTime` (+24h for Defer 1 day), Active Hours. |
| Device engine | `worker/DeviceUpdate.ps1` | Detect `Win32_ComputerSystem.Manufacturer`. Dell → `dcu-cli.exe`. Lenovo → `LSUClient`. HP → `HPImageAssistant.exe`. Other vendors and VMs no-op. The Device section stays hidden unless a driver or firmware update is actively running. |
| Setup | `worker/Initialize-UpdateDock.ps1` | MSI deferred `SYSTEM` action. Creates `C:\ProgramData\UpdateDock` with ACLs, writes upgrade-safe `config.json`, registers the unified `SYSTEM` task and the limited `UpdateDock-UserWorker` logon task, writes the `HKLM\...\Run` autostart entry when AutoStart is on, and cleans up on uninstall. Tray autostart uses only that Run value so a leftover `UpdateDock-Tray` logon task cannot spawn a second icon. The repeating trigger omits `RepetitionDuration`; `[TimeSpan]::MaxValue` becomes `P99999999DT23H59M59S`, which Task Scheduler rejects. |
| Installer | `app/src-tauri/wix/main.wxs` | WiX fragment used by Tauri (`bundle.windows.wix.template`). |

Runtime files: `C:\ProgramData\UpdateDock\state.json`, `windows-state.json`, `store-office-state.json`, `device-state.json`, `user-scope-state.json`, `user-scope-request.json`, `circuit-breaker.json`, `config.json`, `logs\`, `signals\` (including `user-settings.json`), `mods\`, `list-cache\`, `WebView2\`.

## Standalone worker hardening

The standalone path is meant to be quieter and more reliable than Winget-AutoUpdate on real Windows 11 machines. Failures, skips, cooldowns, and pre-flight holds stay in logs and state files. The flyout remains success-only and jargon-free.

Helpers live in `worker/UpdateDock.Hardening.ps1`, dot-sourced by `UpdateDock.Common.psm1`. `UpdateDock.Worker.ps1` runs as `SYSTEM`. `UpdateDock.UserWorker.ps1` runs unelevated in the logged-on user session. Worker scripts are UTF-8 with BOM so Windows PowerShell 5.1 can parse localized winget text; a UTF-8 file without BOM is read as the ANSI code page and can fail on characters such as `█` or `à`.

### Discovery and winget resolution

- `Find-UpdateDockWinget` enumerates `Microsoft.DesktopAppInstaller_*` under Program Files WindowsApps, parses the folder version as `[version]` (so `1.10` beats `1.9`), prefers the current architecture (`x64`, `arm64`, or `neutral`), checks `Get-AppxPackage -AllUsers Microsoft.DesktopAppInstaller`, and accepts a candidate only after `winget --version` succeeds within 20 seconds. Non-SYSTEM callers may also use the LocalAppData alias and PATH.
- When `Find-UpdateDockWinget` returns `$null`, `Repair-UpdateDockWinget` registers or provisions Desktop App Installer if it is already on disk, then tries `Repair-WinGetPackageManager -AllUsers -Force -Latest` with a bounded timeout. Setup calls it once; the SYSTEM worker retries at most once per 24 hours.
- Upgrade discovery prefers `Microsoft.WinGet.Client` / `Get-WinGetPackage` when that module is installed.
- The CLI fallback sets UTF-8 console output, asks for `--include-unknown`, retries without that flag on older winget builds, and runs `winget source update --accept-source-agreements` when the output or HRESULT looks like a stale or broken source. Every winget upgrade also passes `--accept-package-agreements`.
- Worker check-status strings stay ASCII (`Checking apps...`) so Windows PowerShell 5.1 cannot write mojibake into `state.json`.
- The table parser finds columns from localized headers (English, Norwegian, German, and similar), ignores spinner and progress lines, keeps `Unknown` installed versions, and drops truncated IDs that end in `…` or `...`.

### Dual scope

- The `SYSTEM` worker upgrades machine-scope packages with `--scope machine`.
- Typical per-user apps (Slack, Discord, Spotify) and packages discovered as user scope are written to `user-scope-request.json`. Visual Studio Code is not assumed to be user-scope, because many installs are machine-wide.
- After the `SYSTEM` mutex is released, the worker starts `UpdateDock-UserWorker`. That task also runs at logon as `Users` / Limited and upgrades with `--scope user`. Open apps are left running.

### Install supervision

- Each installer has a watchdog (default 15 minutes, `policy.installTimeoutMinutes`). On timeout the worker kills the process tree, including children, and continues the queue.
- Exit-code classes:
  - `0` success
  - `3010` / `1641` and winget reboot HRESULTs (`0x8A150109`–`0x8A15010B`) success, then `windows-state.json` becomes `restart_tonight`
  - `1618` exponential backoff retry
  - `-1978335189` (`UPDATE_NOT_APPLICABLE`) and `-1978335212` (`NO_APPLICABLE_INSTALLER`) skipped, with a 24 hour hold so they do not retry every cycle
  - three consecutive failures open a 24 hour per-package circuit breaker in `circuit-breaker.json`
- WAU-compatible hooks: `mods\<AppId>-preinstall.ps1` and `mods\<AppId>-installed.ps1` under ProgramData or the worker folder. Hooks have a 60 second timeout. A failed preinstall skips that package only. Built-in silent open-app deferral still runs first. User processes are never killed.

### Pre-flight, concurrency, and trust boundaries

- Metered networks skip downloads unless the user clicks Refresh (`check_now`).
- Battery below `policy.batterySkipBelow` (default 20%) skips firmware, driver, and other heavy installs.
- One named mutex, `Global\AllWindowsUpdatesWorkerMutex`, covers both workers. Acquire uses `WaitOne`; release and dispose run in `finally`.
- Package IDs from config, registry lists, and remote lists must match `^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$` and must not contain `..`. Policy wildcards may also use `*` and `?`.
- Remote `ListPath` and `centralConfigUrl` values must be HTTPS. `http://` is rejected. Offline fetches fall back to `list-cache\` or `central-config-cache.json`.
- Logs rotate at 1 MB and prune after 30 days.
- `state.json` and sibling JSON files still write through a unique temp file plus replace, with retries if a reader briefly holds the destination.

## Review findings

### Pass 1 — architectural audit

The previous standalone worker already sorted DesktopAppInstaller folders with `[version]`, wrote state atomically, and deferred open apps. It still lost to WAU-class field failures in these places:

- `winget.exe` was not architecture-aware, was not proven with `--version`, and did not heal stale sources.
- Table parsing assumed English `Id` / `Version` / `Available` headers and kept truncated IDs.
- Discovery ignored `Microsoft.WinGet.Client` and `--include-unknown`.
- `SYSTEM` had no safe user-scope path for per-user apps.
- A hung installer could block the queue forever. Exit `3010` was treated as failure. `1618` was not retried. Not-applicable HRESULTs could be retried every cycle.
- There was no metered-network or low-battery guard, no single-instance mutex, no package-ID allowlist, no HTTPS rule for remote lists, no log cap, and no standalone `mods\` hooks.

Pass 1 implemented the upgrades listed above and kept the flyout unchanged.

### Pass 2 — adversarial self-review

Pass 2 re-read the new worker against Windows PowerShell 5.1, races, and injection:

- No `??`, `?:`, `ForEach-Object -Parallel`, or `ConvertFrom-Json -AsHashtable`. HTTPS fetches use `Invoke-WebRequest -UseBasicParsing`.
- `exit` inside `try` would skip `finally` on Windows PowerShell 5.1, so both workers `return` and release the mutex in `finally`. The user-scope task starts only after the `SYSTEM` mutex is released.
- `winget --version` now uses the same watchdog as installs, so a wedged App Installer binary cannot stall resolution.
- Older winget builds that reject `--include-unknown` fall back to the classic query.
- Visual Studio Code was removed from the hard-coded user-scope list so machine-wide installs still upgrade as `SYSTEM`. A machine upgrade that returns not-applicable is handed to the user worker.
- Skip HRESULTs now take the 24 hour hold. The earlier pass treated skip as a non-failure that could be rediscovered immediately.
- Central-config overlay cannot turn `killRunningApps` back on.
- Log and mod paths are resolved with a package-ID allowlist plus an “inside this directory” check, so `..\` cannot escape `logs\` or `mods\`.
- HTTP `ListPath` values are ignored; HTTPS lists use the local cache when the network is down.
- Linux Pester cannot observe Win32 exit `1618` because POSIX statuses are 8-bit, so the retry loop is tested through `Invoke-UpdateDockRetryableAction` with synthetic 1618 results.

UI files were not changed in this sprint.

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

Install custom actions use `Impersonate="no"`. Immediate Type 34 actions can expand MSI properties, but they run while the execute sequence is still being built, before deferred `InstallFiles` copies scripts. Deferred Type 34 `ExeCommand` lines do not expand `[CustomActionData]` or `[INSTALLDIR]`.

- `WriteInstallProps` is an immediate VBScript action that writes the public MSI properties to `%SystemRoot%\Temp\UpdateDock-install.json`. PowerShell `-Command` text cannot carry `@{...}` here: Windows Installer strips `{ }` when the braces contain `[PROPERTY]` references.
- Install/upgrade: deferred `InitializeUpdateDock` runs after `InstallFiles` from `Directory="INSTALLDIR"` with `-File worker\Initialize-UpdateDock.ps1`. `System64Folder` must be declared under `WindowsFolder` for the property writer.
- Uninstall: deferred `CleanupUpdateDock` runs before `RemoveFiles` when `REMOVE="ALL" AND NOT UPGRADINGPRODUCTCODE`, while the worker script is still on disk.
- Bundle worker scripts with `"../../worker/": "worker/"` so they install to `Program Files\UpdateDock\worker`. A list entry of `../../worker` is rewritten by Tauri to `_up_/_up_/worker`.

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

Windows CI: `.github/workflows/windows-ci.yml` on `windows-latest` runs schema + WiX validation, `npm test`, `npm run build`, `cargo check`, `cargo test`, PowerShell syntax checks, and Pester. MSI bundling, `worker/Test-LiveMsiSmoke.ps1` (silent install, artifact/ACL/task checks, live worker, upgrade-safe config, uninstall), and rolling `latest` Release publishing run only from `.github/workflows/release-msi.yml` via `workflow_dispatch`. The Windows Update Pester check accepts a live scan status (`updating`, `restart_tonight`, `deferred`) on `windows-latest`, because the runner can have pending updates; Linux still expects the quiet `up_to_date` fallback when the agent is unavailable.

Browser preview:

```bash
cd app
npm install
npm run dev
```

Preview pills: Both updating, All updating, Apps + Restart tonight, Deferred 1 day, Silent failure, Up to date, Light/Dark.

Do not republish the web preview for docs-only changes.
