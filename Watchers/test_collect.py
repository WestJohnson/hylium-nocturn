"""Black-box checks. Only the parent creates files, all under a disposable HOME."""
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest


SCRIPT = Path(__file__).with_name("collect.py")


class Collector(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve() / "fixture_user"
        self.home.mkdir()
        self.now = int(time.time())
        self.agents = self.home / ".local/state/hylium/agents"

    def collect(self):
        self.assertTrue(SCRIPT.is_file(), "missing stdin collector")
        def snapshot():
            return {p: (p.lstat().st_mtime_ns, p.lstat().st_size)
                    for p in self.home.rglob("*")}

        before = snapshot()
        result = subprocess.run([sys.executable, "-I", "-B", "-"], input=SCRIPT.read_bytes(),
                                env={"HOME": str(self.home), "USER": "fixture_user"},
                                cwd=self.home.parent, capture_output=True, timeout=6)
        self.assertEqual(result.stderr, b"")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(snapshot(), before)
        self.assertLessEqual(len(result.stdout), 128 * 1024)
        text = result.stdout.decode("utf-8")
        self.assertNotRegex(text, r"(?i)private|fixture_user|sk-|/|password|secret|curl")
        data = json.loads(text)
        self.assertEqual(set(data), {"v", "captured", "warnings", "agents"})
        self.assertEqual(data["v"], 1)
        self.assertIs(type(data["captured"]), int)
        self.assertLessEqual(self.now, data["captured"])
        self.assertLessEqual(data["captured"], int(time.time()))
        self.assertIs(type(data["warnings"]), int)
        self.assertGreaterEqual(data["warnings"], 0)
        rows = data["agents"]
        self.assertLessEqual(len(rows), 128)
        self.assertEqual(len({row["id"] for row in rows}), len(rows))
        for row in rows:
            self.assertEqual(set(row), {"id", "source", "name", "status", "updated", "started",
                                        "model", "project", "task", "tokens"})
            self.assertRegex(row["id"], r"^[a-zA-Z0-9_-]{12,64}$")
            self.assertIn(row["source"], ("custom", "hermes", "codex"))
            self.assertIn(row["status"], ("working", "blocked", "error", "stale", "finished", "idle", "unknown"))
            for field in ("updated", "started", "tokens"):
                if row[field] is not None:
                    self.assertIs(type(row[field]), int)
                    self.assertGreaterEqual(row[field], 0)
        return data

    def beat(self, key, **fields):
        self.agents.mkdir(parents=True, exist_ok=True)
        path = self.agents / (key + ".json")
        path.write_text(json.dumps(dict({"status": "working", "updated": self.now}, **fields)))
        return path

    def test_no_stores_is_not_zero_load(self):
        data = self.collect()
        self.assertEqual(data["agents"], [])
        self.assertGreater(data["warnings"], 0)

    def test_opt_in_only_and_stable_opaque_id(self):
        self.beat("private", name="Builder", task="Review build", project="demo", model="mini-1",
                  id="private", source="codex", started=self.now - 10, tokens=0, command="private")
        data = self.collect()
        row, = data["agents"]
        self.assertEqual(data["warnings"], 0)
        self.assertEqual(row, dict(id=row["id"], source="custom", name="Builder", status="working",
                                  updated=self.now, started=self.now - 10, project="demo", task="Review build",
                                  model="mini-1", tokens=0))
        self.beat("private", status="idle", name="Worker", title="private")
        other, = self.collect()["agents"]
        self.assertEqual(other["id"], row["id"])
        self.assertEqual(other["status"], "idle")
        self.assertIsNone(other["task"])
        self.assertIsNone(other["tokens"])

    def test_heartbeat_validation(self):
        self.beat("a", name="fixture_user", status="running", started=True, tokens=True,
                  project="/home/private", task="curl private", model="sk-demo")
        self.beat("b", name="Cron", updated=self.now - 1000, task="password private", tokens=-1)
        self.beat("c", updated="123")
        self.beat("d", updated=True)
        self.beat("e", updated=self.now + 99999)
        self.beat("f").write_text("{}")
        self.beat("g").write_bytes(b"\xff")
        self.beat("h").write_bytes(b"[" * 1800)
        self.beat("i").write_bytes(b" " * 65536)
        data = self.collect()
        self.assertGreater(data["warnings"], 0)
        stale, unknown = data["agents"]
        self.assertEqual((stale["status"], unknown["status"]), ("stale", "unknown"))
        for row in [stale, unknown]:
            for field in ("project", "model", "task", "started", "tokens"):
                self.assertIsNone(row[field])

    def test_priority_before_cap(self):
        for i in range(150):
            self.beat(str(i), name="Worker", status="finished", updated=self.now - i, tokens=i)
        self.beat("old", status="error", updated=self.now - 90000)
        self.beat("slow", status="working", updated=self.now - 190)
        self.beat("blocked", status="blocked", updated=self.now - 200)
        data = self.collect()
        rows = data["agents"]
        self.assertEqual(len(rows), 128)
        self.assertEqual([row["status"] for row in rows[:2]], ["working", "blocked"])
        self.assertEqual([row["tokens"] for row in rows[2:]], list(range(126)))
        self.assertGreater(data["warnings"], 0)


    def database(self, relative_path, schema, rows=()):
        path = self.home / relative_path
        path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(str(path))
        try:
            db.executescript(schema)
            for sql, values in rows:
                db.executemany(sql, values)
            db.commit()
        finally:
            db.close()
        return path

    def test_hermes_evidence_and_profiles(self):
        now = self.now
        self.database(".hermes/state.db", """
            CREATE TABLE sessions(id TEXT, source, model, started_at, last_activity_at,
                ended_at, end_reason, archived, input_tokens, output_tokens, git_repo_root,
                cwd DEFAULT '/home/private', title DEFAULT 'private', title_source DEFAULT 'user');
            CREATE TABLE session_turn_leases(conversation_id, acquired_at, expires_at);
            CREATE TABLE messages(content); INSERT INTO messages VALUES ('private');
            """, [
                ("INSERT INTO sessions(id,source,model,started_at,last_activity_at,ended_at,end_reason,"
                 "archived,input_tokens,output_tokens,git_repo_root) VALUES(?,?,?,?,?,?,?,?,?,?,?)", [
                     ("private", "cli", "m1", now - 900, now - 800, now - 700, "error private", 0, 2, 3, "/home/private/demo"),
                     ("b", "cli", "m2", None, now, None, "timeout private", 0, 0, 0, None),
                     ("c", "subagent", "m3", None, now - 10.5, None, None, 0, 1, None, None),
                     ("d", "cli", "m4", None, now, None, "blocked private", 0, -1, 2, None),
                     ("e", "cli", "m5", None, now, None, "terror", 0, 1.5, 2, None),
                     ("f", "cli", "m6", None, now, None, None, 1, 2**63-1, 1, None),
                     ("g", "cli", "m7", None, now, None, None, 0, None, None, None),
                 ]),
                ("INSERT INTO session_turn_leases VALUES(?,?,?)", [
                    ("private", now - 5, now + 60), ("private", now - 100, now - 5),
                    ("g", now - 70, now - 5)])])
        self.database(".hermes/profiles/private ?#/state.db", """
            CREATE TABLE sessions(id,model); INSERT INTO sessions VALUES ('private','m8');""")
        result = self.collect()
        rows = {row["model"]: row for row in result["agents"]}
        self.assertEqual([rows["m" + str(i)]["status"] for i in range(1, 9)],
                         ["working", "error", "working", "blocked", "idle", "finished", "stale", "unknown"])
        self.assertEqual(rows["m1"]["project"], "demo")
        self.assertEqual(rows["m1"]["updated"], now - 5)
        self.assertEqual(rows["m1"]["started"], now - 900)
        self.assertEqual(rows["m1"]["tokens"], 5)
        self.assertEqual(rows["m2"]["tokens"], 0)
        self.assertIsNone(rows["m8"]["updated"])
        self.assertGreater(result["warnings"], 0)
        for key, row in rows.items():
            self.assertEqual(row["source"], "hermes")
            self.assertIsNone(row["task"])
            if key not in ("m1", "m2"):
                self.assertIsNone(row["tokens"])

    def test_codex_history_and_private_fields(self):
        now = self.now
        self.database(".codex/state_5.sqlite", """
            CREATE TABLE threads(id,created_at,updated_at,tokens_used,model,cwd,archived,
                title DEFAULT 'private', name DEFAULT 'private', agent_nickname DEFAULT 'fixture_user');""",
            [("INSERT INTO threads(id,created_at,updated_at,tokens_used,model,cwd,archived) VALUES(?,?,?,?,?,?,?)",
              [(str(i), now - 3000, now - 1200, i, "mini", "/srv/private/repo/", i == 6) for i in range(7)])])
        self.database(".codex/thread_history_1.sqlite", """
            CREATE TABLE thread_turns(thread_id,turn_id,status,rollout_ordinal,started_at,completed_at);
            CREATE TABLE thread_items(thread_id,turn_id,rollout_ordinal,created_at_ms,payload);
            CREATE INDEX lookup ON thread_items(thread_id,turn_id,rollout_ordinal);""", [
                ("INSERT INTO thread_turns VALUES(?,?,?,?,?,?)", [
                    ("0", "older", "failed", 1, now - 10, now - 5),
                    ("0", "current", "inProgress", 2, now - 800, None),
                    ("1", "a", "failed", 1, now - 100, now - 40),
                    ("2", "b", "inProgress", 1, now - 900, None),
                    ("3", "c", "completed", 1, now - 900, now - 2),
                    ("4", "d", "interrupted", 1, now - 800, now - 4),
                    ("5", "e", "running", 1, now - 800, None)]),
                ("INSERT INTO thread_items VALUES(?,?,?,?,?)", [("0", "current", 3, (now-30)*1000, "private")])])
        rows = self.collect()["agents"]
        self.assertEqual([row["tokens"] for row in rows], [0, 1, 2, 3, 4, 5])
        self.assertEqual([row["status"] for row in rows], ["working", "error", "stale", "finished", "idle", "unknown"])
        self.assertEqual(rows[0]["updated"], now - 30)
        self.assertEqual(rows[0]["started"], now - 3000)
        for row in rows:
            self.assertEqual(row["source"], "codex")
            self.assertIsNone(row["task"])
            self.assertEqual(row["project"], "repo")

    def test_missing_optional_history_and_bad_schema(self):
        self.database(".codex/state_5.sqlite", """
            CREATE TABLE threads(id,cwd,model,tokens_used,updated_at);
            INSERT INTO threads VALUES ('a','/home/fixture_user','sk-private','0','1');""")
        self.database(".hermes/state.db", "CREATE VIEW sessions AS SELECT 'a' AS id, 'private' AS model;")
        data = self.collect()
        row, = data["agents"]
        self.assertGreater(data["warnings"], 0)
        self.assertEqual(row["status"], "unknown")
        for key in ("project", "model", "updated", "tokens"):
            self.assertIsNone(row[key])

    def test_store_and_heartbeat_guards(self):
        schema = "CREATE TABLE sessions(id,model); INSERT INTO sessions VALUES('a','private');"
        outside = self.database("elsewhere/state.db", schema)
        for name, suffix in [("a", "-wal"), ("b", "-shm"), ("c", "-journal"), ("d", "-wal")]:
            store = self.database(".hermes/profiles/" + name + "/state.db", schema)
            sidecar = Path(str(store) + suffix)
            if name in ("a", "b"):
                sidecar.symlink_to(outside)
            else:
                sidecar.touch()
        (self.home / ".hermes/state.db").symlink_to(outside)
        (self.home / ".hermes/profiles/link").symlink_to(outside.parent)
        (self.home / ".codex").mkdir()
        (self.home / ".codex/state_5.sqlite").write_bytes(b"not sqlite")
        self.agents.mkdir(parents=True)
        other = self.home / "external.json"
        other.write_text(json.dumps(dict(name="private", updated=self.now)))
        (self.agents / "link.json").symlink_to(other)
        os.link(other, self.agents / "hard.json")
        os.mkfifo(self.agents / "pipe.json")
        self.beat("ok", name="Builder")
        data = self.collect()
        self.assertEqual([row["name"] for row in data["agents"]], ["Builder"])
        self.assertGreater(data["warnings"], 0)

    def test_active_wal_never_modifies_shared_memory(self):
        path = self.home / ".hermes/state.db"
        path.parent.mkdir()
        writer = sqlite3.connect(str(path))
        self.addCleanup(writer.close)
        writer.executescript("""PRAGMA journal_mode=WAL; CREATE TABLE sessions(id,model);
            INSERT INTO sessions VALUES ('a','before'); PRAGMA wal_checkpoint(TRUNCATE);
            UPDATE sessions SET model='current';""")
        shm = Path(str(path) + "-shm")
        before = shm.read_bytes()
        data = self.collect()
        self.assertEqual(before, shm.read_bytes())
        # No permission to use a write-denying sandbox is a partial reading,
        # never permission to change -shm or silently return stale checkpoints.
        if data["agents"]:
            self.assertEqual([r["model"] for r in data["agents"]], ["current"])
        else:
            self.assertGreater(data["warnings"], 0)

    def test_checkpointed_wal_does_not_touch_sidecars(self):
        self.database(".hermes/state.db", """
            PRAGMA journal_mode=WAL; CREATE TABLE sessions(id); INSERT INTO sessions VALUES ('a');""")
        row, = self.collect()["agents"]
        self.assertEqual(row["status"], "unknown")


if __name__ == "__main__":
    unittest.main()
