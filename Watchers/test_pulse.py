"""Checks for pulse.py. Every file is created under a disposable HOME."""
from concurrent.futures import ThreadPoolExecutor
import fcntl
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import collect
import pulse

COLLECT = Path(__file__).with_name("collect.py")


class Pulse(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.home = self.root / "fixture_user"
        self.home.mkdir(mode=0o700)
        self.agents = self.home / ".local/state/hylium/agents"
        env = mock.patch.dict(os.environ, HOME=str(self.home), USER="fixture_user", LOGNAME="fixture_user")
        env.start()
        self.addCleanup(env.stop)

    def params(self, **fields):
        return dict(dict(id="worker-7", name="Builder", status="working"), **fields)

    def send(self, confirm=True, **fields):
        return pulse.publish(self.home, self.params(**fields), confirm=confirm)

    def at(self, now, **fields):
        with mock.patch.object(pulse.time, "time", return_value=now):
            return self.send(**fields)

    def files(self):
        return sorted(self.agents.iterdir()) if self.agents.exists() else []

    def collect(self):
        result = subprocess.run([sys.executable, "-I", "-B", "-"], input=COLLECT.read_bytes(),
                                env={"HOME": str(self.home), "USER": "fixture_user"},
                                cwd=self.root, capture_output=True, timeout=6)
        self.assertEqual((result.returncode, result.stderr), (0, b""))
        return json.loads(result.stdout)

    def refused(self, home=None, confirm=True, **fields):
        with self.assertRaises((ValueError, OSError)) as caught:
            pulse.publish(home or self.home, self.params(**fields), confirm=confirm)
        text = str(caught.exception)
        for private in (str(self.root), "worker-7", "Builder", "pulse-", "canary"):
            self.assertNotIn(private, text)
        return caught.exception

    def test_preview_writes_nothing(self):
        result = pulse.publish(self.home, self.params())
        self.assertEqual(result, dict(status="working", published=False, updated=result["updated"],
                                      started=result["updated"]))
        self.assertEqual(list(self.home.iterdir()), [])
        self.send()
        path, = self.files()
        before = path.read_bytes(), path.stat().st_mtime_ns
        self.send(confirm=False, status="finished")
        self.assertEqual((path.read_bytes(), path.stat().st_mtime_ns), before)
        self.assertEqual(self.files(), [path])

    def test_published_record_reaches_the_collector(self):
        result = self.send(project="demo", model="mini-1", task="Review build", tokens=0)
        self.assertEqual(set(result), {"status", "published", "updated", "started"})
        self.assertIs(result["published"], True)
        json.dumps(result)
        path, = self.files()
        self.assertRegex(path.name, r"^pulse-[0-9a-f]{64}\.json$")
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.agents.stat().st_mode), 0o700)
        self.assertNotIn("worker-7", path.read_text())
        data = self.collect()
        self.assertEqual(data["warnings"], 0)
        row, = data["agents"]
        self.assertEqual(row, dict(id=row["id"], source="custom", name="Builder", status="working",
                                  updated=result["updated"], started=result["started"], project="demo",
                                  model="mini-1", task="Review build", tokens=0))
        for status in ("blocked", "error", "idle", "finished"):
            self.send(status=status)
            again, = self.collect()["agents"]
            self.assertEqual((again["id"], again["status"]), (row["id"], status))
            self.assertIsNone(again["task"])
        self.send(id="worker-8")
        self.assertEqual(len(self.collect()["agents"]), 2)

    def test_started_follows_the_run(self):
        steps = [(1000, "working", 1000), (1100, "blocked", 1000), (9000, "working", 1000),
                 (9100, "finished", 1000), (9200, "finished", 1000), (9300, "working", 9300),
                 (9400, "error", 9300), (9500, "blocked", 9500), (9000, "working", 9000)]
        for now, status, since in steps:
            result = self.at(now, status=status)
            self.assertEqual((result["updated"], result["started"]), (now, since), (now, status))
        self.assertIsNone(self.at(1000, id="other", status="idle")["started"])

    def test_invalid_input_is_refused(self):
        long = "x" * 49
        cases = [dict(id=v) for v in (None, "", 7, long, "a b", "../a", ".a", "a/b", "é", "a\n")]
        cases += [dict(status=v) for v in (None, "stale", "unknown", "Working", ["working"], True)]
        cases += [{key: v} for key in pulse.LABELS for v in
                  ("", 5, "canary\n", "/tmp/canary", "canary password", "sk-canary", "curl canary", "canary.",
                   "fixture_user", "a..b", "canary: please", "canary " * 10, "a" * 24)]
        cases += [dict(tokens=v) for v in (-1, True, 1.0, "1", 1 << 63)]
        cases += [dict(name=None), dict(source="codex"), dict(canary="x"), dict(started=1), dict(updated=1)]
        for fields in cases:
            for confirm in (False, True):
                with self.subTest(fields=fields, confirm=confirm):
                    self.assertIsInstance(self.refused(confirm=confirm, **fields), ValueError)
        for params in (None, [], {}, {1: 2}):
            self.assertRaises(ValueError, pulse.publish, self.home, params, confirm=True)
        for confirm in (1, "no", None):
            self.assertRaises(ValueError, pulse.publish, self.home, self.params(), confirm=confirm)
        for home in (Path("fixture_user"), Path("/"), self.home / ".." / "fixture_user", str(self.home)):
            self.refused(home=home)
        self.assertEqual(list(self.home.iterdir()), [])
        for fields in (dict(id="A" * 48, tokens=(1 << 63) - 1), dict(id="a", project=None, task=None, tokens=None)):
            self.assertTrue(self.send(**fields)["published"])

    def test_label_rules_match_the_collector(self):
        self.assertEqual((pulse.UNSAFE.pattern, pulse.UNSAFE.flags),
                         (collect.UNSAFE.pattern, collect.UNSAFE.flags))
        with mock.patch.object(collect, "USER_NAMES", {"fixture_user", "root"}):
            for value in ("Builder", "a" * 23, "a" * 24, "a b", "a ", "a.", "a..b", "Root", "for fixture_user",
                          "node", "node x", "nodes", "x --y", "gpt-5.1", "é", "", None, "a " * 32, "ab " * 21 + "c"):
                self.assertEqual(pulse.label(value, self.home), collect.label(value), value)

    def test_links_and_shared_directories_are_refused(self):
        outside = self.root / "outside"
        (outside / "state/hylium/agents").mkdir(parents=True)
        for part in (".local", ".local/state", ".local/state/hylium", ".local/state/hylium/agents"):
            link = self.home / part
            link.parent.mkdir(parents=True, exist_ok=True)
            link.symlink_to(outside)
            self.refused()
            self.refused(confirm=False)
            link.unlink()
        self.assertEqual([p for p in outside.rglob("*") if not p.is_dir()], [])
        alias = self.root / "alias"
        alias.symlink_to(self.home)
        self.refused(home=alias)
        self.refused(home=self.root / "missing")
        self.assertFalse((self.root / "missing").exists())
        self.agents.mkdir(parents=True)
        for mode in (0o770, 0o707):
            self.agents.chmod(mode)
            self.refused()
        self.assertEqual(self.files(), [])

    def test_unsafe_record_files_are_refused(self):
        self.send()
        path, = self.files()
        target = self.root / "target"
        target.write_text("{}")
        makers = (lambda: path.symlink_to(target), lambda: path.symlink_to(self.root / "dangling"),
                  lambda: os.link(target, path), lambda: os.mkfifo(path), path.mkdir)
        for make in makers:
            path.rmdir() if path.is_dir() else path.unlink()
            make()
            self.refused()
            self.refused(confirm=False)
        self.assertEqual(target.read_text(), "{}")
        self.assertEqual(self.files(), [path])

    def test_damaged_record_is_replaced(self):
        self.send()
        path, = self.files()
        for raw in (b"", b"[]", b"\xff", b"[" * 8000, b" " * 9000, b'{"status":"working","started":true}'):
            path.write_bytes(raw)
            self.assertEqual(self.at(5000)["started"], 5000)
            self.assertEqual(json.loads(path.read_text())["name"], "Builder")

    def test_new_slots_are_bounded(self):
        self.agents.mkdir(parents=True)
        (self.agents / "other.json").write_text("{}")
        with mock.patch.object(pulse, "MAX_SLOTS", 4):
            def attempt(i):
                try:
                    return self.send(id=f"worker-{i}")["published"]
                except ValueError:
                    return False
            with ThreadPoolExecutor(8) as pool:
                results = list(pool.map(attempt, range(12)))
            self.assertEqual(sum(results), 4)
            self.assertEqual(len(self.files()), 5)
            self.assertTrue(attempt(results.index(True)))
            self.refused(id="fresh", confirm=False)
        with mock.patch.object(pulse, "MAX_ENTRIES", 5):
            self.refused(id="fresh")

    def test_failed_write_keeps_the_last_record(self):
        self.send()
        path, = self.files()
        before = path.read_bytes()
        with mock.patch.object(pulse.os, "replace", side_effect=OSError(28, "canary", str(path))):
            self.assertEqual(self.refused(status="idle").errno, 28)
        self.assertEqual((self.files(), path.read_bytes()), ([path], before))
        (self.agents / f".{path.stem}.tmp").write_text("left by a crash")
        self.send(status="idle")
        self.assertEqual(self.files(), [path])

    def test_busy_lock_fails_instead_of_hanging(self):
        self.send()
        fd = os.open(self.agents, os.O_RDONLY)
        self.addCleanup(os.close, fd)
        fcntl.flock(fd, fcntl.LOCK_EX)
        with mock.patch.object(pulse, "LOCK_SECONDS", 0.05):
            begin = time.monotonic()
            self.assertIsInstance(self.refused(), OSError)
            self.assertLess(time.monotonic() - begin, 1)


if __name__ == "__main__":
    unittest.main()
