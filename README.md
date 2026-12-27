# UpdateDock Unified

One Windows 11 tray flyout for app updates, Microsoft Store, Microsoft 365, Windows Update, and Dell, Lenovo, or HP drivers and firmware.

The flyout stays quiet: everyday language, no failure badges, and a default restart of **Tonight**. Open apps are left running.

## Install

Download the latest installer:

[UpdateDock.msi](https://github.com/gryteklut/AllWindowsUpdates/releases/download/latest/UpdateDock.msi)

Or run this in an elevated PowerShell prompt:

```powershell
irm https://raw.githubusercontent.com/gryteklut/AllWindowsUpdates/main/install.ps1 | iex
```

Silent install:

```powershell
msiexec /i UpdateDock.msi /qn
```

Optional public properties:

| Property | Values | Default |
| --- | --- | --- |
| `APPENGINE` | `Auto` · `WAU` · `Standalone` | `Auto` |
| `CHECKFREQUENCY` | `Daily` · `Weekly` · `Manual` | `Daily` |
| `QUIETHOURS` | `08:00-18:00` · `07:00-22:00` · `AlwaysAsk` | `08:00-18:00` |
| `RESTARTMODE` | `Tonight` · `AskMe` · `Automatic` | `Tonight` |
| `AUTOSTART` | `1` · `0` | `1` |
| `UPDATESTORE` | `1` · `0` | `1` |
| `UPDATEOFFICE` | `1` · `0` | `1` |
| `UPDATEDRIVERS` | `1` · `0` | `1` |

Example:

```powershell
msiexec /i UpdateDock.msi /qn APPENGINE=Auto CHECKFREQUENCY=Daily QUIETHOURS=08:00-18:00 RESTARTMODE=Tonight AUTOSTART=1 UPDATESTORE=1 UPDATEOFFICE=1 UPDATEDRIVERS=1
```

## License

UpdateDock application code is MIT-licensed. See [`LICENSE`](LICENSE).

Tray and status icons come from the **Tela** icon theme, licensed under the GNU General Public License v3.0. The full license text is in [`LICENSES/Tela-GPL-3.0.txt`](LICENSES/Tela-GPL-3.0.txt). Upstream: [vinceliuice/Tela-icon-theme](https://github.com/vinceliuice/Tela-icon-theme).

Refresh, Settings, and Back icons come from **Microsoft Fluent UI System Icons**, licensed under the MIT License. The full license text is in [`LICENSES/FluentUI-MIT.txt`](LICENSES/FluentUI-MIT.txt). Upstream: [microsoft/fluentui-system-icons](https://github.com/microsoft/fluentui-system-icons).
