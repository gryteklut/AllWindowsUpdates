# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

## Stack

Delegated from the brief: Tauri v2 desktop shell, React + Vite flyout, PowerShell SYSTEM worker, WiX MSI, and a browser preview of the same flyout.

## Users

Everyday Windows 11 users who want apps, Microsoft Store, Microsoft 365, Windows, and device drivers kept current without learning update tools. They glance at the tray, open a small flyout, and go back to work. IT staff may install the MSI, but they are not the flyout audience.

## Product Purpose

UpdateDock Unified keeps installed apps, Store apps, Microsoft 365, Windows, and Dell/Lenovo/HP drivers and firmware up to date from one quiet system-tray flyout. Success is a machine that stays current while the person using it is never asked to interpret failures, codes, or restart decisions they did not need to make.

## Positioning

One native-feeling Windows 11 flyout that covers app updates (Winget-AutoUpdate when present, otherwise a standalone Winget worker), Microsoft Store, Microsoft 365, Windows Update, and Dell/Lenovo/HP drivers and firmware, with failures logged on disk and never shown.

## Operating Context

Used from the Windows 11 tray on a personal or work PC. The flyout is 268px wide, follows the OS light/dark theme, and is also previewed in a browser with a Windows 11 taskbar. Runtime data lives in `C:\ProgramData\UpdateDock`.

## Capabilities and Constraints

- English-only UI.
- User-facing copy never includes KB numbers, app version numbers, weekly counts, “Managed by IT”, WAU, or package IDs.
- Failures are written to disk for troubleshooting and never appear in the flyout or tray icon.
- Open apps are deferred silently; processes are never killed.
- Default Windows restart behavior is Tonight, outside active hours.
- Apps engine: detect WAU (`updates.log`, Policies/local registry, `WAU_ListPath`); leave `excluded_apps.txt` untouched; silence native WAU toasts; otherwise use the standalone Winget SYSTEM worker.
- Windows engine: Windows Update Agent COM, reboot-pending keys, pause expiry (+24h for a one-day deferral), and Active Hours.
- Store and Office updates appear in Apps with friendly names. Device stays hidden unless a driver or firmware update is running.
- MSI properties: `APPENGINE`, `CHECKFREQUENCY`, `QUIETHOURS`, `RESTARTMODE`, `AUTOSTART`, `UPDATESTORE`, `UPDATEOFFICE`, `UPDATEDRIVERS`.
- Inferred from the written brief because this run is a complete product specification: primary user, job, stack, and constraints were treated as confirmed.

## Brand Commitments

Product name: UpdateDock Unified. Tray and status marks are Kim’s chosen Tela emblems (`emblem-default`, `emblem-downloads`, `emblem-synchronizing`, `emblem-warning`), GPL-3.0, attributed in README and `LICENSES/Tela-GPL-3.0.txt`. Visual language is native Windows 11: Segoe UI Variable, 8px corners, frosted glass, accent `#60CDFF` / `#0067C0`.

## Evidence on Hand

Tela SVG/PNG emblems and GPL license from the attached icon set. No customer quotes, usage metrics, or production screenshots.

## Product Principles

1. Feel like a built-in Windows 11 surface, not an admin console.
2. Speak everyday language; hide every technical identifier from the flyout.
3. Stay quiet: no failure chrome, no nagging restart prompts, no killed apps.
4. One flyout for apps, Windows, and device updates, with settings behind a single gear.
5. Prefer automatic, deferred, and overnight behavior over asking.

## Accessibility & Inclusion

WCAG AA contrast in light and dark frosted glass, 2px focus-visible rings, `aria-live="polite"` for status, Escape closes the flyout, and `prefers-reduced-motion` is respected.
