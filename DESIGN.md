# Design

UpdateDock Unified is a Windows 11 tray flyout. The visual world is native, quiet, and small.

## Surface

- Width: 268px. Resting height: 48px. Active height grows with content.
- Corner radius: 8px.
- Type: `"Segoe UI Variable Text", "Segoe UI", system-ui, sans-serif`.
- Sizes: 13px body, 11.5px secondary. Weights: 400 and 500.
- Numerals: `tabular-nums`.
- No internal divider lines. Sections separate with whitespace.

## Color

| Token | Dark | Light |
| --- | --- | --- |
| Accent / progress | `#60CDFF` | `#0067C0` |
| Text | `#FFFFFF` | `#1A1A1A` |
| Secondary | `#D5DBE3` | `#3A4350` |
| Glass | `rgba(32,32,32,0.78)` | `rgba(249,249,249,0.78)` |

Progress bars are 4px tall with a 4px radius. Installing uses a liquid shimmer; unknown progress uses an indeterminate sweep.

## States

- Resting: Tela check, “Up to date”, Fluent refresh, Fluent gear. The header has no today count.
- Split: **Apps**, then **Windows**, then **Device** when a driver or firmware update is running, in the same glass card.
- Settings: Fluent gear opens everyday choices inside the same 268px flyout. Fluent back returns to the flyout.
- Failures never change the tray icon or flyout copy.

## Motion

Springs (`--spring-flyout`, `--spring-check`) apply only to `scale` and `translate`. Opacity uses `ease-out`. Drawers use `interpolate-size` and `block-size: 0 → auto`. `prefers-reduced-motion` disables animation.

## Preview

The browser preview places the flyout above a Windows 11 taskbar on a Bloom-colored wallpaper, with scenario pills for Both updating, All updating, Apps + Restart tonight, Deferred 1 day, Silent failure, Up to date, and Light/Dark.
