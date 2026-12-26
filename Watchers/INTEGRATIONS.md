# Hylium Nocturn · Agent hub

Open **Agent hub** (⇧⌘C) → **Integrations**. Use **Show kit & guide** to find the portable files next to this guide. The hub works without adding any SSH servers. To monitor a VPS, set up the integration on the server as the same unprivileged user your SSH alias logs in as, then use **Add server** on the Mac. Nothing needs to listen on a port. No agent API keys go into Hylium Nocturn.

For guided setup, choose **Copy agent instructions** and paste into a trusted local assistant. See [Agent setup](AGENT_SETUP.md) for the CLI, MCP, approval flow and undo.

## What appears automatically

- **OpenClaw** — the default `~/.openclaw/agents/*/sessions/sessions.json` indexes. Hylium Nocturn uses session state and timestamps when supplied. Context tokens are the most recent fresh context measurement, not billable or lifetime totals. Session keys, channel details and message bodies are never displayed.
- **Claude Code** — recent project session files under `~/.claude/projects/`.
- **Cursor** — recent `agent-transcripts` metadata under `~/.cursor/projects/` and per-chat `store.db` metadata under `~/.cursor/chats/`. Web-only/cloud agents that never create local session metadata or hooks are not visible.

For Claude Code and Cursor, discovery checks names and modification dates only, without opening transcripts or chat databases. A recent file (within seven days) is not proof of active work, so its status is **Unknown** until a hook reports. Nonstandard data roots need hooks or an explicit heartbeat. Agent labels may be hidden by privacy mode. Select a row for the timestamp, status evidence and counters, or use **All locations** to filter by tool or host.

## Live editor status

On this Mac, leave the app in its final location. Choose **Copy hooks** for your editor, review the JSON and merge the events into the existing hooks object. For existing events, append only the new entries. Do not replace unrelated settings, add the same command twice or grant new permissions. Claude Code uses `~/.claude/settings.json`; Cursor uses `~/.cursor/hooks.json`. Restart the client and accept normal project trust prompts only for trusted projects. If you move the app, copy the hooks again. Keep generated commands and configuration private: they contain the installation path, which can include a username.

On another computer or a VPS, copy **hooks.py** to a permanent, private directory on that computer, then generate the fragment there:

    python3 -I -B hooks.py --config claude
    python3 -I -B hooks.py --config cursor

The hook runs Python 3.9+ locally. Only status, timestamps, a fixed label and a hashed session identity are needed. Commands, prompts and replies are not recorded. To disconnect, remove just the Hylium Nocturn entries from the editor’s configuration and restart it. An event-driven client may go stale during a long silent operation; it is not treated as running indefinitely.

## Workers and frameworks

Copy `hylium.py` or `hylium.cjs` next to your entry point. No package install, network or service is needed for the reporter itself. The examples replace the existing call, not a second invocation. `crew`, `inputs`, `graph`, `state`, `team`, `task` and work functions refer to your existing code.

### CrewAI

```python
from hylium import watch

with watch("Research", source="crewai") as agent:
    result = agent.kickoff(crew, inputs=inputs)
```

### LangGraph

```python
from hylium import watch

with watch("Graph", source="langgraph") as agent:
    result = agent.invoke(graph, state)
```

### AutoGen AgentChat

```python
from hylium import watch

async def run_team(team, task):
    with watch("Team", source="autogen") as agent:
        return await agent.run(team, task=task)
```

### Custom Python

```python
from hylium import watch

with watch("Indexer") as agent:
    agent.update(task="Indexing")
    result = index_catalog()
```

### Custom Node.js

```js
const { watch } = require('./hylium.cjs');

async function runWorker() {
  return watch('Indexer', async agent => {
    agent.update({ task: 'Indexing' });
    return indexCatalog();
  });
}
```

For async Python, use `await agent.kickoff_async(crew, inputs=inputs)` or `await agent.ainvoke(graph, state)`. For LangGraph streaming, keep the watch open through iteration and append `agent.callback()` to your existing callback list. A completed invocation means the wrapper returned, not necessarily that a graph has no human review pending. The AutoGen adapter targets AgentChat `run`, not legacy 0.2 or `run_stream`. CrewAI streaming and Flows are not metered by the kickoff adapter.

Python reports deduplicated CrewAI usage deltas when available, LangChain model callbacks for LangGraph, and usage on returned AgentChat messages. These are not invoices. Internal or external model calls may be missed. Automatic placeholder zeros and missing usage stay unavailable. Explicit totals are cumulative for one run: `agent.update(tokens=0)` or `agent.update({tokens: 0})` reports a genuine zero. Do not pass prompts, exception strings, keys or customer names as labels. Use stable short names, not one name per invocation. Python separates overlapping runs. For concurrent Node workers with identical labels pass distinct stable IDs as the third argument, for example `{ id: 'worker-2' }`. Node reuses an existing file and limits new slots to 256. Both reporters pulse once per minute during work. The Node event loop must be free to run timers.

## Verification and privacy

Hylium Nocturn reads regular JSON heartbeat files (at most 8 KiB) in `~/.local/state/hylium/agents/`. An existing worker can still write `name`, `status`, and integer Unix `updated` seconds; optional `started`, `task`, `model`, `project` and `tokens` add detail. Use atomic writes and private permissions. Working events older than ten minutes become stale. Old status files can remain after a worker is disconnected. The dashboard never edits or deletes them. Snapshots are capped at 128 rows per location; activity and recent issues come first. Hub tokens stay separate from local session totals to avoid double counting.

Open the hub while your worker runs; click Refresh now if necessary. Automatic checks run while visible and unpaused, approximately every 10 seconds on this Mac and every minute for servers. A menu open can also refresh local metadata. Keep diagnostic output private even when it contains only counts. For a local count-only diagnostic, run the app’s `Contents/MacOS/AgentDashboardBlood` executable with `--integrations`. If nothing appears, confirm the client uses the expected home directory, the interpreter is on the client’s PATH and the hook config still points to the file. Never weaken permissions to enable monitoring.
