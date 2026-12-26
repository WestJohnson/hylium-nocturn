# Hylium Nocturn · watch a VPS

The VPS feature in Agent hub is optional. With no saved aliases the app never starts SSH. You do not need to install a server, open an inbound service, create a token or share your key with Hylium Nocturn.

1. Use a trusted, direct SSH alias already set up on the Mac. The remote user should be the unprivileged account running the agents. Verify the server’s host key independently before using it. The alias should specify a non-interactive key identity; do not paste credentials into the app. Password prompts, proxy commands, password login, port and agent forwarding and control sockets are disabled. The launcher does not inherit SSH_AUTH_SOCK. Use only trusted SSH configuration, including any Match rules.
2. The remote login needs `python3` (3.9 or newer, standard library including SQLite). Hylium Nocturn streams the bundled `collect.py` to the fixed command `python3 -I -B -` over SSH. It does not install files. A dedicated restricted account must already have permission to run that command and read the intended metadata. Do not grant root or broaden permissions for the watcher.
3. Choose Agent hub (⇧⌘C) → Add server. Unpause the dashboard and turn off privacy mode to enter the alias. Enter the alias, not an address with a username or a shell command. Connect & watch saves the alias in this Mac’s app preferences and starts monitoring. Up to eight aliases; at most two simultaneous SSH jobs. No conversation messages, SSH output logs, or remote history are saved by the app.
4. Choose a server to filter. Click a worker for metadata, or Location status → its status for the last observation and errors. Remove watcher forgets that alias and local results; it does not change the remote machine. A request already in flight may finish, but the removed result is discarded.

### Timing and failures

Automatic polls run only with a visible, unpaused window: about once per minute per server. Refresh now requests a one-off check. An SSH job has a 10-second deadline and a 128 KiB output cap. Failed checks back off up to 15 minutes. A missing Python runtime, untrusted host key, inaccessible identity, extra login banner on stdout, clock skew or invalid JSON can prevent a reading. Check SSH and the remote clock independently; Hylium Nocturn deliberately discards SSH stderr. A failed connection marks old rows stale, not working. Timestamps are Unix seconds. Disconnected results do not enter the count of working agents. Remote totals never enter local cost or token accounting.

Only share non-sensitive labels. A remote machine can misreport its own activity. Treat metadata as untrusted and mask labels before screen sharing. Do not publish raw collector output: it can include worker labels, activity times and usage counters. Use synthetic fixtures for public examples.

### What gets reported

Hylium Nocturn checks the remote home for `.hermes/state.db`, `.hermes/profiles/*/state.db`, `.codex/state_5.sqlite` and optional `.codex/thread_history_1.sqlite` or `thread_history.sqlite`. It never needs the chat log. A source may be incomplete on an older schema. Active SQLite WAL stores are skipped if the collector cannot establish Linux Landlock write protection (supported architectures: x86-64 and arm64); never change database permissions or stop your agent to work around this. A connected server with no readable data reports limited coverage, not a measured zero. The result prioritizes active and recent problem rows and caps output at 128 agents. This is an activity view, not a complete accounting export.

Hylium Nocturn also detects OpenClaw session indexes and recent Claude Code and Cursor session files under the remote account. It does not open those conversations. See [Integrations](INTEGRATIONS.md) for live editor hooks, Python and Node workers, and CrewAI, LangGraph and AutoGen wrappers. Use the kit on the machine that runs the agent. Do not configure the Mac to use server paths.

### Custom workers

Each worker can publish a small UTF-8 JSON object to its own stable file in `~/.local/state/hylium/agents/*.json` (regular files, no symlinks, at most 8 KiB). Example format only, not live data:

```json
{"name":"Catalog worker","status":"working","updated":1767225600,"started":1767225550,"task":"Index catalog","project":"Search","model":"local","tokens":0}
```

Replace `updated` with the current integer Unix timestamp in seconds. Refresh it at least every few minutes and switch `status` to `finished`, `idle`, `blocked` or `error` when appropriate. Use an atomic file replacement to prevent torn reads. A `working` heartbeat older than ten minutes becomes stale. Only `updated` is required; omit unknown `tokens` instead of sending zero. `task` is an explicitly public custom label; never send prompts, commands, paths or credentials. Native agent task text is not exported. All files are owned by your worker, not written by Hylium Nocturn.
