"""Publish one heartbeat for any local worker. Python 3.9+, no dependencies or network.

    publish(home, {"id": "nightly-1", "name": "Nightly", "status": "working"}, confirm=True)

Previews unless confirm=True. Labels are public display text: an unsafe one is refused,
never trimmed. Errors and results never contain an id, a label or a path.
"""
from contextlib import ExitStack, suppress
import errno
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import time

__all__ = ["publish"]

MAX_SLOTS = 128  # The collector shows at most 128 agents...
MAX_ENTRIES = 4096  # ...from the first 4096 directory entries...
BEAT_BYTES = 8192  # ...of at most 8 KiB each.
LOCK_SECONDS = 2
STATUSES = ("working", "blocked", "error", "idle", "finished")
ACTIVE = ("working", "blocked")
LABELS = ("name", "project", "model", "task")
FIELDS = {"id", "status", "tokens", *LABELS}

# Keep UNSAFE and the label() rules identical to collect.py; test_pulse.py compares them.
UNSAFE = re.compile(
    r"password|passwd|secret|api[ _-]?key|token|bearer|auth|cookie|credential|private[ _-]?key|"
    r"sk-|gh[pousr]_|github_pat_|akia|xox[baprs]-|[a-z0-9_-]{32}|[a-z0-9]{24}|"
    r"(?:^| )--|^(?:sudo|sh|bash|zsh|env|curl|wget|ssh|scp|git|rm|cat|echo|ls|cd|"
    r"python[0-9.]*|pip[0-9.]*|node|npm|docker|kubectl|chmod|export|make|go|cargo)(?: |$)", re.I)


def label(value, home):
    if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}", value):
        return None
    if UNSAFE.search(value) or ".." in value or value.endswith((" ", ".")):
        return None
    names = (home.name, os.getenv("USER"), os.getenv("LOGNAME"), "root")
    if {s.casefold() for s in names if s}.intersection(value.lower().split()):
        return None
    return value


def validate(home, params):
    """Return (file stem, record fields). Messages name a field, never its value."""
    if not isinstance(home, Path) or home.anchor != "/" or len(home.parts) < 2 or ".." in home.parts:
        raise ValueError("home must be an absolute resolved path")
    if not isinstance(params, dict) or not FIELDS.issuperset(params):
        raise ValueError("unknown field")
    worker, status = params.get("id"), params.get("status")
    if not isinstance(worker, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,47}", worker):
        raise ValueError("id must be 1 to 48 letters, digits, dots, dashes or underscores")
    if not isinstance(status, str) or status not in STATUSES:
        raise ValueError("status must be one of " + ", ".join(STATUSES))
    record = dict(source="custom", status=status)
    for key in LABELS:
        value = params.get(key)
        if value is None and key != "name":
            continue
        record[key] = label(value, home)
        if record[key] is None:
            raise ValueError(key + " is not a safe label")
    tokens = params.get("tokens")
    if tokens is not None:
        if type(tokens) is not int or not 0 <= tokens < 1 << 63:
            raise ValueError("tokens must be a whole number of at least 0")
        record["tokens"] = tokens
    return "pulse-" + hashlib.sha256(worker.encode("ascii")).hexdigest(), record


def agents_directory(stack, home, create):
    """Pin every path component without following links. None: not there yet (preview)."""
    parent = None
    for depth, part in enumerate((home / ".local/state/hylium/agents").parts, 1):
        if create and depth > len(home.parts):
            with suppress(FileExistsError):
                os.mkdir(part, 0o700, dir_fd=parent)
        try:
            parent = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
        except FileNotFoundError:
            if create or depth <= len(home.parts):
                raise
            return None
        stack.callback(os.close, parent)
        if depth >= len(home.parts):
            info = os.fstat(parent)
            if info.st_uid != os.geteuid() or info.st_mode & 0o022:
                raise ValueError("unsafe directory")
    return parent


def lock(folder):
    """Serialize publishers on the directory itself: no lock files, and never a long hang."""
    deadline = time.monotonic() + LOCK_SECONDS
    while True:
        try:
            return fcntl.flock(folder, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            if time.monotonic() >= deadline:
                raise
            time.sleep(0.01)


def previous(folder, file):
    """This worker's last record, {} if unreadable, or None for a new slot."""
    try:
        fd = os.open(file, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW, dir_fd=folder)
    except FileNotFoundError:
        return None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.geteuid():
            raise ValueError("unsafe heartbeat file")
        raw = os.read(fd, BEAT_BYTES + 1)
    finally:
        os.close(fd)
    try:
        data = json.loads(raw.decode("utf-8")) if len(raw) <= BEAT_BYTES else {}
    except (ValueError, RecursionError):
        return {}
    return data if isinstance(data, dict) else {}


def check_room(folder):
    slots = 0
    with os.scandir(folder) as entries:
        for total, entry in enumerate(entries, 1):
            slots += entry.name.startswith("pulse-")
            if slots >= MAX_SLOTS or total >= MAX_ENTRIES:
                raise ValueError("too many workers; reuse an id or remove old heartbeats")


def started(old, status, now):
    """Keep the start of a run through to its end; new work after an ended run starts now."""
    old = old or {}
    since = old.get("started")
    if type(since) is not int or not 0 < since <= now:
        since = None
    if status in ACTIVE and (since is None or old.get("status") not in ACTIVE):
        return now
    return since


def write(folder, stem, record):
    temp = f".{stem}.tmp"  # Private to the lock holder; a crash leaves at most one per worker.
    with suppress(FileNotFoundError):
        os.unlink(temp, dir_fd=folder)
    fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder)
    try:
        with os.fdopen(fd, "wb") as stream:
            os.fchmod(fd, 0o600)
            stream.write(json.dumps(record, separators=(",", ":")).encode("ascii") + b"\n")
        os.replace(temp, stem + ".json", src_dir_fd=folder, dst_dir_fd=folder)
    except BaseException:
        os.unlink(temp, dir_fd=folder)
        raise


def publish(home, params, *, confirm=False):
    """Check one heartbeat and, only with confirm=True, write it.

    params: id, name, status, and optionally project, model, task, tokens (None: unknown).
    Returns status, published, updated and started. Raises ValueError or OSError.
    """
    if type(confirm) is not bool:
        raise ValueError("confirm must be True or False")
    stem, record = validate(home, params)
    try:
        with ExitStack() as stack:
            folder = agents_directory(stack, home, create=confirm)
            if confirm:
                lock(folder)
            old = None
            if folder is not None:
                old = previous(folder, stem + ".json")
                if old is None:
                    check_room(folder)
            now = int(time.time())
            since = started(old, record["status"], now)
            record["updated"] = now
            if since is not None:
                record["started"] = since
            if confirm:
                write(folder, stem, record)
    except OSError as error:
        # The original text can contain the home path.
        raise OSError(error.errno or errno.EIO, "heartbeat not published") from None
    return dict(status=record["status"], published=confirm, updated=now, started=since)
