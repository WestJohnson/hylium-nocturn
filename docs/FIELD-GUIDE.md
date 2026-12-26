# Field guide · Hylium Nocturn

Commands below assume the repository root. The [agent setup reference](../Watchers/AGENT_SETUP.md) also works with the downloaded app.

## Menu bar and appearance

Click the Hylium Nocturn mark in the macOS menu bar to see Codex daily tokens and API equivalent, Codex and Claude plan usage, known local Hermes tokens and OpenRouter key usage. Click the readings to open Costs & limits (⌘U), Token activity (⌘T), or Providers. Local Working and Needs attention totals ignore the dashboard filters. Session time is separate from provider timestamps. The daily scan runs locally. Account limits come directly from signed-in clients, without a model prompt or a separate monitoring app.

Closing the window keeps the menu available; use Quit to exit completely. Hidden windows stop automatic polling. Opening the menu requests local updates in the background unless paused. Reopening reuses the account cache for up to a minute, or choose Refresh now to bypass it. This does not request an OpenRouter sync. Click the wordmark for shortcuts. Appearance is in Hylium Nocturn → Settings (⌘,) only. Nocturne is the default, with Aurora, Nebula and Moonlight available. The background and privacy setting persist across launches. Click a session, metric or chart for context. Mask labels before presenting your screen.

## Agent hub · this Mac and VPS

Press ⇧⌘C → **Integrations**. OpenClaw, Claude Code and Cursor are discovered on this Mac without installing anything. Add hooks to report live editor state, or copy a ready-to-use example for CrewAI, LangGraph, AutoGen, Python or Node.js. The [integration guide](../Watchers/INTEGRATIONS.md) and adapters ship in the app. The Mac scanner runs natively. Packaging and optional hooks need Python 3.9+; the full test suite also needs Node 20+.

    "dist/Hylium Nocturn.app/Contents/MacOS/AgentDashboardBlood" --integrations

This diagnostic prints only counts by source. In the hub, filter by location or integration, click Working now, or select a row for the timestamp and evidence. The hub's counts and reported tokens stay separate from the local Hermes/Codex session and billing totals.

### Optional servers

Choose Agent hub (⇧⌘C) → Add server to watch existing agent accounts through trusted, noninteractive SSH aliases. Review [the connection and heartbeat guide](../Watchers/README.md) first. No SSH watcher runs until an alias is saved. To launch without restoring watchers or checking online quotas, start the executable with `--local-only` (this does not remove previously saved aliases). The remote agent account needs Python 3.9+ with SQLite. Hylium Nocturn does not install a daemon, change server configuration or fold remote counters into local costs. Tests use synthetic workers and a local transport stub; no live connection is needed to run them.

## OpenRouter and local providers

Open **Token usage → Providers** or **Providers & OpenRouter** from the menu bar. The table works offline. It reads local Hermes metadata only while this page is in use, at most once a minute unless you press ⌘R. Select a provider to inspect input/output tokens, call counts, estimates, actual costs, coverage and last activity. `--providers` prints the same aggregate categories without names, account IDs, URLs or credentials. A dash means unavailable; in that diagnostic, `-1` means absent and `-2` means overflow.

- A session can use several providers. For each local store Hylium Nocturn reads `session_model_usage` records belonging to existing sessions, falling back to `sessions` only for sessions without a breakdown. It does not combine the two for one session. These are historical records, not unique sessions or daily totals. Only explicit billing provider labels are recognized, never endpoints or model-name guesses. Unknown labels collapse to Other; missing labels are Unattributed. Codex here means calls via the Codex provider in Hermes, not the separate Codex app.
- Tokens require both input and output. Cost columns sum available values only. Estimates require `cost_status=estimated` and can include subscription equivalents. An actual cost is separate, never added to an estimate. Model records default to zero even without a charge record; zero there needs an actual/reported status. Session fallback accepts an explicit numeric zero. Select a row to see how many records contributed.
- The **OpenRouter** card is a separate, optional snapshot for one API key, not an account balance or invoice. Its usage can overlap the table; never sum them. It shows provider-defined daily, weekly and monthly usage and the key's limit and remaining budget, if reported. Budget used is `(limit − remaining) / limit` for a positive limit. It does not account for other guardrails, organization budgets or separate BYOK counters.

For a one-time sync with Python 3.9+, use your trusted secrets manager to inject `OPENROUTER_API_KEY` into this command from the repository root. Never put the key itself on the command line.

    python3 -I -B Watchers/openrouter_sync.py

Only the helper contacts `https://openrouter.ai/api/v1/key`. The native dashboard does not read a key, launch the helper or poll OpenRouter. The helper writes a private snapshot at `~/Library/Application Support/Hylium/openrouter.json` containing only a version, capture time, micro-USD readings and reset interval. Press ⌘R in Providers to reread it. Rerun the helper to update it; after one hour the dashboard hides stale amounts until clicked. No credentials belong in this file, a shell argument or chat. Remove the snapshot if you no longer want it displayed.

See the [benchmark notes](../Blood/ECLIPSE-PERFORMANCE.md) for measurement scope and limitations.

## Hylium Nocturn usage and cost controls

Press Command-U or choose Token usage → Costs & limits. Activity respects the session scope; Costs & limits uses all local sessions and each client’s signed-in account, not a project filter. Use Command-K to mask titles and folder names. Motion runs on demand only (235–360 ms), disabled while paused, in Low Power Mode or with Reduce Motion. The bundle now ships as Hylium Nocturn.app. Quit the earlier edition before opening the new one.

- Daily usage comes from Codex token_count events, not thread lifetime counters. Hylium Nocturn reads local rollouts under ~/.codex/sessions and archived_sessions, including .jsonl.zst, on a background thread. Rollouts also contain conversations. Hylium Nocturn filters for usage metadata and does not display, log, or persist message text. Only retained history can be counted. The chart groups token usage by local calendar day. Cached input is already part of input. A gap is not evidence of zero use.
- The standard API equivalent applies per-model rates in Blood/native/Tariff.m to uncached input, cached input and output separately. Unknown prices are not zero. Estimates are not subscription spend or invoices; they exclude tier adjustments and discounts.
- Hermes reads session estimates only when marked estimated. Plan-included rows are excluded from the aggregate estimate; the inspector can show an included row’s equivalent separately. Recorded costs require an actual value. Cache and reasoning figures are separate from input + output. Do not sum estimates across sources. A dash does not mean zero.
- Opening the menu or Costs & limits can request account limits via Codex app-server (account/rateLimits/read) and the Claude Code stream control protocol (get_usage). Hylium Nocturn uses the installed clients’ own login, not an API token from your shell. The clients may contact their providers. Run --local-only to disable these checks. No persistent helper or unattended provider timer. Each client refreshes separately after five minutes on demand; failures back off for 90 seconds. Manual refresh has a 30-second cooldown. Readings expire at reset or after 30 minutes. A missing window is not a zero. The clients must be installed and signed in; unsupported client versions can fail closed.
- --meter explicitly performs both account checks and prints aggregates. --render-live DIR checks the live menu data path and produces masked screenshots, including usage figures. --render-qa DIR does not perform account checks. None of these options request inference or sync OpenRouter.

For a local, aggregate-only diagnostic (includes usage, costs, percentages and dates), run:

    "dist/Hylium Nocturn.app/Contents/MacOS/AgentDashboardBlood" --meter

### Reference only: the original SwiftUI edition (macOS 14+)

A local, native SwiftUI monitor for macOS 14 or newer. No account, server, package dependencies or external API. Build on a Mac with Xcode’s Swift toolchain selected:

    swift test
    ./Scripts/package.sh
    open "dist/Agent Dashboard.app"

For development, `swift run AgentDashboard` opens a window. The executable’s `--check` mode prints aggregate counts only. The app is ad-hoc signed for local use, not notarized or distributed.

## Read the overview

- Active bots appear first in the sidebar; their masked numbers stay fixed when activity changes. Working sessions come first, followed by attention items updated within 24 hours, then other recent activity. Click a metric to narrow the table, or select a source or bot on the left. Sessions sorts by recency. Needs attention includes stale records and historical errors, not just live incidents.
- Toggle Working (⌘L) in Overview or Sessions. In Needs attention, Last 24h filters on activity time relative to the current reading; turn it off to see history. Project selection (⌘P) puts working projects first. In Blood, use the native menu and type ahead. Project names are folder basenames and may combine similarly named folders. Privacy mode hides the picker and clears the project filter.
- Search (⌘F) covers visible names, projects, models, and status. In Blood, use ↑/↓ to select a row, Return to open, ↑/↓ to inspect adjacent sessions, Home/End or Page Up/Down to jump. Open a row for timing, status evidence, counters and linked sessions. Escape closes details. The eye (⌘K in Blood) hides task, agent, project and identifier fields for sharing; model and aggregate counters remain visible.
- Refresh (⌘R) or pause the five-second polling loop. Blood suspends automatic refresh while hidden, minimized or fully occluded and uses 15 seconds in Low Power Mode. It checks store and WAL timestamps and reuses unchanged data, retrying unchanged partial stores after a minute. Refresh forces a full read. Times reflect the last reading. Click the refresh indicator in the sidebar for source health. A dash means unknown. Missing sources do not contribute zeros to totals.
- Token usage shows available lifetime counters, grouped by local start day for the chart. An older session can accumulate usage today; the chart is not a daily consumption estimate. The live changes graph uses nondecreasing counters on matching IDs between consecutive readings while open; gaps, resets and new IDs do not supply deltas. Its 60 samples are memory-only. No price, plan quota or context occupancy is inferred.

## What counts as working

- OMH bots appear through the default Hermes store and real profile directories under `~/.hermes/profiles/`. A live `session_turn_leases` entry means a turn is running; an open subagent without a lease can also appear working for five minutes after activity. The inspector flags this inference. Past sessions include archived records; hidden titles and derived labels are suppressed. Only user-set or generated session names are eligible, not message text. Projects are repository or working-folder basenames, not a guessed task assignment.
- Codex uses non-archived `threads` in `~/.codex/state_5.sqlite`, latest-turn metadata in `thread_history_1.sqlite`, and goal status in `goals_1.sqlite`. An open turn needs evidence within ten minutes to count as working. A recorded item type is an activity hint, not proof the operation is still in progress. Thread names are used instead of prompt-derived titles. No turn record means Unknown. A session that ended with an error can still appear in Needs attention months later.
- This is a session monitor, not a process inspector. The local session list does not enumerate independent OMH board jobs without a Hermes session, remote machines, or custom home paths. Remote records appear separately in Agent hub. Format changes can leave some fields or sources unavailable.

## Data boundary

The dashboard reads local SQLite metadata with read-only handles. It does not request model inference or index conversations. Outside the viewer, [agent setup](../Watchers/AGENT_SETUP.md) can write approved configuration changes. For daily totals the Blood edition streams token events from local Codex rollouts as described above. No database copies or persistent timeline. The standard user home is used, not the launching process’s active profile. Manual labels and project basenames can still be sensitive: mask before sharing. Label screening is a precaution, not a guarantee against secrets someone puts in a name.

Debug-only `swift run AgentDashboard --render-qa .build/qa` exercises the SwiftUI hierarchy in an offscreen AppKit window using masked local readings, plus a deliberately disconnected test state. This requires a macOS GUI session; no screen-recording permission is needed. Tests use synthetic metadata only.
