<p align="center">
  <a href="docs/media/Nocturn.mp4"><img src="docs/media/preview.gif" alt="Hylium Nocturn — an animated tour of the native macOS agent monitor" width="100%"></a>
</p>

# Hylium Nocturn

**Which agent is still working, which one needs you, and how much of your plan is left?** Open the menu bar for the short answer. Click a row for the evidence.

[**Download for Mac ↗**](../../releases/latest) · [Watch the 30-second film](docs/media/Nocturn.mp4) · [Agent setup](Watchers/AGENT_SETUP.md) · [Make a theme](docs/THEMING.md) · [Give feedback](../../issues)

Native macOS · Apple Silicon · macOS 15+ · Blood + AppKit · MIT

![Overview with active sessions, status labels, projects and token counts](docs/media/Overview.png)

*The tour and screenshots use fictional sessions drawn by the real app renderer. The dashboard itself never fills an empty account with demo data.*

## Try it in a minute

1. Open **Releases** on this repository. Download `Hylium-Nocturn-1.1.1-macOS-arm64.zip` and `SHA256SUMS` to the same folder. In that folder run `shasum -a 256 -c SHA256SUMS` and check the ZIP reports `OK`.
2. Unzip and move **Hylium Nocturn.app** to Applications before installing hooks. Open it and look for the winged H in your menu bar. The Mac app needs no Blood compiler or separate monitoring app.
3. Press **⌘L** to focus on working sessions. Hit **Return** on a row and use the arrow keys to inspect its neighbors. **⌘K** hides labels, but not usage totals or model names.

> **Distribution note:** This community tech demo is ad-hoc signed, not Developer ID signed or notarized. macOS may block a downloaded copy. Verify what you downloaded and follow [Apple’s guidance](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac) only if you trust it, or build from source below. Don't turn off Gatekeeper. The checksum checks file integrity, not publisher identity.

Want to keep even account lookups off? Launch from Terminal instead of Finder:

```sh
open -a 'Hylium Nocturn' --args --local-only
```

Quit any running copy first. This mode disables online plan checks and restoration of saved SSH watchers. Normal mode can query your installed, signed-in Codex and Claude clients when you open usage views. Nocturn doesn't submit a model prompt for these readings.

## One glance, then the details

<table>
<tr><td width="41%"><img src="docs/media/Glance.png" alt="Menu card with daily usage and quota resets"></td>
<td><strong>Keep your editor in front.</strong><br><br>See today's Codex input and output, API-equivalent cost, available Codex and Claude usage windows, Hermes lifetime tokens and optional OpenRouter key usage. Click a reading to see its source and age.<br><br>A dash means no reading. A measured zero stays zero. A plan that reports only a weekly window won't magically acquire a five-hour limit.</td></tr>
</table>

### Find the session that needs you

Working sessions sort first. **Needs attention** separates blocked, stale and failed work from idle sessions. Narrow it to the last day, filter by project with **⌘P**, or search with **⌘F**. Open a session to see its timing, model, usage and why it got that status. A project name is a folder label, not proof of a task assignment.

![Inspector showing the selected session and its evidence](docs/media/Detail.png)

### Read the meter without counting the same tokens twice

**⌘T** opens activity. **⌘U** opens costs and limits. Daily Codex totals come from retained token events, including compressed rollouts. Cached input is already inside input. The session chart instead groups lifetime counters by start date. They're different questions.

| Reading | What it tells you |
| --- | --- |
| Standard API equivalent | An estimate at the bundled per-model prices, not a bill. No price is guessed for unknown models. |
| Actual cost | A recorded amount where the source provides one. Never added to an estimate for the same work. |
| Plan usage | What signed-in clients report, with reset and freshness information. No CodexBar cache required. |
| OpenRouter | Local provider breakdown plus an optional, separately synced snapshot for one key. These can overlap. |

![Cost and plan usage view with individual readings](docs/media/Costs.png)

<details><summary>See the activity view</summary>

![Token activity and trends](docs/media/Usage.png)

</details>

## Let an agent do the setup

Choose **Hylium Nocturn → Agent setup… → Copy agent instructions**. Paste into a trusted local agent that can run commands on this Mac, then add your request. For example:

> Check what's already reporting. Show me the smallest change to add Cursor without disturbing my current hooks. Wait for approval, verify the change with a real task, and tell me how to undo it.

The bundled CLI and MCP server run on demand with Python 3.9+. The MCP server speaks over standard input and output, not a listening port. It exposes read and preview tools by default. Writes require enabling write tools, reviewing a plan and applying it with its current digest. The digest catches stale edits; it isn't consent. Never paste keys, login tokens or settings backups into a chat.

```sh
tool='/Applications/Hylium Nocturn.app/Contents/MacOS/AgentDashboardBlood'
"$tool" --agent doctor
"$tool" --agent guide cursor
"$tool" --agent mcp-config
```

[Setup protocol and rollback](Watchers/AGENT_SETUP.md) · [Adapter examples](Watchers/INTEGRATIONS.md) · [SSH requirements](Watchers/README.md)

![Agent hub showing several different reporting sources](docs/media/AgentHub.png)

| Source | How it connects | What to expect |
| --- | --- | --- |
| OMH / Hermes, Codex | Automatic, read-only local store discovery | Session and turn metadata, usage where available, evidence for current status |
| OpenClaw | Local session indexes | Explicit status, timestamps and available context usage |
| Claude Code, Cursor | Recent file metadata; optional lifecycle hooks | File activity alone never proves an agent is working. Add hooks for live state. |
| CrewAI, LangGraph, AutoGen AgentChat | Wrap an existing call with the Python adapter | Run status and supported usage counters; no framework dependency in the viewer |
| Python, Node.js, other tools | Small reporters or a JSON heartbeat | Explicit labels and counters only. Refresh working heartbeats at least once a minute. |
| VPS workers | Direct, trusted SSH alias and remote Python 3.9+ | Read-only collector over SSH; no daemon to deploy. Up to eight hosts. |

Agent hub (**⇧⌘C**) keeps remote and custom counters separate from local billing. Nocturn monitors work; it doesn't launch agents or control their decisions. [Read the field guide](docs/FIELD-GUIDE.md) for data boundaries, status rules, shortcuts and troubleshooting.

## Why Blood?

This started with a SwiftUI dashboard and a question: **how little work can a monitor do when nothing changes?** The original edition is still in `Sources/` so you can compare the approaches.

Blood compiles the ranking, counters, keyboard actions, animation timing and layout into a static library. The host gives it flat session records and draws through AppKit. C reads SQLite metadata. Objective-C owns macOS windows, file access and caches. The main dashboard doesn't need a web view, JavaScript runtime or resident Python process.

The language is part of the experiment. The practical savings come from doing less: reuse unchanged stores, update the daily rollup incrementally, stop polling a hidden window and end animations when they settle. See [how to benchmark it](Blood/PERFORMANCE.md) rather than taking a universal speed claim on faith.

## Change the atmosphere

Nocturne is the default. **Settings → Appearance** also offers Aurora, Nebula and Moonlight. Try a new palette, redraw the crest or build a view around the metric you wish you had.

| Aurora | Nebula |
| --- | --- |
| ![Aurora theme](docs/media/Aurora.png) | ![Nebula theme](docs/media/Nebula.png) |

## Build from source

On an Apple Silicon Mac, install Apple's command-line tools, [**Blood 0.0.23**](https://github.com/anomalyco/blood/releases/tag/v0.0.23), Python 3.9+ and a static build of Zstandard (`brew install zstd`). Set `ZSTD_PREFIX` to the prefix containing `include/zstd.h` and `lib/libzstd.a` if it isn't `/opt/homebrew`. Swift generates icon assets; the main app does not link SwiftUI.

<details><summary>Install the pinned Blood compiler or reproduce the release zstd build</summary>

Only needed for building, not for running the app. Review the [upstream installer](https://github.com/anomalyco/blood/blob/v0.0.23/tools/install/install.sh) before executing it. In an empty working directory:

```sh
curl -fsSLO https://raw.githubusercontent.com/anomalyco/blood/v0.0.23/tools/install/install.sh
# Inspect install.sh before continuing.
sh install.sh --version 0.0.23
export PATH="$HOME/.blood/bin:$PATH"
```

If your Homebrew archive targets a newer macOS version, build the pinned static library in a separate directory instead. Skip the `brew --prefix` export below when using this prefix.

```sh
curl -fLsS -o zstd-1.5.7.tar.gz https://github.com/meta/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz
printf '%s\n' 'eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3  zstd-1.5.7.tar.gz' | shasum -a 256 -c - && tar -xzf zstd-1.5.7.tar.gz
MACOSX_DEPLOYMENT_TARGET=15.0 make -C zstd-1.5.7/lib libzstd.a
export ZSTD_PREFIX="$PWD/zstd15"
mkdir -p "$ZSTD_PREFIX/lib" "$ZSTD_PREFIX/include"
cp zstd-1.5.7/lib/libzstd.a "$ZSTD_PREFIX/lib/"
cp zstd-1.5.7/lib/zstd.h zstd-1.5.7/lib/zstd_errors.h "$ZSTD_PREFIX/include/"
```

</details>

```sh
# From the repository root
blood --version
export ZSTD_PREFIX="${ZSTD_PREFIX:-$(brew --prefix zstd)}"
./Scripts/package-blood.sh
open "dist/Hylium Nocturn.app"
```

For the full test suite add Node.js 20+ and use a Mac with a graphical login. The SwiftUI reference tests need Xcode's Swift toolchain.

```sh
./Scripts/test-blood.sh
(cd Blood && blood test --release)
python3 -B Watchers/test_kit.py
python3 -B Watchers/test_agent_bundle.py
swift test
```

`bash Scripts/showcase.sh .build/showcase` renders the fictional examples after packaging. **Don't publish your own `--render-qa` captures**: those use local data, even with labels masked.

## Make it yours

This is a functional tech demo. Use it daily, take it apart, build a theme, or adapt it for an agent we haven't met yet. A small bug report with a fictional example is as welcome as a pull request. Tell us what you expected, what you saw and which status you couldn't trust.

[Contributing](CONTRIBUTING.md) · [Theme guide](docs/THEMING.md) · [Privacy and security](SECURITY.md) · [MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
