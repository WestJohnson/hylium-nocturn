"""Opt-in, local lifecycle heartbeats. Print settings; never install them.

python3 -I -B Watchers/hooks.py --config claude   # merge into ~/.claude/settings.json
python3 -I -B Watchers/hooks.py --config cursor   # merge into ~/.cursor/hooks.json

Without --config, read one hook on stdin. No output or decision, even on failure.
"""
from contextlib import ExitStack, suppress
import hashlib
import json
import os
from pathlib import Path
import select
import shlex
import stat
import sys
import time


MAX_BYTES = 1024 * 1024
NAMES = {"claude": "Claude Code", "cursor": "Cursor"}
ID_FIELDS = {"claude": "session_id", "cursor": "conversation_id"}
# Tool failures are still activity. Only a failed turn means the agent stopped.
EVENTS = {
    "claude": {
        "SessionStart": "idle",
        "UserPromptSubmit": "working",
        "PreToolUse": "working",
        "PermissionRequest": "blocked",
        "PostToolUse": "working",
        "PostToolUseFailure": "working",
        "Stop": "idle",
        "StopFailure": "error",
        "Interrupt": "idle",
        "SessionEnd": "finished",
    },
    # Do not register Cursor permission hooks (including preToolUse): they can
    # require a decision in stdout. Observe tool completion instead.
    "cursor": {
        "sessionStart": "idle",
        "beforeSubmitPrompt": "working",
        "postToolUse": "working",
        "postToolUseFailure": "working",
        "stop": "idle",
        "sessionEnd": "finished",
    },
}


def configuration(source):
    command = shlex.join([os.path.abspath(sys.executable), "-I", "-B", str(Path(__file__).resolve()), source])
    if source == "cursor":
        entry = {"command": command, "timeout": 2, "failClosed": False}
        return {"version": 1, "hooks": {event: [entry] for event in EVENTS[source]}}

    hooks = {}
    for event in EVENTS[source]:
        handler = {"type": "command", "command": command, "timeout": 2, "onFailure": "continue"}
        if event in ("UserPromptSubmit", "PreToolUse", "PermissionRequest", "Stop"):
            handler["async"] = True
        hooks[event] = [{"hooks": [handler]}]
    return {"hooks": hooks}


def unique_fields(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError
    return fields


def reject_constant(_):
    raise ValueError


def read_event():
    # Bound time as well as bytes: a partial write with no EOF must not hang.
    deadline = time.monotonic() + 1
    raw = bytearray()
    while len(raw) <= MAX_BYTES:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not select.select([0], [], [], remaining)[0]:
            return None
        chunk = os.read(0, min(65536, MAX_BYTES + 1 - len(raw)))
        if not chunk:
            # No numeric field is needed. Avoid converting arbitrary-size integers.
            return json.loads(raw.decode("utf-8"), object_pairs_hook=unique_fields,
                              parse_constant=reject_constant, parse_int=lambda _: None)
        raw.extend(chunk)
    return None


def agents_directory(stack):
    # Pin the complete path, including HOME. Never follow a link between checks.
    home = Path(os.environ["HOME"])
    if home.anchor != "/" or len(home.parts) < 2 or ".." in home.parts:
        raise ValueError
    directory = home / ".local/state/hylium/agents"
    parent = None
    for depth, name in enumerate(directory.parts, 1):
        if depth > len(home.parts):
            with suppress(FileExistsError):
                os.mkdir(name, 0o700, dir_fd=parent)
        parent = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
        stack.callback(os.close, parent)
        if depth >= len(home.parts):
            info = os.fstat(parent)
            if info.st_uid != os.geteuid() or info.st_mode & 0o022:
                raise PermissionError
    return parent


def publish(source, digest, status):
    name = f"{source}-{digest}.json"
    record = dict(source=source, name=NAMES[source], status=status, updated=int(time.time()))
    with ExitStack() as stack:
        directory = agents_directory(stack)
        with suppress(FileNotFoundError):
            info = os.stat(name, dir_fd=directory, follow_symlinks=False)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.geteuid():
                raise PermissionError

        temp = ".hook-" + os.urandom(16).hex()
        flags = os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_WRONLY
        fd = os.open(temp, flags, 0o600, dir_fd=directory)
        try:
            with os.fdopen(fd, "w", encoding="ascii") as out:
                os.fchmod(fd, 0o600)
                out.write(json.dumps(record, separators=(",", ":")) + "\n")
            os.replace(temp, name, src_dir_fd=directory, dst_dir_fd=directory)
        except BaseException:
            os.unlink(temp, dir_fd=directory)
            raise


def observe(source):
    data = read_event()
    if not isinstance(data, dict):
        return
    event = data.get("hook_event_name")
    session = data.get(ID_FIELDS[source])
    if not isinstance(event, str) or not isinstance(session, str) or not session.strip():
        return
    status = EVENTS[source].get(event)
    if status is None:
        return
    if source == "cursor" and event == "stop" and data.get("status") == "error":
        status = "error"
    publish(source, hashlib.sha256(session.encode("utf-8")).hexdigest(), status)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--config" and sys.argv[2] in EVENTS:
        print(json.dumps(configuration(sys.argv[2]), indent=2))
    elif len(sys.argv) == 2 and sys.argv[1] in EVENTS:
        # Errors can contain input or paths. Never forward them to the client.
        with suppress(Exception, KeyboardInterrupt):
            observe(sys.argv[1])