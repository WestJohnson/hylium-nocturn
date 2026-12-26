"""Hylium v1: isolated Python 3.9+ stdin program. No network or persistent state."""
from contextlib import contextmanager
from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import sys
import time


MAX_AGENTS = 128
MAX_BYTES = 128 * 1024
BEAT_BYTES = 8192
STATUSES = {"working", "blocked", "error", "idle", "finished", "stale", "unknown"}
ATTENTION = {"blocked", "error", "stale"}
NOW = int(time.time())
DEADLINE = time.monotonic() + 2.5
HOME = Path(os.environ.get("HOME", ""))
USER_NAMES = {s.casefold() for s in (HOME.name, os.getenv("USER"), os.getenv("LOGNAME"), "root") if s}
# Labels are display data, never free-form text or fragments extracted from rejected inputs.
UNSAFE = re.compile(
    r"password|passwd|secret|api[ _-]?key|token|bearer|auth|cookie|credential|private[ _-]?key|"
    r"sk-|gh[pousr]_|github_pat_|akia|xox[baprs]-|[a-z0-9_-]{32}|[a-z0-9]{24}|"
    r"(?:^| )--|^(?:sudo|sh|bash|zsh|env|curl|wget|ssh|scp|git|rm|cat|echo|ls|cd|"
    r"python[0-9.]*|pip[0-9.]*|node|npm|docker|kubectl|chmod|export|make|go|cargo)(?: |$)", re.I)


def label(value):
    if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}", value):
        return None
    if UNSAFE.search(value) or ".." in value or value.endswith((" ", ".")):
        return None
    if USER_NAMES.intersection(value.lower().split()):
        return None
    return value


def opaque(*parts):
    return hashlib.sha256(b"\0".join(os.fsencode(p) for p in parts)).hexdigest()[:32]


def timestamp(value, scale=1, latest=NOW + 60):
    if type(value) in (int, float) and scale <= value < 32503680000 * scale:
        seconds = int(value / scale)
        if latest is None or seconds <= latest:
            return seconds
    return None


def tokens(value):
    if type(value) is int and 0 <= value < 1 << 63:
        return value
    return None


def agent(key, source, name, status, updated, started, model, project, count, task=None):
    return dict(id=key, source=source, name=name, status=status, updated=updated, started=started,
                model=label(model), project=project, task=label(task), tokens=tokens(count))


def priority(row):
    updated = row["updated"] or 0
    recent = row["status"] in ATTENTION and NOW - 86400 <= updated <= NOW
    rank = 0 if row["status"] == "working" else 1 if recent else 2
    return rank, -updated, row["id"]


def check_path(path, directory=False):
    """Reject links in every component, including the store root and dangling sidecars."""
    if not path.is_absolute() or ".." in path.parts:
        raise ValueError("unsafe path")
    for parent in reversed(path.parents):
        if not stat.S_ISDIR(parent.lstat().st_mode):
            raise ValueError("not directory")
    info = path.lstat()
    if directory:
        if not stat.S_ISDIR(info.st_mode):
            raise ValueError("not directory")
    elif not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        raise ValueError("not regular")
    return info


SOURCES = {'openclaw':'OpenClaw', 'claude':'Claude Code', 'cursor':'Cursor', 'crewai':'CrewAI',
           'langgraph':'LangGraph', 'autogen':'AutoGen', 'node':'Node.js', 'python':'Python', 'custom':'Custom'}


def session_key(source, session):
    digest = hashlib.sha256(session.encode('utf-8', 'replace')).hexdigest()
    return opaque(source, f'{source}-{digest}.json')


def read_object(path, limit):
    info = check_path(path)
    if not 0 < info.st_size <= limit:
        raise ValueError("size")
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as stream:
        if not os.path.samestat(info, os.fstat(fd)):
            raise ValueError("file changed")
        raw = stream.read(limit + 1)
    if len(raw) != info.st_size:
        raise ValueError("size changed")
    return json.loads(raw.decode("utf-8"))


def heartbeat(path):
    data = read_object(path, BEAT_BYTES)
    if not isinstance(data, dict) or type(data.get("updated")) is not int:
        raise ValueError("missing updated")
    updated = timestamp(data["updated"])
    if not updated:
        raise ValueError("bad timestamp")
    status = data.get("status")
    if not isinstance(status, str) or status not in STATUSES:
        status = "unknown"
    if status == "working" and updated <= NOW - 600:
        status = "stale"
    started = data.get("started")
    source = data.get('source')
    if not isinstance(source, str) or source not in SOURCES:
        source = 'custom'
    if source in ('claude','cursor','openclaw'):
        return agent(opaque(source,path.name), source, SOURCES[source], status, updated,
                     timestamp(started, latest=updated) if type(started) is int else None, None, None, None)
    return agent(opaque(source, path.name), source, label(data.get("name")) or SOURCES[source],
                 status, updated, timestamp(started, latest=updated) if type(started) is int else None,
                 data.get("model"), label(data.get("project")), data.get("tokens"), data.get("task"))


ROW_LIMIT = 512
DB_ERRORS = (OSError, ValueError, sqlite3.Error, OverflowError)


def project(raw):
    if not isinstance(raw, str) or not raw.startswith("/") or "\0" in raw:
        return None
    path = Path(os.path.normpath("/" + raw.lstrip("/")))
    if path == HOME or path.parent in (Path("/home"), Path("/Users")):
        return None
    return label(path.name)


def sidecar(path, suffix):
    try:
        return check_path(path.with_name(path.name + suffix))
    except FileNotFoundError:
        return None


@lru_cache(maxsize=1)
def readonly_wal_allowed():
    """Even mode=ro can update the WAL read marks in a writable -shm.

    On common Linux VPS architectures, deny this collector process write,
    creation and unlink access before allowing SQLite to open an active WAL.
    No privileges, global policy changes or helper binaries. Fail closed where
    the kernel or container does not support the Landlock ABI.
    """
    if sys.platform != "linux" or os.uname().machine not in ("x86_64", "aarch64"):
        return False
    try:
        import ctypes
        libc = ctypes.CDLL(None)
        # Linux UAPI: landlock_create_ruleset, landlock_restrict_self,
        # PR_SET_NO_NEW_PRIVS, and WRITE_FILE | REMOVE_FILE | MAKE_REG.
        create, restrict, no_new_privs = 444, 446, 38
        denied = ctypes.c_uint64((1 << 1) | (1 << 5) | (1 << 8))
        fd = libc.syscall(create, ctypes.byref(denied), ctypes.sizeof(denied), 0)
        if fd < 0:
            return False
        try:
            return (libc.prctl(no_new_privs, 1, 0, 0, 0) == 0 and
                    libc.syscall(restrict, fd, 0) == 0)
        finally:
            os.close(fd)
    except (ImportError, AttributeError, OSError):
        return False


@contextmanager
def database(path):
    info = check_path(path)
    wal, shm = sidecar(path, "-wal"), sidecar(path, "-shm")
    if info.st_size < 100 or sidecar(path, "-journal") or bool(wal) != bool(shm):
        raise ValueError("unsafe store")
    # As in Guard.m, never let a read create missing WAL sidecars. Immutable
    # alone is NOT sufficient on a live WAL: it ignores all uncheckpointed turns.
    uri = path.as_uri() + "?mode=ro"
    if not wal or not wal.st_size:
        uri += "&immutable=1"
    elif shm.st_size < 32768 or wal.st_size < 32 or not readonly_wal_allowed():
        raise ValueError("unsafe WAL")
    if time.monotonic() >= DEADLINE:
        raise TimeoutError
    db = sqlite3.connect(uri, uri=True, timeout=0.05, isolation_level=None)
    budget = 2000

    def stop():
        nonlocal budget
        budget -= 1
        return budget <= 0 or time.monotonic() >= DEADLINE

    try:
        db.set_progress_handler(stop, 1000)
        db.row_factory = sqlite3.Row
        if hasattr(db, "setlimit"):
            db.setlimit(sqlite3.SQLITE_LIMIT_LENGTH, 1024 * 1024)
        db.execute("PRAGMA query_only=ON")
        db.execute("PRAGMA trusted_schema=OFF")
        db.execute("PRAGMA temp_store=MEMORY")
        db.execute("PRAGMA cache_size=-512")
        db.execute("BEGIN")
        yield db
    finally:
        db.close()


def columns(db, table):
    # Never run a view or a virtual table disguised as one of our sources.
    if not db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name=? "
                      "AND sql LIKE 'CREATE TABLE %'", (table,)).fetchone():
        return set()
    return {row[1].lower() for row in db.execute("PRAGMA table_info(" + table + ")")}


def projection(cols, names, numbers):
    # Table/column identifiers come only from the fixed allowlists below. Do not
    # materialize oversized strings, payload columns, titles or prompts in Python.
    fields = []
    for key in names.split():
        expr = "NULL"
        if key in cols:
            if key in numbers:
                test = f"typeof({key}) IN ('integer','real')"
            else:
                test = f"typeof({key})='text' AND length(CAST({key} AS blob))<=4096"
            expr = f"CASE WHEN {test} THEN {key} END"
        fields.append(f"{expr} AS {key}")
    return ", ".join(fields)


def bounded(db, query, snapshot, params=()):
    for i, row in enumerate(db.execute(query + " LIMIT ?", (*params, ROW_LIMIT + 1))):
        if i == ROW_LIMIT:
            snapshot.warnings += 1
            break
        yield row


def leases(db, snapshot):
    cols = columns(db, "session_turn_leases")
    if not {"conversation_id", "acquired_at", "expires_at"} <= cols:
        snapshot.warnings += 1
        return None
    found = {}
    fields = projection(cols, "conversation_id acquired_at expires_at", {"acquired_at", "expires_at"})
    query = (f"SELECT {fields} FROM session_turn_leases WHERE expires_at > 0 "
             "AND expires_at < 32503680000 ORDER BY expires_at DESC")
    for key, start, end in bounded(db, query, snapshot):
        expires = timestamp(end, latest=None)
        if key and expires:
            found.setdefault(key, (timestamp(start, latest=NOW + 300), expires))
    return found


def hermes_status(row, ended, active, acquired, expires, has_leases):
    if expires > NOW and (not ended or (acquired or 0) > ended):
        return "working"
    reason = row["end_reason"] or ""
    words = set(re.findall(r"[^\W\d_]+", reason.lower()))
    if words & {"failed", "failure", "error", "crash", "crashed", "timeout"}:
        return "error"
    if "blocked" in words:
        return "blocked"
    if ended or (tokens(row["archived"]) or 0) > 0:
        return "finished"
    if expires:
        return "stale"
    if row["source"] == "subagent" and active and active >= NOW - 300:
        return "working"
    return "idle" if has_leases else "unknown"


def hermes(db, path, snapshot):
    cols = columns(db, "sessions")
    if "id" not in cols:
        raise ValueError("missing sessions")
    if not {"started_at", "last_activity_at", "ended_at"} <= cols:
        snapshot.warnings += 1
    turns = leases(db, snapshot)
    fields = projection(cols, "id source model git_repo_root cwd end_reason started_at last_activity_at "
                        "ended_at archived input_tokens output_tokens",
                        {"started_at", "last_activity_at", "ended_at", "archived", "input_tokens", "output_tokens"})
    # Keep live leases visible even when many newer completed rows crowd the window.
    live = [key for key, (_, expires) in (turns or {}).items() if expires > NOW]
    order = "id IN (" + ",".join("?" for _ in live) + ") DESC, " if live else ""
    order += "last_activity_at DESC, ended_at DESC, started_at DESC, id"
    profile = str(path.relative_to(HOME))
    name = "Hermes" if path.parent == HOME / ".hermes" else "Hermes " + opaque(profile)[:6]
    for row in bounded(db, f"SELECT {fields} FROM sessions ORDER BY {order}", snapshot, live):
        key = row["id"]
        if not key:
            snapshot.warnings += 1
            continue
        acquired, expires = (turns or {}).get(key, (None, 0))
        start, active, ended = (timestamp(row[k], latest=NOW + 300)
                                for k in ("started_at", "last_activity_at", "ended_at"))
        updated = max(filter(None, (start, active, ended, acquired)), default=None)
        status = hermes_status(row, ended, active, acquired, expires, turns is not None)
        a, b = tokens(row["input_tokens"]), tokens(row["output_tokens"])
        total = a + b if a is not None and b is not None else None
        folder = project(row["git_repo_root"]) or project(row["cwd"])
        yield agent(opaque("hermes", profile, key), "hermes", name, status, updated, start,
                    row["model"], folder, total)


ITEM_TIME = ("SELECT CASE WHEN typeof(created_at_ms) IN ('integer','real') THEN created_at_ms END "
             "FROM thread_items WHERE thread_id=? AND turn_id=? "
             "ORDER BY rollout_ordinal DESC LIMIT 1")


def codex_turns(history, keys):
    cols = columns(history, "thread_turns")
    if not {"thread_id", "status", "rollout_ordinal"} <= cols:
        raise ValueError("missing history")
    fields = projection(cols, "turn_id status started_at completed_at", {"started_at", "completed_at"})
    query = (f"SELECT {fields} FROM thread_turns WHERE thread_id=? "
             "ORDER BY rollout_ordinal DESC, started_at DESC LIMIT 1")
    items = {"thread_id", "turn_id", "rollout_ordinal", "created_at_ms"} <= columns(history, "thread_items")
    if items:
        plan = history.execute("EXPLAIN QUERY PLAN " + ITEM_TIME, ("", ""))
        items = not any(row[3].startswith("SCAN") for row in plan)
    for key in keys:
        turn = history.execute(query, (key,)).fetchone()
        if turn:
            turn_id, status, started, completed = turn
            item_time = None
            if status == "inProgress" and items and turn_id:
                latest = history.execute(ITEM_TIME, (key, turn_id)).fetchone()
                if latest:
                    item_time = timestamp(latest[0], 1000)
            yield key, (status, timestamp(started), timestamp(completed), item_time)


def history_for(folder, keys, snapshot):
    # The native store is versioned; also recognize the unversioned layout.
    for filename in ("thread_history_1.sqlite", "thread_history.sqlite"):
        try:
            with database(folder / filename) as history:
                return dict(codex_turns(history, keys))
        except FileNotFoundError:
            continue
        except DB_ERRORS:
            snapshot.warnings += 1
            break
    return {}


def codex(db, path, snapshot):
    cols = columns(db, "threads")
    if "id" not in cols:
        raise ValueError("missing threads")
    if not {"created_at", "updated_at", "archived"} <= cols:
        snapshot.warnings += 1
    fields = projection(cols, "id created_at updated_at model cwd tokens_used",
                        {"created_at", "updated_at", "tokens_used"})
    where = " WHERE coalesce(archived,0)=0" if "archived" in cols else ""
    query = f"SELECT {fields} FROM threads{where} ORDER BY updated_at DESC, id"
    threads = {}
    for row in bounded(db, query, snapshot):
        key = row["id"]
        if not key or not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", key) or key in threads:
            snapshot.warnings += 1
            continue
        threads[key] = row
    turns = history_for(path.parent, threads, snapshot) if threads else {}
    for key, row in threads.items():
        state, start, end, item = turns.get(key, (None, None, None, None))
        updated = max(filter(None, (timestamp(row["updated_at"]), start, end, item)), default=None)
        if state == "inProgress":
            status = "working" if updated and updated > NOW - 600 else "stale"
        else:
            status = {"completed": "finished", "interrupted": "idle", "failed": "error"}.get(state, "unknown")
        yield agent(opaque("codex", key), "codex", "Codex", status, updated, timestamp(row["created_at"]),
                    row["model"], project(row["cwd"]), row["tokens_used"])


class Snapshot:
    def __init__(self):
        self.rows = []
        self.warnings = 0
        self.stores = 0
        self.remaining = 16384

    def entries(self, directory, limit):
        try:
            check_path(directory, directory=True)
            with os.scandir(directory) as files:
                for i, entry in enumerate(files):
                    if i >= limit or self.remaining <= 0 or time.monotonic() > DEADLINE:
                        self.warnings += 1
                        break
                    self.remaining -= 1
                    yield Path(entry.path)
        except FileNotFoundError:
            return
        except (OSError, ValueError, RuntimeError):
            self.warnings += 1

    def store(self, path, reader):
        try:
            with database(path) as db:
                # A late sqlite failure invalidates the whole store, not its siblings.
                rows = list(reader(db, path, self))
        except FileNotFoundError:
            return
        except DB_ERRORS:
            self.warnings += 1
            return
        self.stores += 1
        seen = set()
        for row in rows:
            if row["id"] in seen:
                self.warnings += 1
                continue
            seen.add(row["id"])
            self.rows.append(row)

    def integrations(self):
        # Keep hook identity stable across the metadata-only and live views.
        rows = {}
        def record(row):
            old = rows.get(row['id'])
            if old is None or (row['updated'] or 0) > (old['updated'] or 0):
                rows[row['id']] = row

        def recent(path, source, session):
            try:
                updated = timestamp(check_path(path).st_mtime)
                if updated and updated >= NOW - 7*86400 and session:
                    record(agent(session_key(source, session), source, SOURCES[source], 'unknown',
                                 updated, None, None, None, None))
            except FileNotFoundError:
                pass
            except (ValueError, OSError):
                self.warnings += 1

        agents = HOME / '.openclaw/agents'
        folders = [agents / 'main']
        folders.extend(p for p in self.entries(agents, 1024) if p.name != 'main')
        for folder in folders:
            if folder.name.startswith('.'):
                continue
            try:
                sessions = read_object(folder / 'sessions/sessions.json', 4*1024*1024)
                if not isinstance(sessions, dict):
                    raise ValueError('index')
                self.stores += 1
                for i, item in enumerate(sessions.values()):
                    if i >= 1024 or self.remaining <= 0 or time.monotonic() > DEADLINE:
                        self.warnings += 1
                        break
                    self.remaining -= 1
                    if not isinstance(item, dict) or not isinstance(item.get('sessionId'), str) or not item['sessionId']:
                        self.warnings += 1
                        continue
                    updated = timestamp(item.get('updatedAt'), 1000)
                    started = timestamp(item.get('startedAt'), 1000)
                    ended = timestamp(item.get('endedAt'), 1000)
                    updated = max(started or 0, updated or 0, ended or 0) or None
                    status = item.get('status')
                    state = status if isinstance(status,str) and status in STATUSES else 'unknown'
                    if item.get('abortedLastRun') is True or status in ('failed','error','aborted','killed','timeout','timed_out'):
                        state = 'error'
                    elif status != 'blocked' and (ended or status in ('done','completed','success','succeeded','ok')):
                        state = 'finished'
                    elif status == 'running':
                        state = 'working'
                    if state == 'working' and (not updated or updated <= NOW - 600):
                        state = 'stale'
                    count = item.get('totalTokens') if item.get('totalTokensFresh',True) is True else None
                    model = item.get('model')
                    record(agent(session_key('openclaw',item['sessionId']), 'openclaw', 'OpenClaw', state,
                                 updated, started, None if model==item['sessionId'] else model, None, count))
            except FileNotFoundError:
                continue
            except (OSError, ValueError, RuntimeError):
                self.warnings += 1

        for project in self.entries(HOME / '.claude/projects', 128):
            if project.name.startswith('.'):
                continue
            for path in self.entries(project, 512):
                if path.suffix == '.jsonl':
                    recent(path, 'claude', path.stem)
        for project in self.entries(HOME / '.cursor/projects', 128):
            if project.name.startswith('.'):
                continue
            for path in self.entries(project / 'agent-transcripts', 512):
                if path.name.startswith('.'):
                    continue
                if path.suffix in ('.txt', '.jsonl'):
                    recent(path, 'cursor', path.stem)
                elif not path.suffix:
                    for child in self.entries(path, 64):
                        if child.suffix == '.jsonl':
                            recent(child, 'cursor', child.stem)
        for workspace in self.entries(HOME / '.cursor/chats', 128):
            if workspace.name.startswith('.'):
                continue
            for chat in self.entries(workspace, 512):
                if not chat.name.startswith('.'):
                    recent(chat / 'store.db', 'cursor', chat.name)

        # Hook events describe actual state, unlike modification timestamps.
        for path in self.entries(HOME / '.local/state/hylium/agents', 4096):
            if path.suffix == '.json' and not path.name.startswith('.'):
                try:
                    row = heartbeat(path)
                    rows[row['id']] = row
                except (OSError, ValueError, RuntimeError):
                    self.warnings += 1
        self.stores += bool(rows)
        self.rows.extend(rows.values())

    def collect(self):
        if sys.platform == "linux":
            # Python 3.9/3.10 lack sqlite3.setlimit; bound hostile SQLite
            # allocations and in-memory sorts for this stdin process as well.
            import resource
            soft, hard = resource.getrlimit(resource.RLIMIT_AS)
            limit = 192 * 1024 * 1024
            if soft == resource.RLIM_INFINITY or limit < soft:
                resource.setrlimit(resource.RLIMIT_AS, (limit, hard))
        check_path(HOME, directory=True)
        self.integrations()
        self.store(HOME / ".hermes/state.db", hermes)
        self.store(HOME / ".codex/state_5.sqlite", codex)
        for profile in self.entries(HOME / ".hermes/profiles", 32):
            self.store(profile / "state.db", hermes)

    def output(self):
        rows = sorted(self.rows, key=priority)[:MAX_AGENTS]
        warnings = self.warnings + int(not self.stores) + int(len(self.rows) > MAX_AGENTS)
        while True:
            data = dict(v=1, captured=NOW, warnings=warnings, agents=rows)
            encoded = json.dumps(data, separators=(",", ":")).encode("utf-8") + b"\n"
            if len(encoded) <= MAX_BYTES:
                return encoded
            rows.pop()
            warnings += 1


if __name__ == "__main__":
    snapshot = Snapshot()
    try:
        snapshot.collect()
    except Exception:
        # No exception text (including file names and sqlite diagnostics) crosses the wire.
        snapshot.warnings += 1
    sys.stdout.buffer.write(snapshot.output())