# Contributing to Hylium Nocturn

A one-color patch is a good first contribution to this native macOS tech demo. Start with the [Aurora walkthrough](docs/THEMING.md). Small fixes and creative forks are welcome under the MIT license; keep the license and its notices when redistributing.

## Local checks

Use an Apple Silicon Mac with macOS 15+, Blood 0.0.23 (`blood --version`), Apple Command Line Tools, and static libzstd. Set `ZSTD_PREFIX` if the scripts need a different libzstd prefix. Packaging needs Python 3.9+; the full test script also needs Node 20+.

From the repository root, once the tools are installed:

```sh
(cd Blood && blood test)         # Blood engine tests
bash Scripts/test-blood.sh       # Blood check/lint/tests, native fixtures, watcher tests
bash Scripts/package-blood.sh    # dist/Hylium Nocturn.app
```

These checks don't require signing in to a provider or configuring a watcher. For appearance changes, also follow the [visual review checklist](docs/THEMING.md#visual-review). The Swift package is the earlier SwiftUI edition; `swift test` does not check the native Blood palette.

## Architecture map

| Start here | What it owns |
| --- | --- |
| [Blood/native/main.m](Blood/native/main.m), [Board.m](Blood/native/Board.m) | AppKit window and menu bar, native input, refresh scheduling, and the bridge into Blood. |
| [Blood/native/Data.m](Blood/native/Data.m), [Codex.c](Blood/native/Codex.c), [Hermes.c](Blood/native/Hermes.c) | Local SQLite metadata readers and cached snapshots. |
| [Blood/lib.blood](Blood/lib.blood), [actions.blood](Blood/actions.blood), [meter.blood](Blood/meter.blood) | Session filtering and sorting, interaction and refresh policy, and usage aggregation. |
| [Blood/view.blood](Blood/view.blood), [Paint.m](Blood/native/Paint.m), [Backdrop.m](Blood/native/Backdrop.m) | Blood emits layout, hits, and numbered color slots; AppKit draws primitives and resolves the active palette. |
| [Watchers/README.md](Watchers/README.md) | Optional watcher tooling, separate from the native theme path. |

## Feedback that helps

For an issue or patch, name the theme, view, macOS version, and window size. Give short reproduction steps, what you expected, what you saw, and which checks passed or were skipped. For a color change, include the old and new hex values and the exact UI element to compare. A cropped before/after pair made with synthetic data helps.

Keep reports free of live usage or cost readings, account or session IDs, private labels or paths, hostnames, credentials, and raw logs or database files. **⌘K masks labels, not all readings.** If you can't share a clean image, describe the affected element instead.
