# Hylium Nocturn menu and rendering checks

Start with the [isolated test environment](PERFORMANCE.md). Use the same fixture state and bitmap dimensions across builds. Keep the first unprimed operation separate from the warm distribution. Record the median, nearest-rank p95 and range for each operation.

## Menu and refresh

Use `Scripts/bench-menu.sh` for the native menu harness. Measure cached menu preparation, dashboard ranking, refresh and installation of unchanged records, and offscreen drawing independently. Menu preparation measures delegate work, not the time macOS takes to present the menu.

For the tracking-mode check, invalidate the test cache and observe the first background result in the menu event-tracking loop. Confirm that the cached view can appear without waiting for the reader. Repeat opens with a warm cache and check for redundant reads, leftover polling timers and footprint growth. A bounded loop is not a leak test.

Compare the hidden process separately. `Scripts/MenuGate.py` evaluates hidden memory and CPU alongside menu, card and overview timings. Use its expected input layout and units. A passing threshold does not imply every path improved.

## Offscreen checks

In a disposable GUI session with populated synthetic stores, use the packaged executable's `--render-qa` option with a private output directory. Check layout at each supported test size, loading and missing states, masked labels, keyboard navigation, hit targets, accessibility actions, motion, pause and window restoration. Test the system menu and a screen reader separately; offscreen draws cannot verify them.

**Treat captures as private.** The renderer reads local data as well as synthetic cases. Masking labels does not remove usage figures, timestamps or account state. Do not publish the capture directory or console logs. The separate `--render-live` mode can contact signed-in clients and is not part of this procedure.
