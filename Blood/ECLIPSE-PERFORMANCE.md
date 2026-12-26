# Hylium Nocturn usage and account checks

Use [isolated synthetic stores](PERFORMANCE.md) and stub provider clients. Keep daily aggregation, pricing, plan availability and menu delivery separate. These checks require no real account data or credentials.

## Daily usage and pricing

- Generate plain and compressed rollout fixtures with known request increments. Include repeated cumulative totals, a day boundary, missing fields and a truncated final record.
- Independently compare cumulative deltas with per-request counters. Count cached input as part of input, not additional tokens. Add output only once and check the partial-scan indicator when records are incomplete.
- Apply the bundled model tariffs to the fixture requests using integer monetary units. Compare the result with the displayed standard API equivalent. This is an estimate, not a subscription charge or invoice. Discounts, service tiers and missing history can change comparisons.

## Account and menu behavior

Exercise valid, missing, stale, malformed and timed-out responses with the native fixtures. Confirm that an unavailable window is not shown as zero and that each reset belongs to the correct window. Keep daily Codex usage, lifetime Hermes counters and OpenRouter key usage separate; the scopes may overlap.

Time initial local scanning separately from warm indexed reads and the delivery of a background result to the menu. Measure client startup and response handling separately from idle resource use. Do not add overlapping timings or interpret stub response time as provider latency.

## Output safety

`--check` and `--providers` report local aggregates. `--meter` and `--render-live` can invoke signed-in clients and expose usage or quota information. Do not use these live modes for fixture verification. Keep snapshots, logs and images private even when labels are masked. Publish the method and acceptance criteria, not personal readings or machine details.
