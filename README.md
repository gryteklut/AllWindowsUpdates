# UpdateDock Unified

One quiet Windows 11 tray flyout for app updates and Windows Update. Everyday language only. Failures stay in logs on disk and never appear in the flyout or tray icon.

The UI is English-only.

## What you see

The flyout is 268px wide with native Windows 11 frosted glass.

- **Up to date** collapses to a calm 48px bar: a check mark, optional `2 today`, refresh, and settings.
- When something is installing, the same card splits into **Apps** and **Windows**.
- Settings stay behind the gear: app schedule, Windows check frequency, quiet hours, restarts, and a one-day deferral.
- The default Windows restart is **Tonight**, outside quiet hours. Open apps are deferred silently and never closed.

## Architecture

| Layer | Path | Role |
| --- | --- | --- |
| Flyout | `app/` | Tauri v2 + React tray popover. The same UI runs as a Vite browser preview with a Windows 11 taskbar. |
| Apps engine | `worker/` + `wau-mod/` | Detects an existing Winget-AutoUpdate install (`updates.log`, Policies/local registry, `WAU_ListPath`). Leaves `excluded_apps.txt` untouched and silences native toasts. Falls back to a standalone Winget `SYSTEM` worker. |
| Windows engine | `worker/WindowsUpdate.ps1` | Reads Windows Update Agent COM, `RebootRequired` / `RebootPending`, `PauseUpdatesExpiryTime` (+24h for a one-day deferral), and Active Hours. |
| State | `C:\ProgramData\UpdateDock\` | `state.json`, `windows-state.json`, `config.json`, and logs. |
| Installer | `app/src-tauri/wix/` | Single WiX `.msi` with public properties and a deferred `SYSTEM` setup action. |

MSI properties:

| Property | Values | Default |
| --- | --- | --- |
| `APPENGINE` | `Auto` · `WAU` · `Standalone` | `Auto` |
| `CHECKFREQUENCY` | `Daily` · `Weekly` · `Manual` | `Daily` |
| `QUIETHOURS` | `08:00-18:00` · `07:00-22:00` · `AlwaysAsk` | `08:00-18:00` |
| `RESTARTMODE` | `Tonight` · `AskMe` · `Automatic` | `Tonight` |
| `AUTOSTART` | `1` · `0` | `1` |

`worker/Initialize-UpdateDock.ps1` creates ProgramData with ACLs, writes `config.json` only when it is missing, registers the unified `SYSTEM` task, and removes ProgramData on uninstall when `REMOVE="ALL" AND NOT UPGRADINGPRODUCTCODE`.

## Icons

Kim chose the **Tela** icon theme for this project:

- `emblem-default` — up to date
- `emblem-downloads` — installing
- `emblem-synchronizing` — tray while updating
- `emblem-warning` — reserved status mark, unused in the user-facing flyout

Tela is licensed under the GNU General Public License v3.0 by Vincélius. The full license text is in [`LICENSES/Tela-GPL-3.0.txt`](LICENSES/Tela-GPL-3.0.txt). Upstream: [vinceliuice/Tela-icon-theme](https://github.com/vinceliuice/Tela-icon-theme).

UpdateDock application code is MIT-licensed. See [`LICENSE`](LICENSE).

## Web preview

```bash
cd app
npm install
npm run dev
```

Preview pills: **Both updating**, **Apps + Restart tonight**, **Deferred 1 day**, **Silent failure**, **Up to date**, and **Light/Dark**.

## Windows desktop

Requirements: Windows 11, WebView2, Node.js 22, Rust stable, Winget.

```powershell
cd app
npm install
npm run tauri dev
```

Build the MSI:

```powershell
cd app
npm run tauri build -- --bundles msi
```

## CI

`.github/workflows/windows-ci.yml` runs on `windows-latest`: JSON schema validation, WiX template checks, `npm test`, `npm run build`, `cargo check`, `cargo test`, Pester, and the `.msi` bundle.
