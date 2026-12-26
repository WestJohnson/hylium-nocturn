# Hylium Nocturn performance checks

Use the same synthetic Hermes and Codex stores for both builds in a disposable macOS account. Include known, missing and zero counters and keep the stores unchanged during the comparison. Use the same optimization settings, display scale and window sizes. Do not sign in, restore watchers or copy a real profile into the test account.

## Metadata reads

`Scripts/Compare.py` runs the packaged executables with `--check` under `/usr/bin/time -l`. Pass the path to a previous Blood app bundle to compare it with `dist/Hylium Nocturn.app`. The probe reads local stores, so run it only in the isolated account. Confirm both sources are healthy and investigate any mismatch in aggregate counters or state before interpreting timings.

Warm up each build, alternate the run order and report the median, range and upper percentile. Keep metadata read time, whole-process wall time and peak footprint separate. Fresh processes do not guarantee a cold filesystem cache. This test does not measure time to a visible window, optional account reads or rendering. The comparison script checks aggregate agreement and applies a latency regression allowance.

## Hidden resource use

Use `Scripts/Measure.swift` with separate, idle QA bundles. Confirm that the test identifiers select local-only operation. The probe starts a hidden instance, allows it to settle, samples process resource use and terminates the test instance. Never point it at a copy in use.

Compare per-launch medians and ranges. Physical footprint is the memory charged to the process; resident size can include shared pages. Divide CPU time and interrupt wakeups by actual elapsed time. `Scripts/FootprintGate.py` checks that the candidate's hidden footprint and CPU ranges fall below the baseline ranges. Overlapping ranges do not establish an improvement.

Test launch while hidden separately from hiding an existing window. Check that restoring the window preserves selection, filters and scroll position, and that hidden views do not keep refreshing. These checks do not establish foreground performance, battery life or long-term memory stability.

See [menu and rendering checks](NOCTURNE-PERFORMANCE.md) and [usage and account checks](ECLIPSE-PERFORMANCE.md). Keep raw logs, captures, application bundles and local paths out of public reports.
