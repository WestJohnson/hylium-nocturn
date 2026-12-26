# Theming Hylium Nocturn

## First patch: change Aurora’s accent

1. Open [`themeInk` in `Blood/native/Backdrop.m`](../Blood/native/Backdrop.m#L12-L39). The rows are Nocturne (`0`, the default), Aurora (`1`), Nebula (`2`), and Moonlight (`3`), as defined by [`themeName`](../Blood/native/Backdrop.m#L3-L10).
2. In the [Aurora row](../Blood/native/Backdrop.m#L18-L19), replace `0x93E0E9` with `0xA8DFFF` for a cooler accent. This is `rgb[1][6]`: slot `6` is accent, while the next value, `0x94E5BC`, is Working. Change only that one RGB literal; don't reorder slots or change the default theme.
3. Look for the new color in Aurora’s Settings preview and selected tile outline ([`ThemeTile`](../Blood/native/Settings.m#L9-L34)), and in the keyboard selection stripe on a session row ([`Canvas.box` in `panels.blood`](../Blood/panels.blood#L141-L149)). The Working gutter should still use slot `7`.

Blood’s [`Canvas`](../Blood/view.blood#L6-L17) passes slot numbers to AppKit. [`paint`](../Blood/native/Paint.m#L123-L133) selects the board’s theme; [`ink`](../Blood/native/Paint.m#L9-L18) resolves the slot. Aurora’s background lighting is separate, in [`drawBoardBackdrop`](../Blood/native/Backdrop.m#L316-L336); don’t retune it for this patch. Keep new colors readable: [the design notes](../DESIGN.md) aim for 4.5:1 on text and 3:1 on marks. Keep status text and icons as well as color.

## Visual review

From the repository root, after the [test and package steps](../CONTRIBUTING.md#local-checks), generate the showcase images:

```sh
bash Scripts/showcase.sh .build/showcase
```

- Compare before and after at **1020 × 650** and **1250 × 790** points. Check Aurora’s accent against the rail, panels, and selected row; use Nocturne as an unchanged control. Check for clipped labels and make sure focus and Working still look distinct.
- For an interactive check, quit any running copy and launch `"dist/Hylium Nocturn.app/Contents/MacOS/AgentDashboardBlood" --local-only`. Open **Hylium Nocturn → Settings…** (⌘,), select Aurora, then return to the session list and use ↑/↓ to move the selection if rows are available. Check the tile’s hover and selected states. `--local-only` skips restoring saved watchers and checking online quotas, but still reads local metadata.
- Share only reviewed, synthetic before/after crops. Don’t publish screenshots of live readings, even with labels masked: the native `--render-qa` path also reads local data. If there are no rows, report the keyboard selection check as skipped rather than borrowing a live capture.
