"""Exercise the standalone hooks with synthetic payloads and disposable homes."""
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest


SCRIPT = Path(__file__).resolve().with_name("hooks.py")
PYTHON = [sys.executable, "-I", "-B"]
SESSION = "  synthetic/../会話-'🦉  "
DIGEST = hashlib.sha256(SESSION.encode("utf-8")).hexdigest()
EVENTS = {
    "claude": {
        "SessionStart": "idle", "UserPromptSubmit": "working", "PreToolUse": "working",
        "PermissionRequest": "blocked", "PostToolUse": "working", "PostToolUseFailure": "working",
        "Stop": "idle", "StopFailure": "error", "Interrupt": "idle", "SessionEnd": "finished",
    },
    "cursor": {
        "sessionStart": "idle", "beforeSubmitPrompt": "working", "postToolUse": "working",
        "postToolUseFailure": "working", "stop": "idle", "sessionEnd": "finished",
    },
}


def payload(source, event, **extra):
    # Both identifiers are present to catch accidental cross-provider joins.
    data = dict(hook_event_name=event, session_id="wrong", conversation_id="wrong",
                generation_id="wrong", name="untrusted", source="untrusted", updated=42,
                task="private", cwd="/private", prompt="private", transcript_path="/private",
                tool_input={"command": "private"}, tool_output="private", last_assistant_message="private")
    data["session_id" if source == "claude" else "conversation_id"] = SESSION
    data.update(extra)
    return json.dumps(data, ensure_ascii=False).encode("utf-8")


class Hooks(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.scratch = Path(folder.name).resolve()
        self.home = self.scratch / "home"
        self.home.mkdir(mode=0o700)
        self.agents = self.home / ".local/state/hylium/agents"
        self.env = {"HOME": str(self.home), "TMPDIR": str(self.scratch)}

    def invoke(self, source, data, *, command=None):
        self.assertTrue(SCRIPT.is_file(), "missing standalone hook")
        result = subprocess.run(command or [*PYTHON, SCRIPT, source], input=data, capture_output=True,
                                cwd=self.scratch, env=self.env, timeout=5)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, b"", b""))

    def target(self, source):
        return self.agents / f"{source}-{DIGEST}.json"

    def test_lifecycle_and_exact_private_records(self):
        for source, events in EVENTS.items():
            path = self.target(source)
            name = "Claude Code" if source == "claude" else "Cursor"
            for event, status in events.items():
                with self.subTest(source=source, event=event):
                    before = int(time.time())
                    self.invoke(source, payload(source, event, status="completed", started=1))
                    info = path.lstat()
                    self.assertTrue(stat.S_ISREG(info.st_mode))
                    self.assertEqual((info.st_uid, info.st_nlink, stat.S_IMODE(info.st_mode)),
                                     (os.geteuid(), 1, 0o600))
                    record = json.loads(path.read_bytes())
                    updated = record.pop("updated")
                    self.assertIs(type(updated), int)
                    self.assertTrue(before <= updated <= int(time.time()))
                    self.assertEqual(record, {"source": source, "name": name, "status": status})
        self.assertEqual(set(self.agents.iterdir()), {self.target(s) for s in EVENTS})
        self.assertEqual(stat.S_IMODE(self.agents.stat().st_mode), 0o700)

    def test_cursor_stop_and_atomic_replacement(self):
        path = self.target("cursor")
        self.invoke("cursor", payload("cursor", "stop", status="aborted"))
        with path.open("rb") as old:
            self.invoke("cursor", payload("cursor", "stop", status="error"))
            self.assertFalse(os.path.samestat(os.fstat(old.fileno()), path.stat()))
            self.assertEqual(json.load(old)["status"], "idle")
        self.assertEqual(json.loads(path.read_bytes())["status"], "error")
        self.assertEqual(list(self.agents.iterdir()), [path])

    def test_unknown_invalid_and_oversized_input_do_nothing(self):
        for data in (b"", b"[]", b"{", b"null", b"\xff", b"[" * 3000 + b"]" * 3000,
                     b'{"hook_event_name":"Stop","conversation_id":"wrong"}',
                     b'{"hook_event_name":"Stop","session_id":"a","session_id":"b"}',
                     b'{"hook_event_name":"Stop","session_id":"\\ud800"}',
                     b'{"hook_event_name":"Stop","session_id":"ok","value":NaN}',
                     payload("claude", "stop"), payload("claude", "Unknown"), payload("claude", []),
                     payload("claude", "Stop", prompt="x" * (1024 * 1024))):
            self.invoke("claude", data)
        for value in (None, "", "  ", True, 123, ["id"]):
            self.invoke("cursor", payload("cursor", "stop", conversation_id=value))
        self.invoke("other", payload("claude", "Stop"))
        self.assertEqual(list(self.home.iterdir()), [])

    def test_unclosed_stdin_cannot_hang_the_hook(self):
        with subprocess.Popen([*PYTHON, SCRIPT, "claude"], cwd=self.scratch, env=self.env,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
            try:
                assert proc.stdin is not None and proc.stdout is not None and proc.stderr is not None
                proc.stdin.write(b'{"session_id":')
                proc.stdin.flush()
                self.assertEqual(proc.wait(timeout=4), 0)
                self.assertEqual((proc.stdout.read(), proc.stderr.read()), (b"", b""))
            finally:
                if proc.poll() is None:
                    proc.kill()
        self.assertEqual(list(self.home.iterdir()), [])

    def test_refuses_links_special_files_and_unsafe_directories(self):
        data = payload("claude", "Stop")
        outside = self.scratch / "outside"
        outside.mkdir()
        for directory in (self.home / ".local", self.agents.parent, self.agents):
            directory.parent.mkdir(parents=True, exist_ok=True)
            directory.symlink_to(outside)
            self.invoke("claude", data)
            self.assertTrue(directory.is_symlink())
            self.assertEqual(list(outside.iterdir()), [])
            directory.unlink()
        self.agents.mkdir()
        self.agents.chmod(0o777)
        self.invoke("claude", data)
        self.assertEqual(list(self.agents.iterdir()), [])
        self.agents.chmod(0o700)
        path = self.target("claude")
        victim = outside / "untouched"
        victim.write_bytes(b"original")
        for link in (os.symlink, os.link):
            link(victim, path)
            before = path.lstat()
            self.invoke("claude", data)
            self.assertTrue(os.path.samestat(before, path.lstat()))
            self.assertEqual(victim.read_bytes(), b"original")
            path.unlink()
        os.mkfifo(path)
        self.invoke("claude", data)
        self.assertTrue(stat.S_ISFIFO(path.lstat().st_mode))
        self.assertEqual(list(self.agents.iterdir()), [path])

    def test_config_is_opt_in_and_shell_safe(self):
        script = self.scratch / "Hylium's $(false); hooks.py"
        shutil.copyfile(SCRIPT, script)
        commands = {}
        for source, events in EVENTS.items():
            result = subprocess.run([*PYTHON, script, "--config", source], cwd=self.scratch, env=self.env,
                                    input=b"", capture_output=True, check=True, timeout=5)
            self.assertEqual(result.stderr, b"")
            config = json.loads(result.stdout)
            hooks = config.pop("hooks")
            self.assertEqual(config, {} if source == "claude" else {"version": 1})
            self.assertEqual(set(hooks), set(events))
            for event, entries in hooks.items():
                entry, = entries
                if source == "claude":
                    entry, = entry["hooks"]
                    self.assertEqual(entry["type"], "command")
                    self.assertEqual(entry["onFailure"], "continue")
                    if event in ("UserPromptSubmit", "PreToolUse", "PermissionRequest", "Stop"):
                        self.assertIs(entry["async"], True)
                else:
                    self.assertIs(entry["failClosed"], False)
                self.assertTrue(0 < entry["timeout"] <= 3)
                self.assertEqual(shlex.split(entry["command"]), [*PYTHON, str(script), source])
                if event in ("Stop", "stop"):
                    commands[source] = (event, entry["command"])
        self.assertEqual(list(self.home.iterdir()), [])
        self.assertEqual(set(commands), set(EVENTS))
        for source, (event, command) in commands.items():
            self.invoke(source, payload(source, event), command=["/bin/sh", "-c", command])
            self.assertEqual(json.loads(self.target(source).read_bytes())["status"], "idle")


if __name__ == "__main__":
    unittest.main()